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
                .lip_pucker_l, .lip_pucker_r => if (!shoulder and count == 24414) {
                    preservePucker(vertices, channel, first, delta);
                },
                else => {},
            };
            m.* = .{ .channel = channel, .first = first, .delta = delta };
        }
        // Fit after authoring the expression masks so the corner and cheek
        // travel stays the same. Only Claudia's LOD0 face uses this frame.
        if (material == .skin and !shoulder and count == 24414) {
            var arena: std.heap.ArenaAllocator = .init(temp);
            defer arena.deinit();
            const delta = try arena.allocator().alloc([3]f32, count);
            for (vertices, delta) |v, *d| d.* = cheekContour(v.pos);
            try addFairing(delta);
            // The profile is part of the rest shape at every expression.
            // Keep it separate from the smile-dependent cheek correction.
            try addOffsets(delta, profile);
            try addOffsets(delta, depth);
            for (vertices, delta) |v, *d| {
                const nose = nostril(.{ v.pos[0] + d[0], v.pos[1] + d[1], v.pos[2] + d[2] });
                for (d, nose) |*value, shift| value.* += shift;
                const move = socket(v.pos);
                d[1] += move[1];
                d[2] += move[2];
            }
            // Calibrated against the fitted face, including the existing rim.
            // Apply once, before normals and expression deltas are rebuilt.
            try addOffsets(delta, nasal_profile);
            for (vertices, delta) |v, *d| {
                const move = crease(.{ v.pos[0] + d[0], v.pos[1] + d[1], v.pos[2] + d[2] });
                for (d, move) |*value, shift| value.* += shift;
            }
            try @import("deform.zig").applyRestShape(arena.allocator(), vertices, indices, delta);
        }
        // The waterline and lid shadow share the same displacement.
        if (material == .tear) {
            for (vertices) |*v| shiftSocket(&v.pos, socket(v.pos));
        }
        return .{ .material = material, .vertices = vertices, .statics = statics, .indices = indices, .head_weight = weights, .morphs = shapes };
    }
};

pub fn addFairing(delta: [][3]f32) !void {
    try addOffsets(delta, @embedFile("cheek-fairing.bin"));
}

const profile = @embedFile("profile-fit.bin");
const depth = @embedFile("facial-depth.bin");
const nasal_profile = @embedFile("nasal-profile.bin");
// The remodelled face keeps the mouth of the published portrait when it
// smiles: what its closed and parted smiles lack of that, in 1/2048 mm.
const smiles = [2][]const u8{ @embedFile("closed-smile.bin"), @embedFile("parted-smile.bin") };

pub fn addSmile(delta: [][3]f32, parted: bool) !void {
    try scaleOffsets(delta, smiles[@intFromBool(parted)], 2048);
}

// Evens out the upper lip beside the commissures, in 1/2048 mm. In an open
// mouth its red would fold in behind the skin there, and its edge would hook
// up into the corner and sag next to it.
pub fn straightenCorners(delta: [][3]f32) !void {
    try scaleOffsets(delta, @embedFile("corner-edge.bin"), 2048);
}

const Offset = extern struct { vertex: u16, xyz: [3]i16 };

// Restore the sculpted pucker at full weight. Only the lips lose the
// neutral correction, with a continuous split across the two channels.
fn preservePucker(vertices: []const types.Vertex, channel: types.Channel, first: usize, delta: [][3]f32) void {
    for ([_][]const u8{ profile, depth }) |correction| {
        for (std.mem.bytesAsSlice(Offset, correction)) |row| {
            const k = row.vertex;
            if (k < first or k >= first + delta.len) continue;
            const p = vertices[k].pos;
            const mask = ramp((-p[1] - 49) / 8) * ramp((83 + p[1]) / 6);
            const left = ramp((p[0] + 7) / 14);
            const weight = mask * (if (channel == .lip_pucker_l) left else 1 - left);
            for (&delta[k - first], row.xyz) |*d, value| d.* -= weight * @as(f32, @floatFromInt(value)) / 4096;
        }
    }
}

// Sparse LOD0 offsets in 1/4096 mm, applied before rebuilding normals.
fn addOffsets(delta: [][3]f32, bytes: []const u8) !void {
    try scaleOffsets(delta, bytes, 4096);
}

fn scaleOffsets(delta: [][3]f32, bytes: []const u8, scale: f32) !void {
    if (bytes.len % @sizeOf(Offset) != 0) return error.InvalidFaceOffset;
    for (std.mem.bytesAsSlice(Offset, bytes)) |row| {
        if (row.vertex >= delta.len) return error.InvalidFaceOffset;
        for (&delta[row.vertex], row.xyz) |*d, value| d.* += @as(f32, @floatFromInt(value)) / scale;
    }
}

// Symmetric rest-pose correction in millimetres. Raise and recess the
// sill, then roll its outer end into the wing. Stretch the opening in
// depth around its midpoint so the arch survives a view from below.
fn nostril(p: [3]f32) [3]f32 {
    const x = @abs(p[0] - 0.60);
    const y = p[1];
    const z = p[2];
    if (x < 1 or x > 15 or y < -49 or y > -33 or z < 7 or z > 25) return @splat(0);
    const fade = ramp((x - 1) / 3) * ramp((15 - x) / 3) * ramp((y + 49) / 4) *
        ramp((-33 - y) / 4) * ramp((z - 7) / 4) * ramp((25 - z) / 4);
    const apex = bell(x - 6.10, 2.45) * bell(z - 20, 2.45) * bell(y + 41, 2.5);
    const arch = bell(x - 8.4, 2.52) * bell(z - 17.10, 2.69) * bell(y + 40.55, 2.72);
    const sill = bell(x - 6.75, 2.42) * bell(z - 15.58, 2.94) * bell(y + 42.8, 2.72);
    const tail = bell(x - 9.81, 2.44) * bell(z - 12.62, 2.85) * bell(y + 43.84, 2.50);
    // Close the gap at the turn and blend the slope onto the outer wing.
    const turn = bell(x - 9.25, 2.43) * bell(z - 13.52, 2.21) * bell(y + 40.65, 2.6);
    const side = bell(x - 10.93, 1.94) * bell(z - 14.15, 1.86) * bell(y + 42.72, 2.55);
    const span = bell(x - 7.1, 3.2) * bell(y + 41.4, 4.2) * bell(z - 16.9, 5.3);
    const sign: f32 = if (p[0] < 0.60) -1 else 1;
    return .{
        fade * sign * (0.73 * arch - 0.35 * tail + 0.14 * side - 0.40 * turn),
        fade * (0.68 * arch - 0.49 * apex + 0.19 * sill + 1.11 * tail + 0.70 * side * (z - 14.15)),
        fade * (0.73 * arch - 1.36 * sill + 1.34 * tail + 0.43 * span * (z - 16.9) + 0.48 * turn),
    };
}

fn bell(offset: f32, radius: f32) f32 {
    const t = offset / radius;
    return @exp(-t * t);
}

fn ramp(t: f32) f32 {
    const x = std.math.clamp(t, 0, 1);
    return x * x * (3 - 2 * x);
}

// The upper lid crease of the front photo, every 2 mm from 16 mm inside
// the pupil to 22 mm outside it. The photo looks down on the head by 8
// degrees and its pupils are 68 mm apart. Edge of the fold above the pupil
// and the lift that puts it on the photo's line, for each eye.
const crease_edge = [2][20]f32{
    .{ -2.0, 0.4, 2.0, 3.4, 4.5, 5.2, 5.7, 5.9, 5.8, 5.6, 5.3, 5.1, 5.0, 5.1, 5.0, 4.5, 3.7, 3.0, 2.0, 1.2 },
    .{ -1.6, 0.6, 2.2, 3.8, 5.0, 5.9, 6.5, 6.8, 6.8, 6.8, 6.7, 6.6, 6.4, 6.3, 6.2, 5.9, 5.2, 4.5, 3.0, 1.6 },
};
const crease_lift = [2][20]f32{
    .{ 0, 0.25, 0.5, 0.5, 0.35, 0.28, 0.28, 0.3, 0.42, 0.58, 0.76, 0.86, 0.82, 0.58, 0.3, 0.1, 0, -0.1, -0.1, 0 },
    .{ 0, 0.35, 0.75, 0.8, 0.6, 0.34, 0.12, 0, 0, 0, 0.1, 0.22, 0.26, 0.18, 0, -0.14, -0.2, -0.28, -0.3, 0 },
};

fn crease(p: [3]f32) [3]f32 {
    const mm = 0.9225;
    const x = ((@abs(p[0]) - 31.36) / mm + 16) / 2;
    if (x <= 0 or x >= 19 or p[2] < -28) return @splat(0);
    const y = (p[1] * @cos(@as(f32, std.math.degreesToRadians(8))) - p[2] * @sin(@as(f32, std.math.degreesToRadians(8))) - 0.36) / mm;
    const side: usize = @intFromBool(p[0] > 0);
    const i: usize = @intFromFloat(x);
    const t = x - @as(f32, @floatFromInt(i));
    const edge = std.math.lerp(crease_edge[side][i], crease_edge[side][i + 1], t);
    const lift = std.math.lerp(crease_lift[side][i], crease_lift[side][i + 1], t) * mm;
    // The skin tucked behind the fold moves with it. The lashes and the brow stay.
    const above = y - edge;
    const weight = if (above > 0) ramp((7.5 - above) / 6) else ramp((3.4 + above) / 3);
    return .{ 0, lift * weight, 0.5 * lift * weight };
}

// Head space in mm. The three-quarter views in turntable frames 42
// and 177 show a shallow transition from the malar ridge to the cheek.
// Keep the outer jaw, eye socket and mouth fixed on both sides.
pub fn cheekContour(p: [3]f32) [3]f32 {
    const x = @abs(p[0] - 0.61);
    const h = -p[1];
    if (x <= 23 or x >= 70 or h <= 10 or h >= 78 or p[2] <= -46) return @splat(0);
    const side = ramp((x - 23) / 18) * ramp((70 - x) / 16) * ramp((p[2] + 46) / 23);
    const mouth = ramp((h - 48) / 14) * ramp((41 - x) / 14);
    const weight = side * ramp((h - 10) / 9) * ramp((78 - h) / 18) * (1 - mouth);
    const high = (h - 35.5) / 11.2;
    const low = (h - 54) / 13;
    const move = weight * (2.12 * @exp(-low * low) - 2.26 * @exp(-high * high));
    const lateral: f32 = if (p[0] < 0) -0.63 else 0.63;
    return .{ lateral * move, 0, 0.81 * move };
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

// Carry the outer canthus back around the globe. This is continuous
// through the closed seam, with no displacement of the central lid,
// globe, gaze pivot or brow. Coordinates are in head-space millimetres.
fn socket(p: [3]f32) [3]f32 {
    const x = @abs(p[0]);
    const weight = ramp((x - 33) / 13) * ramp((62 - x) / 12) *
        ramp((p[2] + 36) / 14) * ramp((p[1] + 17) / 12) * ramp((13 - p[1]) / 12);
    return .{ 0, 0.50 * weight, -1.90 * weight };
}

fn shiftSocket(p: *[3]f32, d: [3]f32) void {
    p[1] += d[1];
    p[2] += d[2];
}

// Curve points in the archive are absolute. Move each lash with its
// root before rebinding to the fitted face, then let the outer fan
// curl up sooner so the tips clear the pupil in profile.
fn fitCurve(source: hair.Curve) hair.Curve {
    var curve = source;
    const root = curve.points[0];
    const move = socket(root);
    const outer = ramp((@abs(root[0]) - 34) / 11);
    const lift = if (curve.kind == 2 and curve.points[5][1] > root[1]) outer else 0;
    for (&curve.points, 0..) |*p, i| {
        const t = @as(f32, @floatFromInt(i)) / 5;
        const reach = p[2] - root[2];
        shiftSocket(p, move);
        p[1] += lift * t * (2.1 - 1.7 * t);
        p[2] -= lift * 0.37 * reach;
    }
    return curve;
}

const Portrait = struct { parts: []types.Part, lips: [2]u32, hair: hair.Hair };

pub fn build(gpa: Allocator, temp: Allocator) !Portrait {
    var r = Reader{ .data = @embedFile("claudia.bin") };
    if (!std.mem.eql(u8, r.take(u8, 4), "CLD1")) return error.UnknownPortrait;
    const parts = try temp.alloc(types.Part, r.word());
    const lips = r.take([2]u32, 1)[0];
    const count = r.word();
    for (parts) |*part| part.* = try r.part(temp);
    const strands = try hair.bind(gpa, parts[0], r.take(hair.Curve, count), fitCurve);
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

test "the neutral cheek tapers into the hollow on both sides without moving the lip or rim" {
    const right = cheekContour(.{ 48.61, -35, -11 });
    const left = cheekContour(.{ -47.39, -35, -11 });
    try std.testing.expect(right[0] < -1 and right[2] < -1.5);
    try std.testing.expectEqual([3]f32{ -right[0], 0, right[2] }, left);
    try std.testing.expect(cheekContour(.{ 45, -54, -13 })[2] > 1);
    for ([_][3]f32{ .{ 26, -68, 0 }, .{ 40, -8, 0 }, .{ 48, -80, -20 }, .{ 64, -35, -55 }, .{ 12, -38, 17 } }) |p| {
        try std.testing.expectEqual([3]f32{ 0, 0, 0 }, cheekContour(p));
    }
}

test "the first profile pass keeps the eye corners, mouth span and face width fixed" {
    const delta = try std.testing.allocator.alloc([3]f32, 24414);
    defer std.testing.allocator.free(delta);
    @memset(delta, @splat(0));
    try addOffsets(delta, profile);
    for (delta) |d| {
        try std.testing.expect(d[0] == 0);
        try std.testing.expect(d[1] * d[1] + d[2] * d[2] < 1.1 * 1.1);
    }
    for ([_]usize{ 24158, 2842, 18007, 17639, 8029, 9271, 11414, 16404 }) |index| {
        try std.testing.expectEqual([3]f32{ 0, 0, 0 }, delta[index]);
    }
    try std.testing.expect(delta[12270][2] < -0.5);
    try std.testing.expect(@abs(delta[18638][1]) < 0.1);
}

test "the outer lids turn around the globe symmetrically and keep the central lid fixed" {
    const right = socket(.{ 46, 0, -16 });
    try std.testing.expectEqual([3]f32{ 0, 0.50, -1.90 }, right);
    try std.testing.expectEqual(right, socket(.{ -46, 0, -16 }));
    for ([_][3]f32{ .{ 32, 0, -10 }, .{ 44, 13, -12 }, .{ -43, -17, -11 }, .{ 64, 0, -11 }, .{ -46, 0, -36 } }) |p| {
        try std.testing.expectEqual([3]f32{ 0, 0, 0 }, socket(p));
    }
}

test "facial depth keeps the horizontal span at the mouth, eyes, and cheek landmarks" {
    const delta = try std.testing.allocator.alloc([3]f32, 24414);
    defer std.testing.allocator.free(delta);
    @memset(delta, @splat(0));
    try addOffsets(delta, depth);
    for (delta) |d| {
        try std.testing.expect(@abs(d[0]) < 0.8);
        try std.testing.expect(d[0] * d[0] + d[1] * d[1] + d[2] * d[2] < 1.4 * 1.4);
    }
    for ([_]usize{ 24158, 2842, 18007, 17639, 8029, 9271, 11414, 16404 }) |index| {
        try std.testing.expectEqual(@as(f32, 0), delta[index][0]);
    }
}

test "base nostril correction mirrors the rim and leaves the septum, tip and upper lip alone" {
    const right = nostril(.{ 8.97, -40.7, 17.5 });
    const left = nostril(.{ -7.77, -40.7, 17.5 });
    try std.testing.expect(right[0] > 0 and right[1] > 0 and right[2] > 0);
    for (left, right, 0..) |a, b, i| {
        try std.testing.expectApproxEqAbs(if (i == 0) -b else b, a, 0.00001);
    }
    const sill = nostril(.{ 7.77, -42.9, 15.60 });
    try std.testing.expect(sill[1] > 0 and sill[2] < 0);
    const outer = nostril(.{ 10.1, -43.5, 13 });
    try std.testing.expect(outer[0] < 0 and outer[1] > 0 and outer[2] > 0);
    const sidewall = nostril(.{ 9.85, -40.65, 13.52 });
    try std.testing.expect(sidewall[0] < 0 and @abs(sidewall[2]) < 0.5);
    for ([_][3]f32{ .{ 0.6, -43, 16 }, .{ 4, -36, 27 }, .{ -6, -53, 12 }, .{ 17, -40, 14 } }) |point| {
        try std.testing.expectEqual([3]f32{ 0, 0, 0 }, nostril(point));
    }
}

test "the calibrated nasal profile preserves the eye and mouth landmarks" {
    const delta = try std.testing.allocator.alloc([3]f32, 24414);
    defer std.testing.allocator.free(delta);
    @memset(delta, @splat(0));
    try addOffsets(delta, nasal_profile);
    for (delta) |d| {
        try std.testing.expect(d[0] * d[0] + d[1] * d[1] + d[2] * d[2] < 1.6 * 1.6);
    }
    // Preserve the midline at the bridge and recess the lower rim.
    try std.testing.expect(delta[13104][0] == 0 and delta[13104][2] > 0);
    try std.testing.expect(delta[11863][2] < 0);
    for ([_]usize{ 24158, 2842, 18007, 17639, 8029, 9271, 11414, 16404 }) |index| {
        try std.testing.expectEqual([3]f32{ 0, 0, 0 }, delta[index]);
    }
}

test "the smile corrections stay small and leave the eyes, nose and neck alone" {
    const delta = try std.testing.allocator.alloc([3]f32, 24414);
    defer std.testing.allocator.free(delta);
    for ([_]bool{ false, true }) |parted| {
        @memset(delta, @splat(0));
        try addSmile(delta, parted);
        for (delta) |d| try std.testing.expect(d[0] * d[0] + d[1] * d[1] + d[2] * d[2] < 1.5 * 1.5);
        // The lips regain their height at the corners and depth at the centre.
        try std.testing.expect(delta[8029][1] > 0.3 and delta[9271][1] > 0.3);
        try std.testing.expect(delta[18640][2] > 0.5);
        for ([_]usize{ 24158, 2842, 18007, 17639, 13104, 11863, 11414, 16404 }) |index| {
            try std.testing.expectEqual([3]f32{ 0, 0, 0 }, delta[index]);
        }
    }
}

test "the straightened lip edge moves the commissures by less than a millimetre and keeps the lip centre and the face around the mouth in place" {
    const delta = try std.testing.allocator.alloc([3]f32, 24414);
    defer std.testing.allocator.free(delta);
    @memset(delta, @splat(0));
    try straightenCorners(delta);
    var most: f32 = 0;
    for (delta) |d| most = @max(most, d[0] * d[0] + d[1] * d[1] + d[2] * d[2]);
    try std.testing.expect(most > 0.25 and most < 1.5 * 1.5);
    for ([_]usize{ 8029, 9271 }) |index| {
        for (delta[index]) |d| try std.testing.expect(@abs(d) < 0.9);
    }
    for ([_]usize{ 18640, 8446 }) |index| {
        for (delta[index]) |d| try std.testing.expect(@abs(d) < 0.05);
    }
    for ([_]usize{ 24158, 2842, 18007, 17639, 13104, 11863, 11414, 16404 }) |index| {
        try std.testing.expectEqual([3]f32{ 0, 0, 0 }, delta[index]);
    }
}
