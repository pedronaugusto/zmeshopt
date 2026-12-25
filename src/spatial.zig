//! Idiomatic layer: spatial sorting and clustering.
//!
//! Slice-based wrappers over `src/c/spatial.zig`.

const std = @import("std");
const check = @import("check.zig");
const failure_ = @import("failure.zig");
const c = @import("c.zig").spatial;
const contract = @import("contract.zig");

/// Generates a remap table (old vertex -> new vertex) ordering points for
/// spatial locality; apply with `remapVertexBuffer`. `destination.len` is the
/// vertex count.
pub fn spatialSortRemap(comptime V: type, destination: []u32, vertices: []const V, failure: *failure_.Failure) failure_.Error!void {
    contract.checkVertex(V, 3);
    try failure_.apart(failure, .spatial_sort_remap, .{destination}, .{vertices});
    try failure_.held(failure, .spatial_sort_remap, check.same(destination.len, vertices.len));
    try failure_.placed(failure, .spatial_sort_remap, V, vertices);
    c.meshopt_spatialSortRemap(destination.ptr, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V));
}

/// Reorders triangles for spatial locality into a new index buffer; the
/// result can feed other optimizers such as `optimizeVertexCache`.
pub fn spatialSortTriangles(comptime V: type, destination: []u32, indices: []const u32, vertices: []const V, failure: *failure_.Failure) failure_.Error!void {
    contract.checkVertex(V, 3);
    try failure_.apart(failure, .spatial_sort_triangles, .{destination}, .{ indices, vertices });
    try failure_.held(failure, .spatial_sort_triangles, check.triangles(indices.len));
    try failure_.held(failure, .spatial_sort_triangles, check.room(destination.len, indices.len));
    try failure_.bounded(failure, .spatial_sort_triangles, indices, vertices.len);
    try failure_.placedTriangles(failure, .spatial_sort_triangles, V, vertices, indices);
    c.meshopt_spatialSortTriangles(destination.ptr, indices.ptr, indices.len, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V));
}

/// Reorders points into spatial clusters of `cluster_size`, 1 or more (only
/// the last chunk is smaller), writing an index buffer of `vertices.len`
/// elements.
pub fn spatialClusterPoints(comptime V: type, destination: []u32, vertices: []const V, cluster_size: usize, failure: *failure_.Failure) failure_.Error!void {
    contract.checkVertex(V, 3);
    try failure_.apart(failure, .spatial_cluster_points, .{destination}, .{vertices});
    try failure_.held(failure, .spatial_cluster_points, check.same(destination.len, vertices.len));
    try failure_.held(failure, .spatial_cluster_points, check.range(cluster_size > 0));
    try failure_.placed(failure, .spatial_cluster_points, V, vertices);
    c.meshopt_spatialClusterPoints(destination.ptr, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V), cluster_size);
}

test spatialSortRemap {
    var failure: failure_.Failure = .{};
    const vertices = [_][3]f32{ .{ 0, 0, 0 }, .{ 50, 0, 0 }, .{ 0.1, 0, 0 }, .{ 50.1, 0, 0 } };
    var remap: [4]u32 = undefined;
    try spatialSortRemap([3]f32, &remap, &vertices, &failure);
    // A valid remap is a permutation...
    var seen = @as([4]bool, @splat(false));
    for (remap) |i| seen[i] = true;
    for (seen) |s| try std.testing.expect(s);
    // ...and spatial neighbors land next to each other.
    const distance_01 = @max(remap[0], remap[2]) - @min(remap[0], remap[2]);
    try std.testing.expectEqual(@as(u32, 1), distance_01);
}

test spatialSortTriangles {
    var failure: failure_.Failure = .{};
    const vertices = [_][3]f32{
        .{ 0, 0, 0 },  .{ 1, 0, 0 },  .{ 0, 1, 0 },
        .{ 90, 0, 0 }, .{ 91, 0, 0 }, .{ 90, 1, 0 },
    };
    const indices = [_]u32{ 0, 1, 2, 3, 4, 5 };
    var sorted: [6]u32 = undefined;
    try spatialSortTriangles([3]f32, &sorted, &indices, &vertices, &failure);
    // Triangles stay intact (each output triple is one input triangle).
    for (0..2) |t| {
        const first = sorted[t * 3];
        try std.testing.expect(first == 0 or first == 3);
        try std.testing.expectEqual(first + 1, sorted[t * 3 + 1]);
        try std.testing.expectEqual(first + 2, sorted[t * 3 + 2]);
    }
}

test "triangles are refused by the extent of their centroids, which upstream divides by" {
    var failure: failure_.Failure = .{};
    // The six orders of one triangle. Its vertices are 2.6e-30 apart; its
    // centroids differ by their rounding, 3.8e-37.
    const vertices = [_][3]f32{ .{ 1.1e-30, 0, 0 }, .{ 2.3e-30, 0, 0 }, .{ 3.7e-30, 0, 0 } };
    const orders = [_]u32{ 0, 1, 2, 0, 2, 1, 1, 0, 2, 1, 2, 0, 2, 0, 1, 2, 1, 0 };
    var sorted: [orders.len]u32 = undefined;
    try std.testing.expectError(error.OutOfRange, spatialSortTriangles([3]f32, &sorted, &orders, &vertices, &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .spatial_sort_triangles, .reason = .out_of_range }}, failure.frames());
    // One triangle has one centroid, however small it is.
    failure = .{};
    const small = [_][3]f32{ .{ 0, 0, 0 }, .{ 1e-37, 0, 0 }, .{ 0, 1e-37, 0 } };
    try spatialSortTriangles([3]f32, sorted[0..3], &.{ 0, 1, 2 }, &small, &failure);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, sorted[0..3]);
}

test spatialClusterPoints {
    var failure: failure_.Failure = .{};
    var vertices: [8][3]f32 = undefined;
    for (&vertices, 0..) |*v, i| {
        const far: f32 = if (i % 2 == 1) 100 else 0;
        v.* = .{ @as(f32, @floatFromInt(i)) * 0.1 + far, 0, 0 };
    }
    var clustered: [8]u32 = undefined;
    try spatialClusterPoints([3]f32, &clustered, &vertices, 4, &failure);
    // The first cluster of 4 is entirely one spatial group.
    const first_group = vertices[clustered[0]][0] >= 50;
    for (clustered[0..4]) |i| {
        try std.testing.expectEqual(first_group, vertices[i][0] >= 50);
    }
}

test "clusters of no points are refused" {
    var failure: failure_.Failure = .{};
    const vertices = [_][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 } };
    var destination: [2]u32 = undefined;
    try std.testing.expectError(error.OutOfRange, spatialClusterPoints([3]f32, &destination, &vertices, 0, &failure));
}
