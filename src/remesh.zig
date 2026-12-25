//! Idiomatic layer: the voxel remesher.
//!
//! Slice-based wrappers over `src/c/remesh.zig`. EXPERIMENTAL upstream.

const std = @import("std");
const aegis = @import("aegis");
const check = @import("check.zig");
const failure_ = @import("failure.zig");
const c = @import("c.zig").remesh;
const contract = @import("contract.zig");

pub const RemeshOptions = c.RemeshOptions;

/// The voxel grid's cells per side.
pub const Resolution = aegis.int.Ranged(c_int, 4, 256);

/// Three corners' positions.
pub const Triangle = [3][3]f32;

/// EXPERIMENTAL upstream: an upper bound on the triangles `remesh` writes
/// for the same arguments, found by voxelizing the mesh.
pub fn remeshBound(comptime P: type, indices: []const u32, positions: []const P, resolution: Resolution, options: RemeshOptions, failure: *failure_.Failure) failure_.Error!usize {
    try checkMesh(P, .remesh_bound, indices, positions, failure);
    return call(P, null, 0, indices, positions, resolution, options);
}

/// EXPERIMENTAL upstream: writes a closed mesh approximating the original at
/// the grid's resolution and returns the triangles written, a prefix of
/// `destination`. Features closer than a voxel may merge. The corners are
/// unindexed; `generateVertexRemap` indexes them. A `destination` the mesh
/// does not fit is refused, partly written; `remeshBound` sizes one it does.
pub fn remesh(comptime P: type, destination: []Triangle, indices: []const u32, positions: []const P, resolution: Resolution, options: RemeshOptions, failure: *failure_.Failure) failure_.Error![]Triangle {
    try failure_.apart(failure, .remesh, .{destination}, .{ indices, positions });
    try checkMesh(P, .remesh, indices, positions, failure);
    const count = call(P, contract.floatsMut(destination), destination.len, indices, positions, resolution, options);
    try failure_.held(failure, .remesh, check.room(destination.len, count));
    return destination[0..count];
}

fn checkMesh(comptime P: type, name: failure_.Call, indices: []const u32, positions: []const P, failure: *failure_.Failure) failure_.Error!void {
    contract.checkVertex(P, 3);
    try failure_.held(failure, name, check.triangles(indices.len));
    try failure_.bounded(failure, name, indices, positions.len);
    try failure_.placed(failure, name, P, positions);
}

fn call(comptime P: type, destination: ?[*]f32, capacity: usize, indices: []const u32, positions: []const P, resolution: Resolution, options: RemeshOptions) usize {
    return c.meshopt_remesh(destination, capacity, indices.ptr, indices.len, contract.floatPtr(P, positions), positions.len, @sizeOf(P), resolution.raw(), options);
}

/// A unit cube, twelve outward triangles.
const cube = [_][3]f32{
    .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 1, 0 },
    .{ 0, 0, 1 }, .{ 1, 0, 1 }, .{ 0, 1, 1 }, .{ 1, 1, 1 },
};
const cube_indices = [_]u32{
    0, 2, 1, 1, 2, 3, 4, 5, 6, 5, 7, 6,
    0, 1, 4, 1, 5, 4, 2, 6, 3, 3, 6, 7,
    0, 4, 2, 2, 4, 6, 1, 3, 5, 3, 7, 5,
};

/// The volume a closed mesh encloses, positive when it faces outward.
fn volume(triangles: []const Triangle) f32 {
    var six: f32 = 0;
    for (triangles) |t| {
        const a, const b, const d = t;
        six += a[0] * (b[1] * d[2] - b[2] * d[1]) + a[1] * (b[2] * d[0] - b[0] * d[2]) + a[2] * (b[0] * d[1] - b[1] * d[0]);
    }
    return six / 6;
}

test remesh {
    const gpa = std.testing.allocator;
    var failure: failure_.Failure = .{};
    const resolution: Resolution = .literal(16);
    const bound = try remeshBound([3]f32, &cube_indices, &cube, resolution, .{ .solve = true }, &failure);
    try std.testing.expect(bound > 0);
    const storage = try gpa.alloc(Triangle, bound);
    defer gpa.free(storage);
    // A solid cube again, within the voxels its faces fall in.
    const solid = try remesh([3]f32, storage, &cube_indices, &cube, resolution, .{ .solve = true }, &failure);
    try std.testing.expect(solid.len > 0 and solid.len <= bound);
    try std.testing.expectApproxEqAbs(@as(f32, 1), volume(solid), 0.1);
    for (solid) |t| for (t) |corner| for (corner) |x| try std.testing.expect(x > -0.1 and x < 1.1);
}

test "a remesh that does not fit is refused, nothing written past the destination" {
    var failure: failure_.Failure = .{};
    var storage: [9]Triangle = undefined;
    const guard: Triangle = @splat(@splat(-77));
    storage[8] = guard;
    try std.testing.expectError(error.BufferTooSmall, remesh([3]f32, storage[0..8], &cube_indices, &cube, .literal(8), .{}, &failure));
    try std.testing.expectEqual(guard, storage[8]);
    try std.testing.expectError(error.OutOfRange, remesh([3]f32, &storage, &cube_indices, cube[0..7], .literal(8), .{}, &failure));
    try std.testing.expectError(error.NotTriangles, remeshBound([3]f32, cube_indices[0..4], &cube, .literal(8), .{}, &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{
        .{ .call = .remesh, .reason = .buffer_too_small },
        .{ .call = .remesh, .reason = .index_out_of_range, .at = 10 },
        .{ .call = .remesh_bound, .reason = .not_triangles },
    }, failure.frames());
}

test "remeshing no triangles gives none" {
    var failure: failure_.Failure = .{};
    try std.testing.expectEqual(@as(usize, 0), try remeshBound([3]f32, &.{}, &cube, .literal(4), .{}, &failure));
    try std.testing.expectEqual(@as(usize, 0), try remeshBound([3]f32, &.{}, &.{}, .literal(4), .{}, &failure));
}
