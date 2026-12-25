//! Idiomatic layer: normal generation.
//!
//! Slice-based wrapper over `src/c/normals.zig`. EXPERIMENTAL upstream.

const std = @import("std");
const check = @import("check.zig");
const failure_ = @import("failure.zig");
const c = @import("c.zig").normals;
const contract = @import("contract.zig");

/// How `generateNormals` shades a mesh.
pub const NormalOptions = struct {
    /// Radians, 0 to pi: faces meeting at less than this share a normal.
    crease_angle: f32,
    /// How far normals spread to their neighbours afterwards; upstream
    /// recommends 0 to 5, and runs one pass per unit, at most ten.
    smoothing: f32 = 0,
};

/// EXPERIMENTAL upstream: computes one unit normal per triangle corner,
/// averaged over the faces around it that meet at less than the crease
/// angle and wind the same way; zero where they are all degenerate. `result` holds one float3 per
/// index; `indices == null` treats the input as unindexed (same normals,
/// slower). `P`'s first 12 bytes are the position float3.
pub fn generateNormals(comptime P: type, result: [][3]f32, indices: ?[]const u32, positions: []const P, options: NormalOptions, failure: *failure_.Failure) failure_.Error!void {
    contract.checkVertex(P, 3);
    try failure_.apart(failure, .generate_normals, .{result}, .{ indices, positions });
    if (indices) |ix| try failure_.bounded(failure, .generate_normals, ix, positions.len);
    try failure_.placedEach(failure, .generate_normals, P, positions);
    const index_count = if (indices) |ix| ix.len else positions.len;
    try failure_.held(failure, .generate_normals, check.triangles(index_count));
    try failure_.held(failure, .generate_normals, check.room(result.len, index_count));
    // Upstream's own ceiling (tangentspace.cpp), a float above pi. NaN fails
    // both comparisons.
    try failure_.held(failure, .generate_normals, check.range(options.crease_angle >= 0 and options.crease_angle <= 3.1415927));
    try failure_.held(failure, .generate_normals, check.range(options.smoothing >= 0));
    c.meshopt_generateNormals(
        contract.floatsMut(result),
        if (indices) |ix| ix.ptr else null,
        index_count,
        contract.floatPtr(P, positions),
        positions.len,
        @sizeOf(P),
        options.crease_angle,
        // Upstream runs ten passes at most, but converts the count to an int
        // first, which a larger float overflows.
        @min(options.smoothing, 10),
    );
}

/// Two triangles folded a right angle along the edge from vertex 0 to 1:
/// one faces +Z, the other +Y. They walk the edge in opposite directions, as
/// neighbours do, which is what upstream shares a normal across.
const fold = [_][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
const fold_indices = [_]u32{ 0, 1, 2, 1, 0, 3 };

test generateNormals {
    var failure: failure_.Failure = .{};
    // Under a right angle the fold is hard: each corner has its face's normal.
    var hard: [6][3]f32 = undefined;
    try generateNormals([3]f32, &hard, &fold_indices, &fold, .{ .crease_angle = 0.5 }, &failure);
    for (hard, 0..) |normal, corner| {
        const face: [3]f32 = if (corner < 3) .{ 0, 0, 1 } else .{ 0, 1, 0 };
        for (normal, face) |have, want| try std.testing.expectApproxEqAbs(want, have, 1e-6);
    }
    // Over it, the two corners on the edge are averaged, the others not.
    var soft: [6][3]f32 = undefined;
    try generateNormals([3]f32, &soft, &fold_indices, &fold, .{ .crease_angle = 3 }, &failure);
    const half = @sqrt(0.5);
    for ([_]usize{ 0, 1, 3, 4 }) |corner| {
        for (soft[corner], [3]f32{ 0, half, half }) |have, want| try std.testing.expectApproxEqAbs(want, have, 1e-6);
    }
    try std.testing.expectApproxEqAbs(@as(f32, 1), soft[2][2], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1), soft[5][1], 1e-6);

    // Smoothing leaves unit normals, however much is asked for.
    var smoothed: [6][3]f32 = undefined;
    try generateNormals([3]f32, &smoothed, &fold_indices, &fold, .{ .crease_angle = 3, .smoothing = std.math.inf(f32) }, &failure);
    for (smoothed) |n| try std.testing.expectApproxEqAbs(@as(f32, 1), n[0] * n[0] + n[1] * n[1] + n[2] * n[2], 1e-5);
}

test "a crease or smoothing outside upstream's range is refused, NaN included" {
    var failure: failure_.Failure = .{};
    var result: [6][3]f32 = undefined;
    const nan = std.math.nan(f32);
    for ([_]NormalOptions{
        .{ .crease_angle = -0.1 },
        .{ .crease_angle = 3.2 },
        .{ .crease_angle = nan },
        .{ .crease_angle = 1, .smoothing = -1 },
        .{ .crease_angle = 1, .smoothing = nan },
    }) |options| try std.testing.expectError(error.OutOfRange, generateNormals([3]f32, &result, &fold_indices, &fold, options, &failure));
    try std.testing.expectEqual(failure_.Call.generate_normals, failure.frames()[0].call);
    try std.testing.expectError(error.BufferTooSmall, generateNormals([3]f32, result[0..5], &fold_indices, &fold, .{ .crease_angle = 1 }, &failure));
    try std.testing.expectError(error.OutOfRange, generateNormals([3]f32, &result, &fold_indices, fold[0..3], .{ .crease_angle = 1 }, &failure));
    try std.testing.expectError(error.NotTriangles, generateNormals([3]f32, &result, null, &fold, .{ .crease_angle = 1 }, &failure));
}
