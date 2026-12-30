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
        if (material == .skin and statics[0].uv[0] < 0) {
            const attrs = std.mem.bytesAsSlice([6]f32, @as([]const u8, @embedFile("shoulders.bin")));
            if (count != attrs.len) return error.InvalidShoulders;
            for (statics, vertices, attrs) |*s, *v, row| {
                s.uv = row[0..2].*;
                s.aux = 16 + row[2];
                if (row[2] == 0) v.normal = row[3..6].*;
            }
        }
        if (material == .skin or material == .shirt) {
            for (vertices) |*v| {
                const x = v.pos[0];
                const t = std.math.clamp((@abs(x) - shoulder_start) / shoulder_span, 0, 1);
                if (t <= 0) continue;
                v.pos[0] = shoulderX(x);
                // Inverse transpose of the local change in width.
                v.normal[0] /= 1 - (6 * inset / shoulder_span) * t * (1 - t);
                v.normal = camera.normalize(v.normal);
            }
        }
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
            m.* = .{ .channel = channel, .first = first, .delta = delta };
        }
        return .{ .material = material, .vertices = vertices, .statics = statics, .indices = indices, .head_weight = weights, .morphs = shapes };
    }
};

fn ramp(t: f32) f32 {
    const x = std.math.clamp(t, 0, 1);
    return x * x * (3 - 2 * x);
}

// Median silhouette error across the six full-width takes is about 5%.
// Fit the shoulders in the bind pose, keeping the neck and collar fixed.
const shoulder_start = 147.0;
const shoulder_span = 53.0;
const inset = 9.0;
pub fn shoulderX(x: f32) f32 {
    const t = std.math.clamp((@abs(x) - shoulder_start) / shoulder_span, 0, 1);
    return x - std.math.copysign(inset * t * t * (3 - 2 * t), x);
}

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
