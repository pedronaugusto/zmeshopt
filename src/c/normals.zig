//! meshoptimizer C declarations: normal generation.
//!
//! Mirrors the normal region of `meshoptimizer.h` exactly; listed in
//! `src/c.zig` for the ABI cross-check.

/// EXPERIMENTAL upstream: computes per-corner normals, averaged across every
/// edge whose faces meet at less than `crease_angle` radians (0 to pi).
/// `result` must hold `index_count * 3` floats; `indices` may be null for
/// unindexed input (same normals, slower). `smoothing` is a post-process of
/// at most ten passes; upstream recommends 0 to 5.
pub extern fn meshopt_generateNormals(result: [*]f32, indices: ?[*]const u32, index_count: usize, vertex_positions: [*]const f32, vertex_count: usize, vertex_positions_stride: usize, crease_angle: f32, smoothing: f32) void;
