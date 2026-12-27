// Copyright (C) 2026 David Dalcu. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
//! Types shared by the core modules. Layouts marked extern are read directly by the GPU; see ENGINE.md.

pub const Vertex = extern struct { pos: [3]f32, normal: [3]f32 };
pub const Static = extern struct { uv: [2]f32, ao: f32, aux: f32 };
pub const Material = enum(u32) { skin, eyeball, tear, mouth, leather, shirt, metal };
pub const Draw = extern struct { material: Material, first_index: u32, index_count: u32, _pad: u32 = 0 };

/// Mirrors Frame in shaders/common.wgsl.
pub const Frame = extern struct {
    view_proj: [16]f32,
    sun_view_proj: [16]f32,
    camera: [4]f32,
    sun_dir: [4]f32,
    sun_color: [4]f32,
    viewport: [4]f32,
    eye: [2][4]f32,
    gaze: [2][4]f32,
    sh: [9][4]f32,
    params: [4]f32,
};

/// Facial controls, 0..1. "l" is the viewer's left, x < 0.
pub const Channel = enum {
    blink_l, blink_r, squint_l, squint_r,
    brow_up_l, brow_up_r, brow_down,
    smile_l, smile_r, frown, cheek_raise, nose_wrinkle,
    jaw_open, lips_pucker, lips_wide, lips_press, upper_lip_up, lower_lip_down, lower_lip_in,
};

/// A face made elsewhere, for example by a speech model or a face tracker, which the host writes for each update.
pub const Guide = extern struct {
    /// 0: he moves by himself. 1: the mouth and the nods of speech are the guide's. In between they blend.
    share: f32 = 0,
    /// Turn of the head in radians, on top of his own: toward the viewer's right, down, and tilted counter-clockwise as the viewer sees it.
    yaw: f32 = 0,
    pitch: f32 = 0,
    roll: f32 = 0,
    /// In the order of Channel. Those of the mouth replace his own, the others add to them.
    weights: [@typeInfo(Channel).@"enum".field_names.len]f32 = @splat(0),
    /// Turn of the upper body, which carries the head along: yaw, pitch and roll in radians as above, and how far it moves, in mm.
    chest: [3]f32 = @splat(0),
    travel: [3]f32 = @splat(0),
};

/// Offsets in mm for one channel, covering vertices first .. first + delta.len of its part.
pub const Morph = struct { channel: Channel, first: u32, delta: []const [3]f32 };

/// One mesh in rest pose, head space, mm. head_weight: 1 follows the head, 0 stays with the body.
pub const Part = struct {
    material: Material,
    vertices: []const Vertex,
    statics: []const Static,
    indices: []const u32,
    head_weight: []const f32,
    morphs: []const Morph = &.{},
};

pub const eye_center = [2][3]f32{ .{ -33.41, 3.28, -16.5 }, .{ 36.35, 1.95, -15 } };
pub const eye_radius = 12;
pub const strand_points = 7;
/// Hair strand as the GPU reads it: color and kind, then points root to tip with
/// w = radius in whole micrometers + brightness as the fraction.
pub const Strand = extern struct { color: [3]f32, kind: f32, points: [strand_points][4]f32 };
