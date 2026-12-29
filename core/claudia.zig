//! Optional build entry point for the studio portrait. The same main.zig
//! exports, SIMD deformer, live rig and renderer are used for both portraits.
const std = @import("std");
const types = @import("types.zig");
const hair = @import("hair.zig");
const Allocator = std.mem.Allocator;

pub const is_claudia = !@import("builtin").is_test;
comptime {
    if (is_claudia) _ = @import("main.zig");
}

const Reader = struct {
    data: []const u8,

    fn take(self: *Reader, comptime T: type, count: usize) []align(1) const T {
        const bytes = count * @sizeOf(T);
        defer self.data = self.data[bytes..];
        return std.mem.bytesAsSlice(T, self.data[0..bytes]);
    }

    fn word(self: *Reader) u32 {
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
        }
        for (indices, self.take(u16, indices.len)) |*idx, value| idx.* = value;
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
            m.* = .{ .channel = channel, .first = first, .delta = delta };
        }
        return .{ .material = material, .vertices = vertices, .statics = statics, .indices = indices, .head_weight = weights, .morphs = shapes };
    }
};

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
