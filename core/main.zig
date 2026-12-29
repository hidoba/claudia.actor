// Copyright (C) 2026 David Dalcu. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
//! The C ABI described in ENGINE.md, over one avatar whose buffers are allocated once.
const std = @import("std");
const builtin = @import("builtin");
const types = @import("types.zig");
const camera = @import("camera.zig");
const deform = @import("deform.zig");
const Rig = @import("rig.zig").Rig;
const Hair = @import("hair.zig").Hair;
const has_take = types.studio and @import("root").has_take;

/// Order of the draw list and of the vertex stream. The host draws the hair before the tear film.
const draw_order = [_]types.Material{ .skin, .eyeball, .mouth, .leather, .shirt, .metal, .tear };
const max_samples = 4096;
/// Native hosts hand the static buffers to the GPU without a copy, which takes whole pages.
const page = if (builtin.cpu.arch.isWasm()) 16 else 16384;

const Input = extern struct {
    width: f32 = 1086,
    height: f32 = 1448,
    yaw: f32 = 0,
    pitch: f32 = 0,
    zoom: f32 = 1,
    look_x: f32 = 0,
    look_y: f32 = 0,
    look_active: f32 = 0,
    camera: f32 = 0,
    freeze: f32 = 0,
    sample_count: f32 = 0,
    mood: f32 = 0,
    playback: f32 = 0,
    playhead: f32 = 0, // fractional source frame
    _unused: [2]f32 = @splat(0),
    samples: [max_samples]f32 = @splat(0),
};

const Avatar = struct {
    frame: types.Frame,
    input: Input,
    vertices: []types.Vertex,
    statics: []types.Static,
    indices: []u32,
    draws: [draw_order.len]types.Draw,
    strands: []types.Strand,
    deform: deform.Deform,
    take: if (has_take) @import("root").Take else void,
    rig: Rig,
    groom: if (types.studio) @import("root").GroomPose else void,
    hair: Hair,
    /// The hair grows on the first skin part, which leads the vertex stream.
    skin_len: usize,
    /// Skin vertices in the middle of the lower and the upper lip edge.
    lips: [2]u32,
    /// Where the upper one rests, in head space.
    lip_rest: [3]f32,

    /// Fills self in place. `gpa` backs what stays. `temporary` has to reuse what is freed: WASM memory never shrinks.
    fn init(self: *Avatar, gpa: std.mem.Allocator, temporary: std.mem.Allocator) !void {
        const head = if (types.studio) try @import("root").build(gpa, temporary) else try @import("mesh.zig").build(temporary);
        const modules = [_][]const types.Part{ head.parts, if (types.studio) &.{} else try @import("clothes.zig").build(temporary) };
        defer for (modules) |module| free(temporary, module);
        var scratch_arena: std.heap.ArenaAllocator = .init(temporary);
        defer scratch_arena.deinit();
        const scratch = scratch_arena.allocator();

        var parts: std.ArrayList(types.Part) = .empty;
        var vertex_count: usize = 0;
        var index_count: usize = 0;
        for (draw_order, &self.draws) |material, *draw| {
            const first = index_count;
            for (modules) |module| for (module) |part| if (part.material == material) {
                try parts.append(scratch, part);
                vertex_count += part.vertices.len;
                index_count += part.indices.len;
            };
            draw.* = .{ .material = material, .first_index = @intCast(first), .index_count = @intCast(index_count - first) };
        }

        // Whole groups for the deform kernel; no index refers to the padding.
        const padded = std.mem.alignForward(usize, vertex_count, deform.lanes);
        self.vertices = try gpa.alloc(types.Vertex, padded);
        self.statics = try allocPages(gpa, types.Static, padded);
        self.indices = try allocPages(gpa, u32, index_count);
        @memset(self.vertices, std.mem.zeroes(types.Vertex));
        @memset(self.statics, std.mem.zeroes(types.Static));
        var vertex: u32 = 0;
        var index: usize = 0;
        for (parts.items) |part| {
            @memcpy(self.vertices[vertex..][0..part.vertices.len], part.vertices);
            @memcpy(self.statics[vertex..][0..part.statics.len], part.statics);
            for (self.indices[index..][0..part.indices.len], part.indices) |*out, i| out.* = vertex + i;
            vertex += @intCast(part.vertices.len);
            index += part.indices.len;
        }

        self.skin_len = parts.items[0].vertices.len;
        self.lips = head.lips;
        self.lip_rest = parts.items[0].vertices[self.lips[1]].pos;
        self.hair = if (types.studio) head.hair else try @import("hair.zig").build(gpa, parts.items[0], &head.eyes);
        self.strands = try gpa.alloc(types.Strand, self.hair.strands.len);
        self.deform = try .init(gpa, scratch, parts.items);
        if (has_take) self.take = try .init(gpa, scratch, parts.items);
        self.rig = .{};
        if (types.studio) self.groom = .{};
        self.input = .{};
        self.frame = std.mem.zeroes(types.Frame);
        camera.light(&self.frame, self.vertices[0..vertex_count]);
        self.update(0);
    }

    fn update(self: *Avatar, dt_seconds: f32) void {
        // A tab that was hidden for a while continues where it stopped.
        const dt = std.math.clamp(dt_seconds, 0, 0.1);
        const in = &self.input;
        const frame = &self.frame;
        const playing = has_take and in.playback != 0;
        const view = camera.place(frame, .{
            .width = in.width,
            .height = in.height,
            .yaw = in.yaw,
            .pitch = in.pitch,
            .zoom = in.zoom,
            .camera = @trunc(in.camera),
            .performance = playing,
        });
        const samples = in.samples[0..@min(@as(usize, @trunc(@max(in.sample_count, 0))), max_samples)];
        in.sample_count = 0; // consumed, so a frame without new audio does not hear it again
        self.rig.mood = @trunc(std.math.clamp(in.mood, 0, 255));
        var pose = if (playing)
            self.take.sample(in.playhead, &self.rig.gaze, self.vertices)
        else if (in.freeze != 0)
            self.rig.rest(view)
        else
            self.rig.update(dt, view, if (in.look_active != 0) .{ .x = in.look_x, .y = in.look_y } else null, samples);
        if (!playing and in.freeze == 2) @memcpy(&pose.weights, in.samples[0..pose.weights.len]); // forced channels, for test pictures

        if (playing) {
            self.rig.pupil = 3.32;
            self.groom.update(self.take.hair, 0);
            frame.params[1] *= view.t[2] / view.apply(pose.head.t)[2];
            // Same effective flash distance as the v10 studio at the start of the lean.
            frame.sh[6][3] = 270;
        } else {
            self.deform.run(&pose, self.vertices);
            if (types.studio) {
                frame.sh[6][3] = 0;
                self.groom.update(pose.head, if (in.freeze != 0) 0 else dt);
            }
        }
        self.hair.update(self.vertices[0..self.skin_len], self.strands);
        for (types.eye_center, self.rig.gaze, &frame.eye, &frame.gaze, frame.sh[0..2], [2][2]types.Channel{ .{ .eyes_closed_r, .lid_tightener_r }, .{ .eyes_closed_l, .lid_tightener_l } }, 0..) |center, gaze, *eye, *out, *sh, lids, i| {
            const at = pose.head.apply(center);
            eye.* = .{ at[0], at[1], at[2], types.eye_radius };
            out.* = .{ gaze[0], gaze[1], gaze[2], self.rig.pupil };
            // A quick blink is half blink, half squint. Below 0.35 the lids are only narrowed.
            const shut = pose.weights[@backingInt(lids[0])] + 0.5 * pose.weights[@backingInt(lids[1])];
            sh[3] = std.math.clamp((shut - 0.35) / 0.55, 0, 1);
            // Separate closure from squint for the studio fold textures.
            if (types.studio) {
                frame.sh[i + 2][3] = pose.weights[@backingInt(lids[0])];
                frame.sh[i + 4][3] = pose.weights[@backingInt(if (i == 0) types.Channel.eyes_look_up_r else types.Channel.eyes_look_up_l)];
            }
        }
        frame.camera[3] = if (playing) in.playhead / 24 else @floatCast(@mod(self.rig.time, 4096));
        const lower: camera.Vec, const upper: camera.Vec = .{ self.vertices[self.lips[0]].pos, self.vertices[self.lips[1]].pos };
        const moved = upper - pose.head.apply(self.lip_rest);
        const gap = upper - lower;
        // The lips rest 5 mm in front of the teeth. Pushed forward into a ring, they let in much less light.
        const near = 5 / (5 + @max(0, camera.dot(pose.head.z, moved)));
        const light = near * near * near * near;
        frame.params[2] = light * @max(0, camera.dot(pose.head.y, moved));
        frame.params[3] = light * @sqrt(camera.dot(gap, gap));
    }

    fn buffer(self: *Avatar, kind: u32) []u8 {
        return switch (kind) {
            0 => std.mem.asBytes(&self.frame),
            1 => std.mem.sliceAsBytes(self.vertices),
            2 => std.mem.sliceAsBytes(self.statics),
            3 => std.mem.sliceAsBytes(self.indices),
            4 => std.mem.sliceAsBytes(&self.draws),
            5 => std.mem.sliceAsBytes(self.strands),
            6 => std.mem.asBytes(&self.input),
            7 => std.mem.asBytes(&self.rig.guide),
            8 => if (types.studio) std.mem.asBytes(&self.groom.uniform) else &.{},
            else => &.{},
        };
    }
};

/// Starts on a page and owns all of its last page.
fn allocPages(gpa: std.mem.Allocator, comptime T: type, count: usize) ![]T {
    const bytes = std.mem.alignForward(usize, count * @sizeOf(T), page);
    return @ptrCast((try gpa.alignedAlloc(u8, .fromByteUnits(page), bytes))[0 .. count * @sizeOf(T)]);
}

fn free(gpa: std.mem.Allocator, parts: []const types.Part) void {
    for (parts) |part| {
        gpa.free(part.vertices);
        gpa.free(part.statics);
        gpa.free(part.indices);
        gpa.free(part.head_weight);
        for (part.morphs) |morph| gpa.free(morph.delta);
        gpa.free(part.morphs);
    }
    gpa.free(parts);
}

var avatar: Avatar = undefined;

export fn avatar_init() void {
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    avatar.init(arena.allocator(), std.heap.page_allocator) catch @panic("out of memory");
}
export fn avatar_update(dt_seconds: f32) void {
    avatar.update(dt_seconds);
}
export fn avatar_buffer(kind: u32) [*]u8 {
    return avatar.buffer(kind).ptr;
}
export fn avatar_buffer_len(kind: u32) usize {
    return avatar.buffer(kind).len;
}

test {
    _ = camera;
    _ = deform;
    _ = @import("rig.zig");
}

test "init is the only allocation, buffers never move, and freeze restores the rest pose" {
    var counting: std.testing.FailingAllocator = .init(std.testing.allocator, .{});
    var arena: std.heap.ArenaAllocator = .init(counting.allocator());
    defer arena.deinit();
    const self = try std.testing.allocator.create(Avatar);
    defer std.testing.allocator.destroy(self);
    try self.init(arena.allocator(), counting.allocator());

    for ([_]u32{ 2, 3 }) |kind| try std.testing.expect(std.mem.isAligned(@intFromPtr(self.buffer(kind).ptr), page));

    const allocations = counting.allocations;
    var before: [8][]u8 = undefined;
    for (&before, 0..) |*b, kind| b.* = self.buffer(@intCast(kind));
    self.input.freeze = 1;
    self.update(1.0 / 60.0);
    const rest = try std.testing.allocator.dupe(types.Vertex, self.vertices);
    defer std.testing.allocator.free(rest);

    self.input.freeze = 0;
    var moved: f32 = 0;
    for (0..600) |i| {
        self.input.sample_count = 267;
        for (self.input.samples[0..267], 0..) |*s, k| s.* = 0.3 * @sin(0.05 * @as(f32, @floatFromInt((i * 267 + k) % 4000)));
        self.input.look_active = if (i > 300) 1 else 0;
        self.update(1.0 / 60.0);
        for (self.vertices, rest) |a, b| {
            for (a.pos ++ a.normal) |x| try std.testing.expect(std.math.isFinite(x));
            moved = @max(moved, @abs(a.pos[1] - b.pos[1]));
        }
    }
    try std.testing.expect(moved > 1 and moved < 60);
    self.input.freeze = 1;
    self.update(1.0 / 60.0);
    try std.testing.expectEqualSlices(types.Vertex, rest, self.vertices);

    try std.testing.expectEqual(allocations, counting.allocations);
    for (before, 0..) |b, kind| {
        const now = self.buffer(@intCast(kind));
        try std.testing.expect(b.ptr == now.ptr and b.len == now.len);
    }
}

test "a wink shuts his own left eye, at x > 0" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const self = try arena.allocator().create(Avatar);
    try self.init(arena.allocator(), std.testing.allocator);
    self.input.mood = 7;
    var least: [2]f32 = @splat(1); // over a second, so that a blink of both eyes does not count
    for (0..180) |i| {
        self.update(1.0 / 60.0);
        if (i >= 120) for (&least, self.frame.sh[0..2]) |*l, sh| {
            l.* = @min(l.*, sh[3]);
        };
    }
    try std.testing.expect(least[0] < 0.1 and least[1] > 0.9);
}
