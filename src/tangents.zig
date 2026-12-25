//! Idiomatic layer: tangent space generation.
//!
//! Slice-based wrapper over `src/c/tangents.zig`.

const std = @import("std");
const check = @import("check.zig");
const failure_ = @import("failure.zig");
const c = @import("c.zig").tangents;
const contract = @import("contract.zig");

pub const TangentOptions = c.TangentOptions;

/// Computes per-corner tangents — normalized xyz plus
/// orientation w (+/-1); bitangent = `cross(normal, tangent.xyz) * w`.
/// `result` holds one float4 per index; `indices == null` treats the input
/// as unindexed (same tangents, slower). `P`'s first 12 bytes are the
/// position float3, `N`'s the unit normal float3, `U`'s first 8 the UV
/// float2.
pub fn generateTangents(comptime P: type, comptime N: type, comptime U: type, result: [][4]f32, indices: ?[]const u32, positions: []const P, normals: []const N, uvs: []const U, options: TangentOptions, failure: *failure_.Failure) failure_.Error!void {
    contract.checkVertex(P, 3);
    contract.checkVertex(N, 3);
    contract.checkVertex(U, 2);
    try failure_.apart(failure, .generate_tangents, .{result}, .{ indices, positions, normals, uvs });
    try failure_.held(failure, .generate_tangents, check.same(normals.len, positions.len));
    try failure_.held(failure, .generate_tangents, check.same(uvs.len, positions.len));
    if (indices) |ix| try failure_.bounded(failure, .generate_tangents, ix, positions.len);
    try failure_.placedEach(failure, .generate_tangents, P, positions);
    const index_count = if (indices) |ix| ix.len else positions.len;
    // tangentspace.cpp asserts the count either way, so unindexed input
    // has to be whole triangles too.
    try failure_.held(failure, .generate_tangents, check.triangles(index_count));
    try failure_.held(failure, .generate_tangents, check.room(result.len, index_count));
    c.meshopt_generateTangents(
        contract.floatsMut(result),
        if (indices) |ix| ix.ptr else null,
        index_count,
        contract.floatPtr(P, positions),
        positions.len,
        @sizeOf(P),
        contract.floatPtr(N, normals),
        @sizeOf(N),
        contract.floatPtr(U, uvs),
        @sizeOf(U),
        options,
    );
}

test generateTangents {
    var failure: failure_.Failure = .{};
    // A +Z-facing triangle with identity UVs: tangent is +X, w is +1.
    const positions = [_][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } };
    const normals = [_][3]f32{ .{ 0, 0, 1 }, .{ 0, 0, 1 }, .{ 0, 0, 1 } };
    const uvs = [_][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 } };
    const indices = [_]u32{ 0, 1, 2 };
    var tangents: [3][4]f32 = undefined;
    try generateTangents([3]f32, [3]f32, [2]f32, &tangents, &indices, &positions, &normals, &uvs, .{}, &failure);
    for (tangents) |t| {
        try std.testing.expectApproxEqAbs(@as(f32, 1), t[0], 1e-4);
        try std.testing.expectApproxEqAbs(@as(f32, 0), t[1], 1e-4);
        try std.testing.expectApproxEqAbs(@as(f32, 0), t[2], 1e-4);
        try std.testing.expectApproxEqAbs(@as(f32, 1), t[3], 1e-4);
    }

    // The unindexed path produces the same tangents.
    var unindexed: [3][4]f32 = undefined;
    try generateTangents([3]f32, [3]f32, [2]f32, &unindexed, null, &positions, &normals, &uvs, .{}, &failure);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&tangents), std.mem.sliceAsBytes(&unindexed));
}

test "an index past the positions is refused, naming its position" {
    var failure: failure_.Failure = .{};
    const storage = [_][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 1, 0 } };
    const uvs = [_][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } };
    var result: [3][4]f32 = undefined;
    try std.testing.expectError(error.OutOfRange, generateTangents([3]f32, [3]f32, [2]f32, &result, &.{ 0, 1, 3 }, storage[0..3], storage[0..3], uvs[0..3], .{}, &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .generate_tangents, .reason = .index_out_of_range, .at = 2 }}, failure.frames());
}
