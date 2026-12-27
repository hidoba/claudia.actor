// Copyright (C) 2026 David Dalcu. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
//! What makes him feel alive: gaze, blinks, breath, posture, a drifting half smile, and lips that follow the audio.
//! Angles are radians in head space: yaw toward the viewer's right, pitch up.
const std = @import("std");
const types = @import("types.zig");
const camera = @import("camera.zig");
const Affine = camera.Affine;
const Vec = camera.Vec;
const Pose = @import("deform.zig").Pose;
const Voice = @import("voice.zig").Voice;
const Channel = types.Channel;
const Random = std.Random;

const channel_count = @typeInfo(Channel).@"enum".field_names.len;
const Channels = @Vector(channel_count, f32);
const Angles = @Vector(2, f32);

const eye_middle = camera.scale(@as(Vec, types.eye_center[0]) + @as(Vec, types.eye_center[1]), 0.5);
/// The head turns about the top of the neck.
const neck = Vec{ 0, -105, -90 };
/// A guide turns the upper body about the base of the neck.
const neck_base = Vec{ 0, -166, -121 };

pub const Look = struct { x: f32, y: f32 };

pub const Rig = struct {
    time: f64 = 0,
    prng: Random.DefaultPrng = .init(65),
    blink: Blink = .{},
    eyes: Eyes = .{ .at = resting },
    voice: Voice = .{},
    breath: f32 = 0,
    turn: Spring(2) = .{},
    face: Spring(channel_count) = .{},
    /// Index into `moods`, chosen by the host.
    mood: usize = 0,
    feeling: Spring(channel_count) = .{},
    /// Written by the host, see types.Guide.
    guide: types.Guide = .{},
    guided: Spring(1) = .{},
    sway: Spring(2) = .{},
    pupil: f32 = rest_pupil,
    /// Unit gaze of each eye in the world.
    gaze: [2]Vec = @splat(.{ 0, 0, 1 }),

    pub fn update(self: *Rig, dt: f32, view: Affine, look: ?Look, samples: []const f32) Pose {
        self.time += dt;
        const t: f32 = @floatCast(self.time);
        const random = self.prng.random();
        const lens = camera.position(view);
        const distance = length(lens - eye_middle);

        // Where he looks: into the lens, or at a point beside it when the viewer points somewhere.
        var target = lens;
        if (look) |l| target += camera.scale(view.unrotate(.{ 0.35 * l.x, 0.26 * l.y, 0 }), distance);
        const wanted = comfortable(anglesTo(target));
        const jump = self.eyes.update(dt, wanted, look != null, random);
        self.blink.update(dt, jump, random);

        self.voice.update(dt, samples);
        // A guide that comes or goes takes the face over within a tenth of a second or two.
        const guided = self.guided.approach(.{std.math.clamp(self.guide.share, 0, 1)}, @splat(20), dt)[0];
        const alone = 1 - guided;
        const speech = self.voice.emphasis * alone;

        // Breath: in for 40% of the cycle, out slowly, a short rest.
        self.breath = @mod(self.breath + dt / (4.4 + 0.7 * wander(0.2 * t, 1)), 1);
        const air = if (self.breath < 0.4) ease(self.breath / 0.4) else settle((self.breath - 0.4) / 0.6);
        const body = Affine{ .x = .{ 1 + 0.003 * air, 0, 0 }, .y = .{ 0, 1, -0.012 * air }, .t = .{ 0, 1.2 * air, -0.012 * 170 * air } };

        // The head follows the eyes late and only part of the way, and never stands quite still.
        const follow = self.turn.approach((wanted - resting) * @as(Angles, .{ 0.26, 0.38 }), @splat(5), dt);
        const mood = &moods[@min(self.mood, moods.len - 1)];
        const sway = self.sway.approach(mood.sway, @splat(9), dt) * @as(Angles, @splat(@sin(11 * t)));
        const yaw = guided * self.guide.yaw + sway[0] + follow[0] + 0.012 * wander(0.55 * t, 2) + 0.02 * speech * wander(1.7 * t, 3);
        const pitch = guided * self.guide.pitch + sway[1] - follow[1] + 0.008 * wander(0.5 * t, 4) - 0.003 * air + 0.03 * speech * (0.5 + wander(2.3 * t, 5));
        const roll = guided * self.guide.roll + 0.010 * wander(0.4 * t, 6) - 0.15 * follow[0];
        const shift = Vec{ 1.3 * wander(0.35 * t, 7), 1.2 * air, 1.0 * wander(0.3 * t, 8) };
        const head = Affine.euler(yaw, pitch, roll).carrying(neck, neck + shift);

        const turned: Vec = camera.scale(self.guide.chest, guided);
        const chest = Affine.euler(turned[0], turned[1], turned[2]).carrying(neck_base, neck_base + camera.scale(self.guide.travel, guided));

        var pose = Pose{ .head = chest.after(head), .body = chest.after(body) };
        const shut = self.blink.shut();
        const seen = pose.head.unrotate(direction(self.eyes.at));
        const raised = std.math.asin(seen[1]) - resting[1];

        // Lips keep up with speech, and hurry when they shut, because an m or b lasts less than a tenth of a second. The rest of the
        // face takes its time.
        const speeds = @as(Channels, @splat(4)) + mouth * @as(Channels, @splat(51 + 125 * shutness(&self.voice)));
        const feeling: [channel_count]f32 = self.feeling.approach(mood.face, @splat(11), dt);
        // While he talks, the mouth belongs to the words.
        const left = @as(Channels, @splat(1)) - mouth * @as(Channels, @splat(@min(1, 1.6 * self.voice.talking)));
        pose.weights = self.face.approach(self.expression(t, @max(0, raised)), speeds, dt) * (@as(Channels, @splat(1)) - mouth * @as(Channels, @splat(guided))) + @as(Channels, feeling) * left;
        // The guide's motion is already smooth and in time, so it skips the springs.
        pose.weights = @as(Channels, pose.weights) + @as(Channels, self.guide.weights) * @as(Channels, @splat(guided));
        // Lids ride on the eyeball: both follow it up and down, the upper one further. Raised brows pull them open.
        for ([2][3]Channel{ .{ .blink_l, .squint_l, .brow_up_l }, .{ .blink_r, .squint_r, .brow_up_r } }, shut) |channel, blinking| {
            const s = @max(blinking, feeling[@backingInt(channel[0])]);
            const blink = &pose.weights[@backingInt(channel[0])];
            const squint = &pose.weights[@backingInt(channel[1])];
            const brow = &pose.weights[@backingInt(channel[2])];
            brow.* = @min(highest_brow, brow.*);
            const surprise = ease(brow.* * 2 / highest_brow - 1);
            const ride = Lids{ .blink = std.math.clamp(-1.4 * raised, -0.25, 0.35), .squint = squint.* - @min(0.4, 1.5 * @abs(raised)) };
            blink.* = mix(mix(ride.blink, @min(ride.blink, Lids.startled.blink), surprise), Lids.shut.blink, s);
            squint.* = mix(mix(ride.squint, @min(ride.squint, Lids.startled.squint), surprise), Lids.shut.squint, s);
        }
        pose.weights[@backingInt(Channel.brow_down)] += 0.08 * shut[0];

        // Eyes roll down a little under closing lids.
        self.aim(&pose, self.eyes.at + @as(Angles, .{ 0, -0.03 * shut[0] }), distance);
        self.pupil = rest_pupil + 0.07 * wander(1.3 * t, 9);
        return pose;
    }

    /// The exact rest pose, eyes on the lens as in the reference photos.
    pub fn rest(self: *Rig, view: Affine) Pose {
        var pose = Pose{};
        const lens = camera.position(view);
        self.aim(&pose, comfortable(anglesTo(lens)), length(lens - eye_middle));
        self.pupil = rest_pupil;
        return pose;
    }

    /// Both eyes converge on one point.
    fn aim(self: *Rig, pose: *Pose, angles: Angles, distance: f32) void {
        const point = eye_middle + camera.scale(direction(angles), distance);
        for (types.eye_center, &self.gaze, &pose.eyes) |center, *gaze, *eye| {
            const at = pose.head.apply(center);
            gaze.* = camera.normalize(point - at);
            const right = camera.normalize(camera.cross(pose.head.y, gaze.*));
            eye.* = (Affine{ .x = right, .y = camera.cross(gaze.*, right), .z = gaze.* }).carrying(center, at);
        }
    }

    /// The rest shape already has the narrowed eyes and the slight smile of the photos, so he stays close to it and leaves it only
    /// for a warmer smile now and then, never symmetric. The mouth is given over to speech while he talks.
    /// `raised` is how far the eyes look up, which takes the brows along.
    fn expression(self: *const Rig, t: f32, raised: f32) Channels {
        var out: Channels = @splat(0);
        const voice = &self.voice;
        const quiet = 1 - 0.7 * voice.talking;
        const amused = if (self.mood != 0) 0 else 0.06 * wander(0.23 * t, 10) + 0.8 * @max(0, wander(0.3 * t, 11) - 0.35);
        const narrow = 0.05 * wander(0.31 * t, 12) + 0.5 * @max(0, amused);
        set(&out, .smile_l, amused * quiet * (0.65 + 0.15 * wander(0.4 * t, 13)));
        set(&out, .smile_r, amused * quiet * (0.85 + 0.15 * wander(0.37 * t, 14)));
        set(&out, .cheek_raise, 0.6 * @max(0, amused) + 0.12 * voice.emphasis);
        set(&out, .squint_l, narrow * (1 + 0.25 * wander(0.45 * t, 15)));
        set(&out, .squint_r, narrow * (1 + 0.25 * wander(0.41 * t, 16)));
        const lift = 1.5 * raised + 0.35 * voice.emphasis * @max(0, wander(0.9 * t, 17));
        set(&out, .brow_up_l, @min(highest_brow, lift + 0.25 * @max(0, wander(0.43 * t, 18) - 0.25)));
        set(&out, .brow_up_r, @min(highest_brow, lift + 0.25 * @max(0, wander(0.41 * t, 19) - 0.25)));
        set(&out, .brow_down, 0.20 * @max(0, wander(0.37 * t, 20) - 0.25));
        speak(voice, &out);
        return out;
    }
};

/// How far the lips are shut for an m, b or p. Without certainty they come together to about a millimeter: that passes for an m, and
/// is normal for the n or d that it may be instead.
fn shutness(voice: *const Voice) f32 {
    return if (voice.seal > 0) 1 else 0.85 * ease((voice.lips.closed - 0.2) / 0.25);
}

/// Lets the mouth follow the voice. Shut lips and lips on the teeth win over everything else, or m, b, p, f, v would never read.
/// The poses are those of the reference pictures (ah, ee, oo, oh, fv, mbp); in running speech the network rarely asks for more than half.
fn speak(voice: *const Voice, out: *Channels) void {
    const lips = voice.lips;
    const active = @min(1, 1.6 * voice.talking);
    const shut = active * shutness(voice);
    const teeth = (active - shut) * ease((lips.teeth - 0.15) / 0.4);
    const free = (active - shut - teeth) * (0.6 + 0.4 * voice.loud);
    const round = ease(1.4 * lips.round);
    const open = free * lips.open;
    const spread = free * (1 - round) * lips.wide;
    const hiss = free * lips.hiss;
    // The pucker shuts the sides of the mouth against the jaw, so the two go together.
    const pucker_weight = (active - shut) * round * (1 - 0.8 * lips.open);
    set(out, .jaw_open, 0.02 * free + 0.64 * open + 0.28 * pucker_weight + 0.42 * spread * (1 - lips.hiss) + 0.03 * teeth);
    set(out, .lips_wide, 0.3 * spread);
    set(out, .lips_pucker, pucker_weight);
    set(out, .lips_press, 0.8 * shut);
    set(out, .upper_lip_up, 0.05 * open + 0.05 * spread + 0.2 * hiss);
    set(out, .lower_lip_down, (0.55 * open + 0.4 * @max(spread, hiss)) * (1 - 0.5 * round) + 0.7 * teeth);
    set(out, .lower_lip_in, 0.5 * teeth);
}

/// What the host can ask him to show, on top of all he does by himself. `sway` is how far the head swings, in radians.
const Mood = struct { face: Channels = @splat(0), sway: Angles = @splat(0) };
/// In the order of input[11], see ENGINE.md.
const moods = [_]Mood{
    .{},
    .{ .face = face(.{ .{ .smile_l, 0.85 }, .{ .smile_r, 0.95 }, .{ .cheek_raise, 0.5 }, .{ .squint_l, 0.35 }, .{ .squint_r, 0.35 } }) },
    .{ .face = face(.{ .{ .smile_l, 0.9 }, .{ .smile_r, 0.95 }, .{ .cheek_raise, 0.5 }, .{ .squint_l, 0.35 }, .{ .squint_r, 0.35 }, .{ .jaw_open, 0.23 }, .{ .upper_lip_up, 0.36 }, .{ .lower_lip_down, 0.29 } }) },
    .{ .face = face(.{ .{ .brow_up_l, highest_brow }, .{ .brow_up_r, highest_brow }, .{ .jaw_open, 0.42 }, .{ .lips_pucker, 0.6 }, .{ .lower_lip_down, 0.08 } }) },
    .{ .face = face(.{ .{ .frown, 1 }, .{ .brow_down, 0.15 } }) },
    .{ .face = face(.{ .{ .brow_down, 0.6 }, .{ .nose_wrinkle, 0.5 }, .{ .squint_l, 0.5 }, .{ .squint_r, 0.5 }, .{ .lips_press, 0.6 } }) },
    .{ .face = face(.{ .{ .lips_pucker, 1 }, .{ .jaw_open, 0.3 }, .{ .brow_up_l, 0.15 }, .{ .brow_up_r, 0.15 } }) },
    .{ .face = face(.{ .{ .blink_r, 1 }, .{ .smile_r, 0.7 }, .{ .smile_l, 0.25 }, .{ .cheek_raise, 0.3 } }) },
    .{ .sway = .{ 0, 0.09 } },
    .{ .sway = .{ 0.15, 0 } },
};
fn face(comptime weights: anytype) Channels {
    comptime var out: Channels = @splat(0);
    inline for (weights) |weight| set(&out, weight[0], weight[1]);
    return out;
}

/// Channel weights that belong together. `blink` alone is the slow, held closing in the picture with closed eyes, where the lower
/// lid sinks by 5 mm. `squint` lifts it again.
pub const Lids = struct {
    blink: f32,
    squint: f32,
    /// A quick blink: the upper lid falls by 7 mm, the lower one hardly moves.
    pub const shut: Lids = .{ .blink = 0.5, .squint = 1 };
    /// Half of the picture with raised brows. Wider lids let light through behind the eyeball at 45 degrees.
    pub const startled: Lids = .{ .blink = -0.12, .squint = -0.3 };
};
/// Higher brows tear a dark red notch into the outer corners of the eyes.
const highest_brow = 0.3;
fn mix(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

const rest_pupil = 1.6;
/// Gaze in the reference photos.
const resting = blk: {
    @setEvalBranchQuota(10000);
    break :blk anglesTo(camera.restPosition());
};

/// The channels that follow the voice.
const mouth: Channels = blk: {
    var s: Channels = @splat(0);
    for (.{ .jaw_open, .lips_pucker, .lips_wide, .lips_press, .upper_lip_up, .lower_lip_down, .lower_lip_in }) |c| set(&s, c, 1);
    break :blk s;
};

fn set(channels: *Channels, comptime channel: Channel, value: f32) void {
    channels[@backingInt(channel)] = value;
}

fn length(v: Vec) f32 {
    return @sqrt(camera.dot(v, v));
}
fn anglesTo(point: Vec) Angles {
    const d = camera.normalize(point - eye_middle);
    return .{ std.math.atan2(d[0], d[2]), std.math.asin(d[1]) };
}
fn direction(angles: Angles) Vec {
    return .{ @cos(angles[1]) * @sin(angles[0]), @sin(angles[1]), @cos(angles[1]) * @cos(angles[0]) };
}
/// Follows as far as eyes and neck go together, then gives up and looks ahead again instead of straining sideways.
fn comfortable(angles: Angles) Angles {
    const reach = 1 - ease((@abs(angles[0]) - 0.75) / 0.4);
    const yaw = std.math.clamp(angles[0], -0.75, 0.75);
    return .{ resting[0] + (yaw - resting[0]) * reach, resting[1] + (std.math.clamp(angles[1], -0.4, 0.4) - resting[1]) * reach };
}

fn ease(x: f32) f32 {
    const c = std.math.clamp(x, 0, 1);
    return c * c * (3 - 2 * c);
}
/// 1 to 0: leaves gently, moves fast early, and ends in a long tail.
fn settle(x: f32) f32 {
    const c = 1 - std.math.clamp(x, 0, 1);
    return c * c * c * (4 - 3 * c);
}
/// Smooth aimless motion, within -1..1 and mostly within -0.6..0.6. Each seed gives an unrelated track.
fn wander(t: f32, seed: f32) f32 {
    const rate = @Vector(4, f32){ 1, 2.17, 3.71, 6.13 };
    const phase = @Vector(4, f32){ 2.4, 4.1, 5.7, 7.9 };
    const size = @Vector(4, f32){ 0.42, 0.30, 0.18, 0.10 };
    return @reduce(.Add, @sin(rate * @as(@Vector(4, f32), @splat(t)) + phase * @as(@Vector(4, f32), @splat(seed))) * size);
}

/// Critically damped springs: smooth start, no overshoot, stable at any frame rate. Lags its goal by 2 / speed seconds.
fn Spring(comptime n: usize) type {
    const V = @Vector(n, f32);
    return struct {
        x: V = @splat(0),
        v: V = @splat(0),

        fn approach(self: *@This(), goal: V, speed: V, dt: f32) V {
            const h: V = @splat(dt);
            const decay = @exp(-speed * h);
            const away = self.x - goal;
            const step = (self.v + speed * away) * h;
            self.v = (self.v - speed * step) * decay;
            self.x = goal + (away + step) * decay;
            return self.x;
        }
    };
}

const Blink = struct {
    /// Seconds since the lids started to close. Negative while waiting for the next blink.
    t: f32 = -1.5,

    const close = 0.08;
    const hold = 0.01;
    const open = 0.26;

    fn update(self: *Blink, dt: f32, jump: f32, random: Random) void {
        self.t += dt;
        // Large gaze shifts usually bring a blink along.
        if (self.t < 0 and jump > 0.12 and random.float(f32) < 0.4) self.t = 0;
        if (self.t > close + hold + open + 0.02) {
            const x = random.float(f32);
            self.t = if (random.float(f32) < 0.14) -0.12 else -(1.6 + 5.5 * x * @sqrt(x));
        }
    }
    /// Closed fraction of each lid; the right one trails by a few milliseconds.
    fn shut(self: Blink) [2]f32 {
        return .{ curve(self.t), curve(self.t - 0.007) };
    }
    fn curve(t: f32) f32 {
        return if (t < close) ease(t / close) else settle((t - close - hold) / open);
    }
};

const Eyes = struct {
    /// Current gaze.
    at: Angles = @splat(0),
    /// Fixation point relative to what he looks at.
    offset: Angles = @splat(0),
    next_fixation: f32 = 0,
    /// Saccade under way: where it started, how long it takes, how far along it is. No saccade when duration is 0.
    from: Angles = @splat(0),
    duration: f32 = 0,
    t: f32 = 0,

    /// Returns the size of a saccade that starts now, else 0.
    fn update(self: *Eyes, dt: f32, wanted: Angles, watching: bool, random: Random) f32 {
        self.next_fixation -= dt;
        const move = self.next_fixation <= 0;
        if (move) self.fixate(watching, random);
        const goal = wanted + self.offset;
        self.t += dt;

        const gap = goal - self.at;
        const size = @sqrt(@reduce(.Add, gap * gap));
        var jump: f32 = 0;
        // A new fixation, or a target that ran away from smooth pursuit. Eyes need a moment between saccades.
        if (self.duration == 0 and (move or (size > 0.03 and self.t > 0.13))) {
            self.from = self.at;
            self.duration = 0.021 + 0.126 * size;
            self.t = dt;
            jump = size;
        }
        if (self.duration > 0) {
            const x = @min(self.t / self.duration, 1);
            const s = x * x * x * (10 - 15 * x + 6 * x * x);
            self.at = self.from + (goal - self.from) * @as(Angles, @splat(s));
            if (x == 1) {
                self.duration = 0;
                self.t = 0;
            }
        } else self.at += gap * @as(Angles, @splat(1 - @exp(-14 * dt)));
        return jump;
    }

    /// Eyes and mouth of someone a metre away, sometimes a short glance elsewhere, always with small errors.
    fn fixate(self: *Eyes, watching: bool, random: Random) void {
        const jitter = Angles{ random.floatNorm(f32), random.floatNorm(f32) } * @as(Angles, @splat(0.004));
        const pick = random.float(f32);
        self.next_fixation = 0.35 + 1.7 * random.float(f32);
        self.offset = jitter;
        if (watching) return;
        if (pick < 0.14) {
            const side: f32 = if (random.boolean()) 1 else -1;
            self.offset += .{ side * (0.13 + 0.12 * random.float(f32)), 0.08 * random.float(f32) - 0.06 };
            self.next_fixation = 0.5 + 0.7 * random.float(f32);
        } else if (pick < 0.48) {
            self.offset[0] -= 0.026;
        } else if (pick < 0.82) {
            self.offset[0] += 0.026;
        } else self.offset[1] -= 0.05;
    }
};

const frame_time = 1.0 / 60.0;

test "voices shape the mouth" {
    const expect = std.testing.expect;
    // Formants of a, i, u; then white noise through a high resonator for s.
    var speaker = Speaker{};
    const a = speaker.say(30, .{ 750, 1200, 2500 }, 1, 0);
    const m = speaker.say(6, .{ 250, 1100, 2200 }, 0.05, 0);
    _ = speaker.say(12, .{ 750, 1200, 2500 }, 1, 0);
    const i = speaker.say(30, .{ 280, 2250, 3000 }, 1, 0);
    const u = speaker.say(30, .{ 310, 800, 2300 }, 1, 0);
    const s = speaker.say(30, .{ 5200, 6000, 7000 }, 0, 0.1);
    try expect(a[jaw] > 0.2 and a[jaw] > 2 * i[jaw] and a[jaw] > 1.5 * u[jaw]);
    try expect(m[jaw] < 0.06 and m[press] > 0.35);
    try expect(u[pucker] > 0.6 and u[pucker] > 2 * i[pucker] and u[pucker] > 1.5 * a[pucker]);
    try expect(s[jaw] < 0.1 and s[@backingInt(Channel.lower_lip_down)] > 0.25);
    const end = speaker.say(60, .{ 750, 1200, 2500 }, 0, 0);
    for (end[jaw..]) |w| try expect(@abs(w) < 0.01);
}

const jaw = @backingInt(Channel.jaw_open);
const press = @backingInt(Channel.lips_press);
const pucker = @backingInt(Channel.lips_pucker);
var test_frame: types.Frame = undefined;
const front = camera.Shot{ .width = 1086, .height = 1448, .yaw = 0, .pitch = 0, .zoom = 1, .camera = 0 };

/// A 120 Hz pulse train and noise through three resonators.
const Speaker = struct {
    rig: Rig = .{},
    prng: Random.DefaultPrng = .init(3),
    state: [3][2]f32 = @splat(.{ 0, 0 }),
    tilt: f32 = 0,
    time: usize = 0,

    /// Channel weights at the end of a sound that lasts `frames` frames.
    fn say(self: *Speaker, frames: usize, formants: [3]f32, voice: f32, noise: f32) [channel_count]f32 {
        var pose = Pose{};
        for (0..frames) |_| {
            var samples: [267]f32 = undefined;
            for (&samples) |*out| {
                // Voice falls by 6 dB per octave before the resonators.
                self.tilt = 0.92 * self.tilt + @as(f32, if (self.time % 133 == 0) voice else 0);
                self.time += 1;
                var x = self.tilt + noise * self.prng.random().floatNorm(f32);
                for (formants, &self.state) |f, *last| {
                    const y = last.*;
                    const r = @exp(-std.math.pi * 80.0 / 16000.0);
                    const b = 2 * r * @cos(2 * std.math.pi * f / 16000);
                    const next = (1 - b + r * r) * x + b * y[0] - r * r * y[1];
                    last.* = .{ next, y[0] };
                    x = next;
                }
                out.* = x;
            }
            pose = self.rig.update(frame_time, camera.place(&test_frame, front), null, &samples);
        }
        return pose.weights;
    }
};

test "blinks close fast, open slowly and come at a natural pace" {
    var rig = Rig{};
    const view = camera.place(&test_frame, front);
    var blinks: usize = 0;
    var closing: usize = 0;
    var opening: usize = 0;
    var last: f32 = 0;
    const fps = 240;
    for (0..120 * fps) |_| {
        _ = rig.update(1.0 / @as(f32, fps), view, null, &.{});
        const shut = rig.blink.shut()[0];
        if (shut > last) closing += 1;
        if (shut < last) opening += 1;
        if (shut == 1 and last < 1) blinks += 1;
        last = shut;
    }
    try std.testing.expect(blinks >= 16 and blinks <= 50);
    try std.testing.expect(opening > 2 * closing);
}

test "a guide moves the mouth and the head, and gives them back" {
    const expect = std.testing.expect;
    var speaker = Speaker{};
    const alone = speaker.say(30, .{ 750, 1200, 2500 }, 1, 0);
    try expect(alone[jaw] > 0.2);
    speaker.rig.guide.share = 1;
    speaker.rig.guide.weights[pucker] = 0.6;
    const led = speaker.say(30, .{ 750, 1200, 2500 }, 1, 0);
    try expect(led[jaw] < 0.01 and @abs(led[pucker] - 0.6) < 0.01);
    speaker.rig.guide.weights[pucker] = 0.1;
    try expect(@abs(speaker.say(1, .{ 750, 1200, 2500 }, 1, 0)[pucker] - 0.1) < 0.01); // at once
    var turned = Rig{ .guide = .{ .share = 1, .yaw = 0.3 } };
    var straight = Rig{};
    var apart: f32 = 0;
    for (0..60) |_| {
        const view = camera.place(&test_frame, front);
        apart = turned.update(frame_time, view, null, &.{}).head.z[0] - straight.update(frame_time, view, null, &.{}).head.z[0];
    }
    try expect(@abs(apart - @sin(0.3)) < 0.02);
    var leaning = Rig{ .guide = .{ .share = 1, .chest = .{ 0.2, 0, 0.1 }, .travel = .{ 5, 0, 0 } } };
    var upright = Rig{};
    for (0..60) |_| {
        const view = camera.place(&test_frame, front);
        const a = leaning.update(frame_time, view, null, &.{});
        const b = upright.update(frame_time, view, null, &.{});
        try expect(@abs(length(a.head.apply(neck) - a.body.apply(neck)) - length(b.head.apply(neck) - b.body.apply(neck))) < 0.01); // the head stays on
        apart = a.body.z[0] - b.body.z[0];
    }
    try expect(@abs(apart - @sin(0.2)) < 0.01);
    speaker.rig.guide.share = 0;
    const back = speaker.say(60, .{ 750, 1200, 2500 }, 1, 0);
    try expect(@abs(back[jaw] - alone[jaw]) < 0.05 and @abs(back[pucker] - alone[pucker]) < 0.05);
}

test "moods show, leave the mouth to speech, and fade" {
    const expect = std.testing.expect;
    var speaker = Speaker{};
    speaker.rig.mood = 6; // kiss
    const kiss = speaker.say(60, .{ 750, 1200, 2500 }, 0, 0);
    try expect(kiss[pucker] > 0.95);
    try expect(speaker.say(60, .{ 750, 1200, 2500 }, 1, 0)[pucker] < 0.3);
    speaker.rig.mood = 0;
    try expect(speaker.say(90, .{ 750, 1200, 2500 }, 0, 0)[pucker] < 0.01);
}

test "eyes hold their target while the head moves" {
    var rig = Rig{};
    const view = camera.place(&test_frame, front);
    const target = camera.position(view) + camera.scale(view.unrotate(.{ 0.35 * 0.8, 0.26 * 0.3, 0 }), length(camera.position(view) - eye_middle));
    var worst: f32 = 0;
    var turned: f32 = 0;
    for (0..1200) |i| {
        const pose = rig.update(frame_time, view, .{ .x = 0.8, .y = 0.3 }, &.{});
        if (i < 60 or rig.blink.shut()[0] > 0) continue;
        for (types.eye_center, rig.gaze, pose.eyes) |center, gaze, eye| {
            worst = @max(worst, std.math.acos(@min(1, camera.dot(gaze, camera.normalize(target - pose.head.apply(center))))));
            // The mesh turns exactly with the gaze the shader sees.
            try std.testing.expectApproxEqAbs(1, camera.dot(gaze, eye.rotate(.{ 0, 0, 1 })), 1e-5);
        }
        turned = @max(turned, pose.head.z[0]);
    }
    try std.testing.expect(worst < 0.03); // under two degrees, all of it fixation error
    try std.testing.expect(turned > 0.04); // the head took part
}
