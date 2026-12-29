// Recorded GNM performance, retargeted to Claudia with the studio face evaluator.
const std = @import("std");
const camera = @import("camera.zig");
const types = @import("types.zig");
const deform = @import("deform.zig");
const Affine = camera.Affine;
const Vec = camera.Vec;
const Reader = @import("root").Reader;
const Allocator = std.mem.Allocator;

const count = 240;
const rank = 36;
const Joint = extern struct { q: [4]f32, position: [3]f32 };
const Key = extern struct {
    joints: [4]Joint, // chest, neck_01, neck_02, head
    eyes: [2][2]f32,
    blink: [2]f32,
    up: [2]f32,
    hair: [2]f32,
    modes: [rank]f32,
};
const Binding = extern struct { vertex: u32, weights: [3]f32 };

fn mix(a: f32, b: f32, t: f32) f32 {
    return a + t * (b - a);
}

// Key quaternions are in the same hemisphere. Normalize after interpolation
// so neither the head nor the body changes size between capture instants.
fn joint(a: Joint, b: Joint, t: f32, pivot: Vec) Affine {
    const Q = @Vector(4, f32);
    const v = @as(Q, a.q) + @as(Q, @splat(t)) * (@as(Q, b.q) - @as(Q, a.q));
    const q = v / @as(Q, @splat(@sqrt(@reduce(.Add, v * v))));
    const x, const y, const z, const w = .{ q[0], q[1], q[2], q[3] };
    const rot = Affine{
        .x = .{ 1 - 2 * (y * y + z * z), 2 * (x * y + z * w), 2 * (x * z - y * w) },
        .y = .{ 2 * (x * y - z * w), 1 - 2 * (x * x + z * z), 2 * (y * z + x * w) },
        .z = .{ 2 * (x * z + y * w), 2 * (y * z - x * w), 1 - 2 * (x * x + y * y) },
    };
    const from: Vec = a.position;
    return rot.carrying(pivot, from + camera.scale(@as(Vec, b.position) - from, t));
}

pub const Take = struct {
    bank: deform.Deform,
    pivots: [4][3]f32,
    keys: []align(1) const Key,
    neck: []align(1) const Binding,
    hair: Affine = .{},

    pub fn init(gpa: Allocator, temp: Allocator, parts: []const types.Part) !Take {
        var reader = Reader{ .data = @embedFile("performance.bin") };
        if (!std.mem.eql(u8, reader.take(u8, 4), "GNM1") or reader.word() != count or reader.word() != 24 or reader.word() != rank) return error.InvalidTake;
        const pivots = reader.take([4][3]f32, 1)[0];
        const keys = reader.take(Key, count);
        const neck = reader.take(Binding, reader.word());
        for (neck) |bind| if (bind.vertex >= parts[0].vertices.len) return error.InvalidBinding;

        // Separate bank in the same SIMD kernel. Recorded shape coefficients
        // never replace the live OpenXR channels or the microphone guide.
        const recorded = try temp.dupe(types.Part, parts);
        for (recorded, 0..) |*part, i| {
            part.morphs = &.{};
            if (i == 0) {
                const weights = try temp.alloc(f32, part.vertices.len);
                @memset(weights, 1);
                part.head_weight = weights;
            }
            if (i != 0 and part.material != .mouth and part.material != .tear) continue;
            if (reader.word() != part.vertices.len) return error.WrongTakeTopology;
            var shapes: std.ArrayList(types.Morph) = .empty;
            for (0..rank) |c| {
                const records = reader.take(extern struct { vertex: u16, xyz: [3]i16 }, reader.word());
                if (records.len == 0) continue;
                const first = records[0].vertex;
                const last = records[records.len - 1].vertex;
                if (last >= part.vertices.len) return error.WrongTakeTopology;
                const delta = try temp.alloc([3]f32, last - first + 1);
                @memset(delta, @splat(0));
                for (records) |rec| {
                    for (&delta[rec.vertex - first], rec.xyz) |*d, value| d.* = @as(f32, @floatFromInt(value)) / 1024;
                }
                try shapes.append(temp, .{ .channel = @fromBackingInt(@intCast(c)), .first = first, .delta = delta });
            }
            part.morphs = shapes.items;
        }
        if (reader.data.len != 0) return error.TrailingTakeData;
        return .{ .bank = try .init(gpa, temp, recorded), .pivots = pivots, .keys = keys, .neck = neck };
    }

    pub fn sample(self: *Take, frame: f32, gaze: *[2]Vec, vertices: []types.Vertex) deform.Pose {
        const f = std.math.clamp(frame, 0, count - 1);
        const idx: usize = @intFromFloat(f);
        const t = f - @floor(f);
        const a = self.keys[idx];
        const b = self.keys[@min(count - 1, idx + 1)];
        var bones: [4]Affine = undefined;
        for (&bones, self.pivots, a.joints, b.joints) |*bone, p, u, v| bone.* = joint(u, v, t, p);
        const head = bones[3];
        var pose = deform.Pose{ .head = head, .body = bones[0] };
        for (types.eye_center, 0..) |centre, i| {
            const yaw = mix(a.eyes[i][0], b.eyes[i][0], t);
            const pitch = mix(a.eyes[i][1], b.eyes[i][1], t);
            const eye = head.after(Affine.euler(yaw, 0, 0).after(Affine.euler(0, -pitch, 0)));
            gaze[i] = eye.z;
            pose.eyes[i] = eye.carrying(centre, head.apply(centre));
        }
        const swing = Affine.euler(-mix(a.hair[0], b.hair[0], t), 0, mix(a.hair[1], b.hair[1], t));
        const crown: Vec = .{ -1, 62, -100 };
        self.hair = head.after(swing.carrying(crown, crown));
        for (0..rank) |i| pose.weights[i] = mix(a.modes[i], b.modes[i], t);
        self.bank.run(&pose, vertices);
        // Only neck and shoulder vertices have non-head influences in the
        // face mesh. Recover their posed local coordinates and apply the
        // original spine and neck skin weights about their anatomical pivots.
        for (self.neck) |bind| {
            const v = &vertices[bind.vertex];
            const base: Vec = v.pos;
            const normal: Vec = v.normal;
            const local = head.unrotate(base - head.t);
            const n = head.unrotate(normal);
            var position = base;
            var direction = normal;
            for (bind.weights, 0..) |weight, j| {
                position += camera.scale(bones[j].apply(local) - base, weight);
                direction += camera.scale(bones[j].rotate(n) - normal, weight);
            }
            v.pos = position;
            v.normal = direction;
        }
        pose.weights = @splat(0);
        inline for (.{ types.Channel.eyes_closed_r, types.Channel.eyes_closed_l }, .{ types.Channel.eyes_look_up_r, types.Channel.eyes_look_up_l }, 0..) |blink, up, i| {
            pose.weights[@backingInt(blink)] = mix(a.blink[i], b.blink[i], t);
            pose.weights[@backingInt(up)] = mix(a.up[i], b.up[i], t);
        }
        return pose;
    }
};
