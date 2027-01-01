// Copyright (C) 2026 David Dalcu. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
// Depth from the sun. Binding 0 only.
override FACE_LIGHT: bool = false;
@vertex fn vs(@location(0) pos: vec3f) -> @builtin(position) vec4f {
  if (FACE_LIGHT) { return face_clip(pos); }
  return frame.sun_view_proj * vec4f(pos, 1.0);
}
