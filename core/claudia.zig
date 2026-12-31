//! Optional build entry point for the studio portrait. The same main.zig
//! exports, SIMD deformer, live rig and renderer are used for both portraits.
const std = @import("std");
const types = @import("types.zig");
const hair = @import("hair.zig");
const Allocator = std.mem.Allocator;

pub const is_claudia = !@import("builtin").is_test;
pub const has_take = is_claudia and @import("studio_options").performance;
pub const Take = @import("performance.zig").Take;
comptime {
    if (is_claudia) _ = @import("main.zig");
}

// Feather the cheek between the orbital rim and the smile fold in bind
// space. The lower edge stays clear of the lips and dimples.
pub fn cheekWeight(pos: [3]f32) f32 {
    const x = @abs(pos[0]);
    const y = pos[1];
    if (x < 14 or x > 67 or y > -12 or y < -71 or pos[2] < -34) return 0;
    const edge = 65 + 6 * ramp((x - 27) / 13);
    return ramp((x - 14) / 24) * ramp((67 - x) / 16) * ramp((pos[2] + 34) / 21) *
        ramp((-y - 12) / 20) * ramp((edge + y) / (edge - 35));
}

// Shape Claudia's outer lips in bind space. Carry the upper and lower
// rims together as the corners rise, preserving the measured mouth span.
// Keep a little volume under the lateral upper lip as it stretches.
pub fn fitSmile(vertices: []const types.Vertex, statics: []const types.Static, first: usize, delta: [][3]f32) void {
    for (delta, first..) |*d, k| {
        const p = vertices[k].pos;
        const x = @abs(p[0] - 0.8);
        const y = @abs(p[1] + 68);
        if (x < 4 or x > 42 or y > 18 or p[2] < -16) continue;
        const local = ramp((42 - x) / 17) * ramp((18 - y) / 14) * ramp((p[2] + 16) / 14);
        const corner = local * ramp((x - 7) / 16);
        const upper = local * ramp((x - 4) / 11) * ramp((26 - x) / 6) *
            ramp((0.585 - statics[k].uv[1]) / 0.009) * ramp((p[2] + 4) / 8);
        const roll = upper * ramp((statics[k].uv[1] - 0.545) / 0.024);
        const lift = d[1];
        const pull = -d[2];
        d[0] += 0.085 * d[0] * roll;
        d[1] -= lift * (0.178 * corner + 0.104 * roll);
        d[2] += pull * (0.17 * corner + 0.165 * roll);
    }
}

pub const Reader = struct {
    data: []const u8,

    pub fn take(self: *Reader, comptime T: type, count: usize) []align(1) const T {
        const bytes = count * @sizeOf(T);
        defer self.data = self.data[bytes..];
        return std.mem.bytesAsSlice(T, self.data[0..bytes]);
    }

    pub fn word(self: *Reader) u32 {
        return self.take(u32, 1)[0];
    }

    fn part(self: *Reader, temp: Allocator) !types.Part {
        const material: types.Material = @fromBackingInt(@intCast(self.word()));
        const count = self.word();
        const indices = try temp.alloc(u32, self.word());
        const shapes = try temp.alloc(types.Morph, self.word());
        const vertices = try temp.alloc(types.Vertex, count);
        const statics = try temp.alloc(types.Static, count);
        const weights = try temp.alloc(f32, count);
        for (vertices, statics, weights) |*v, *s, *w| {
            v.* = self.take(types.Vertex, 1)[0];
            s.* = self.take(types.Static, 1)[0];
            w.* = self.take(f32, 1)[0];
            // Studio waterline uses U across the film and two undeformed
            // coordinates along the lid. Reuse its spare V and AO channels.
            if (material == .tear and s.aux == 7) {
                s.ao = v.pos[0];
                s.uv[1] = v.pos[1];
            }
        }
        const shoulder = material == .skin and statics[0].uv[0] < 0;
        if (shoulder) {
            const attrs = std.mem.bytesAsSlice([6]f32, @as([]const u8, @embedFile("shoulders.bin")));
            if (count != attrs.len) return error.InvalidShoulders;
            for (statics, vertices, attrs) |*s, *v, row| {
                s.uv = row[0..2].*;
                s.aux = 16 + row[2];
                if (row[2] == 0) v.normal = row[3..6].*;
            }
        }
        if (material == .skin) try Collar.apply(vertices, shoulder);
        for (indices, self.take(u16, indices.len)) |*idx, value| idx.* = value;
        if (material == .skin and statics[0].uv[0] >= 0) try taperLowerLip(temp, vertices, statics, indices);
        for (shapes) |*m| {
            const name = std.mem.sliceTo(self.take(u8, 32), 0);
            const channel = std.meta.stringToEnum(types.Channel, name) orelse return error.UnknownChannel;
            const size = self.word();
            const records = self.take(extern struct { vertex: u16, xyz: [3]i16 }, size);
            const first = records[0].vertex;
            const delta = try temp.alloc([3]f32, records[size - 1].vertex - first + 1);
            @memset(delta, @splat(0));
            for (records) |record| {
                for (&delta[record.vertex - first], record.xyz) |*d, value| d.* = @as(f32, @floatFromInt(value)) / 512;
            }
            // Fit the extent of the cheek on Claudia's smile shapes without
            // changing the GNM signals that drive eyelids and wrinkle detail.
            if (material == .skin and statics[0].uv[0] >= 0) switch (channel) {
                .cheek_raiser_l, .cheek_raiser_r, .cheek_puff_l, .cheek_puff_r, .lip_corner_puller_l, .lip_corner_puller_r, .dimpler_l, .dimpler_r => {
                    for (delta, first..) |*d, k| {
                        const w = cheekWeight(vertices[k].pos);
                        d[0] *= 1 - 0.63 * w;
                        d[1] *= 1 - 0.43 * w;
                        d[2] -= 0.75 * w * @max(0, d[2]);
                    }
                },
                else => {},
            };
            if (material == .skin and statics[0].uv[0] >= 0) switch (channel) {
                .lip_corner_puller_l, .lip_corner_puller_r, .dimpler_l, .dimpler_r => fitSmile(vertices, statics, first, delta),
                else => {},
            };
            m.* = .{ .channel = channel, .first = first, .delta = delta };
        }
        return .{ .material = material, .vertices = vertices, .statics = statics, .indices = indices, .head_weight = weights, .morphs = shapes };
    }
};

fn ramp(t: f32) f32 {
    const x = std.math.clamp(t, 0, 1);
    return x * x * (3 - 2 * x);
}

// Same LOD0 collar as the full-length character. The compact fit is baked
// offline so the portrait has no additional per-frame mesh passes.
pub const Collar = struct {
    const data = @embedFile("collar.bin");
    const counts = std.mem.bytesAsSlice(u32, data[4..16]);
    const Point = extern struct { vertex: u16, delta: [3]i16, normal: [3]i16, blend: u16 };
    pub const Weight = extern struct { vertex: u16, cervical: u16, head: u16, blend: u16 };

    fn apply(vertices: []types.Vertex, shoulder: bool) !void {
        const first = if (shoulder) counts[0] else 0;
        const last = first + counts[@intFromBool(shoulder)];
        if (!std.mem.eql(u8, data[0..4], "FIT1") or data.len != 16 + (counts[0] + counts[1]) * @sizeOf(Point) + counts[2] * @sizeOf(Weight))
            return error.InvalidCollar;
        const points = std.mem.bytesAsSlice(Point, data[16 + first * @sizeOf(Point) .. 16 + last * @sizeOf(Point)]);
        for (points) |row| {
            if (row.vertex >= vertices.len) return error.InvalidCollar;
            const v = &vertices[row.vertex];
            const blend = @as(f32, @floatFromInt(row.blend)) / 32767;
            for (0..3) |i| {
                v.pos[i] += @as(f32, @floatFromInt(row.delta[i])) / 512;
                v.normal[i] += blend * (@as(f32, @floatFromInt(row.normal[i])) / 32767 - v.normal[i]);
            }
            v.normal = camera.normalize(v.normal);
        }
    }

    pub fn weights() []align(1) const Weight {
        return std.mem.bytesAsSlice(Weight, data[16 + (counts[0] + counts[1]) * @sizeOf(Point) ..]);
    }
};

// The dry lower lip narrows before it meets the chin. Work on the
// neutral surface, leaving the contact line, corners and upper lip fixed.
fn taperLowerLip(temp: Allocator, vertices: []types.Vertex, statics: []types.Static, indices: []const u32) !void {
    var arena: std.heap.ArenaAllocator = .init(temp);
    defer arena.deinit();
    const scratch = arena.allocator();
    const delta = try scratch.alloc([3]f32, vertices.len);
    for (vertices, statics, delta) |v, *s, *d| {
        const u = s.uv[0] - 0.5;
        const t = s.uv[1];
        const side = @abs(u);
        d.* = @splat(0);
        if (side >= 0.115 or t <= 0.590 or t >= 0.651) continue;
        const flank = ramp((side - 0.006) / 0.041) * ramp((0.115 - side) / 0.042);
        const dry = ramp((t - 0.590) / 0.016) * ramp((0.651 - t) / 0.027);
        const w = flank * dry;
        // Narrow the rounded pad and taper the vermilion border into it.
        // Its colour, fine normals and roughness share one material UV.
        const inward = 0.045 * v.pos[0] * w;
        d.* = .{ -inward, 0.21 * w, 0.55 * @abs(inward) };
        s.uv[0] += 0.074 * u * w;
        s.uv[1] += 0.0012 * w;
    }
    try @import("deform.zig").applyRestShape(scratch, vertices, indices, delta);
}

test "lower lip tapers on both sides without moving the seam or centre" {
    const uvs = [_][2]f32{ .{ 0.44, 0.61 }, .{ 0.56, 0.61 }, .{ 0.50, 0.62 }, .{ 0.56, 0.59 }, .{ 0.55, 0.56 }, .{ 0.60, 0.67 } };
    var vertices: [uvs.len]types.Vertex = undefined;
    var statics: [uvs.len]types.Static = undefined;
    for (uvs, &vertices, &statics) |uv, *v, *s| {
        v.* = .{ .pos = .{ (uv[0] - 0.5) * 280, -uv[1] * 120, 0 }, .normal = .{ 0, 0, 1 } };
        s.* = .{ .uv = uv, .ao = 1, .aux = 0 };
    }
    const rest = vertices;
    try taperLowerLip(std.testing.allocator, &vertices, &statics, &.{ 0, 2, 1, 0, 1, 3 });
    for (0..2) |i| {
        try std.testing.expect(@abs(vertices[i].pos[0]) < @abs(rest[i].pos[0]));
        try std.testing.expect(@abs(statics[i].uv[0] - 0.5) > @abs(uvs[i][0] - 0.5));
    }
    try std.testing.expectApproxEqAbs(-vertices[0].pos[0], vertices[1].pos[0], 0.0001);
    for (2..uvs.len) |i| {
        try std.testing.expectEqual(rest[i].pos, vertices[i].pos);
        try std.testing.expectEqual(uvs[i], statics[i].uv);
    }
}

const Portrait = struct { parts: []types.Part, lips: [2]u32, hair: hair.Hair };

pub fn build(gpa: Allocator, temp: Allocator) !Portrait {
    var r = Reader{ .data = @embedFile("claudia.bin") };
    if (!std.mem.eql(u8, r.take(u8, 4), "CLD1")) return error.UnknownPortrait;
    const parts = try temp.alloc(types.Part, r.word());
    const lips = r.take([2]u32, 1)[0];
    const count = r.word();
    for (parts) |*part| part.* = try r.part(temp);
    const strands = try hair.bind(gpa, parts[0], r.take(hair.Curve, count));
    if (r.data.len != 0) return error.TrailingData;
    return .{ .parts = parts, .lips = lips, .hair = strands };
}

const camera = @import("camera.zig");

/// The studio hanging guides are integrated from this world transform and
/// elapsed time. The fourth component of params holds the render scale.
pub const GroomPose = struct {
    uniform: [6][4]f32 = @splat(@splat(0)),

    pub fn update(self: *GroomPose, head: camera.Affine, dt: f32) void {
        inline for (.{ head.x, head.y, head.z, head.t }, 0..) |v, i| {
            self.uniform[i] = .{ v[0], v[1], v[2], if (i == 3) 1 else 0 };
        }
        self.uniform[4][0] = dt;
    }
};
