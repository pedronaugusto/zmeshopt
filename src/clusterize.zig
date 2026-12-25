//! Idiomatic layer: meshlet building, meshlet optimization and cluster
//! bounds.
//!
//! Slice-based wrappers over `src/c/clusterize.zig`. The builders return the
//! meshlet prefix they filled; per-meshlet data slices come out of
//! `vertexSlice`/`triangleSlice` rather than hand-computed offsets.

const std = @import("std");
const check = @import("check.zig");
const failure_ = @import("failure.zig");
const c = @import("c.zig").clusterize;
const contract = @import("contract.zig");
// The three position-aware builders have a late float; they cross through
// src/abi_shim.c on every backend (src/shim.zig has the measurement).
const shim = @import("shim.zig");

pub const Meshlet = c.Meshlet;
pub const Bounds = c.Bounds;

/// One built meshlet's window into the shared vertex indirection buffer.
pub fn vertexSlice(meshlet: Meshlet, meshlet_vertices: []u32) []u32 {
    return meshlet_vertices[meshlet.vertex_offset..][0..meshlet.vertex_count];
}

/// One built meshlet's window into the shared micro index buffer.
pub fn triangleSlice(meshlet: Meshlet, meshlet_triangles: []u8) []u8 {
    return meshlet_triangles[meshlet.triangle_offset..][0 .. meshlet.triangle_count * 3];
}

/// Upstream's per-meshlet implementation limits, both halves of each
/// (clusterizer.cpp): under 3 vertices no triangle fits, and a
/// meshlet of 0 triangles is not a meshlet. A predicate rather than a run of
/// asserts because the limits are the contract every builder is gated on.
fn withinMeshletLimits(max_vertices: usize, min_triangles: usize, max_triangles: usize) bool {
    return max_vertices >= 3 and max_vertices <= 256 and
        min_triangles >= 1 and min_triangles <= max_triangles and max_triangles <= 512;
}

/// Upstream's limits for one built meshlet. The calls that take one keep
/// tables of these sizes on the stack (meshletutils.cpp).
fn checkMeshlet(vertex_count: usize, corner_count: usize) check.Error!void {
    try check.triangles(corner_count);
    try check.range(vertex_count <= 256 and corner_count / 3 <= 512);
}

/// The precondition gate the four builders share. `min_triangles` equals
/// `max_triangles` for the fixed-size pair, which is how upstream reduces
/// them to the flexible ones (clusterizer.cpp), and it is the count
/// `buildMeshletsBound` has to be asked with (meshoptimizer.h).
fn checkBuildBuffers(meshlets: []const Meshlet, meshlet_vertices: []u32, meshlet_triangles: []u8, index_count: usize, max_vertices: usize, min_triangles: usize, max_triangles: usize) check.Error!void {
    try check.triangles(index_count);
    try check.range(withinMeshletLimits(max_vertices, min_triangles, max_triangles));
    // The one destination whose size is a computed bound rather than a length
    // upstream can derive from the input (meshoptimizer.h).
    try check.room(meshlets.len, try meshletsBound(index_count, max_vertices, min_triangles));
    try check.room(meshlet_vertices.len, index_count);
    try check.room(meshlet_triangles.len, index_count);
}

/// Splits a mesh into meshlets; returns the filled prefix of `meshlets`
/// (size it with `buildMeshletsBound`; the two data buffers need
/// `indices.len` elements worst case). `cone_weight`, in 0 to 1, is 0 when
/// cone culling is unused, and trades cluster size for culling efficiency.
pub fn buildMeshlets(comptime V: type, meshlets: []Meshlet, meshlet_vertices: []u32, meshlet_triangles: []u8, indices: []const u32, vertices: []const V, max_vertices: usize, max_triangles: usize, cone_weight: f32, failure: *failure_.Failure) failure_.Error![]Meshlet {
    contract.checkVertex(V, 3);
    try failure_.apart(failure, .build_meshlets, .{ meshlets, meshlet_vertices, meshlet_triangles }, .{ indices, vertices });
    try failure_.held(failure, .build_meshlets, checkBuildBuffers(meshlets, meshlet_vertices, meshlet_triangles, indices.len, max_vertices, max_triangles, max_triangles));
    try failure_.held(failure, .build_meshlets, check.range(cone_weight >= 0 and cone_weight <= 1));
    try failure_.bounded(failure, .build_meshlets, indices, vertices.len);
    try failure_.placedAt(failure, .build_meshlets, V, vertices, indices);
    const n = shim.zmeshopt_shim_buildMeshlets(cone_weight, meshlets.ptr, meshlet_vertices.ptr, meshlet_triangles.ptr, indices.ptr, indices.len, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V), max_vertices, max_triangles);
    return meshlets[0..n];
}

/// `buildMeshlets` without positions, scanning the index buffer in order;
/// optimize for vertex cache first for best results.
/// Upstream allocates by `vertex_count`, and an allocation that fails ends the
/// process: hold a count from a file to the vertices the file has.
pub fn buildMeshletsScan(meshlets: []Meshlet, meshlet_vertices: []u32, meshlet_triangles: []u8, indices: []const u32, vertex_count: usize, max_vertices: usize, max_triangles: usize, failure: *failure_.Failure) failure_.Error![]Meshlet {
    try failure_.apart(failure, .build_meshlets_scan, .{ meshlets, meshlet_vertices, meshlet_triangles }, .{indices});
    try failure_.held(failure, .build_meshlets_scan, checkBuildBuffers(meshlets, meshlet_vertices, meshlet_triangles, indices.len, max_vertices, max_triangles, max_triangles));
    try failure_.bounded(failure, .build_meshlets_scan, indices, vertex_count);
    const n = c.meshopt_buildMeshletsScan(meshlets.ptr, meshlet_vertices.ptr, meshlet_triangles.ptr, indices.ptr, indices.len, vertex_count, max_vertices, max_triangles);
    return meshlets[0..n];
}

/// Worst-case meshlet count for the builders. For the flex/spatial builders
/// pass their `min_triangles` as `max_triangles`.
pub fn buildMeshletsBound(index_count: usize, max_vertices: usize, max_triangles: usize, failure: *failure_.Failure) failure_.Error!usize {
    return try failure_.held(failure, .build_meshlets_bound, meshletsBound(index_count, max_vertices, max_triangles));
}

/// `buildMeshletsBound`, checked here rather than left to
/// clusterizer.cpp because a caller sizes an array from the result:
/// `max_vertices` under 3 makes upstream's `max_vertices - 2` divisor 0 or a
/// near-SIZE_MAX wrap.
fn meshletsBound(index_count: usize, max_vertices: usize, max_triangles: usize) check.Error!usize {
    try check.triangles(index_count);
    try check.countable(index_count, 1);
    try check.range(withinMeshletLimits(max_vertices, max_triangles, max_triangles));
    return c.meshopt_buildMeshletsBound(index_count, max_vertices, max_triangles);
}

/// `buildMeshlets` with min/max triangle counts per meshlet
/// (`min_triangles <= max_triangles <= 512`); clusters over the expected size
/// by more than `split_factor`, 0 or more, are split when it is not 0.
/// `cone_weight` is as in `buildMeshlets`.
pub fn buildMeshletsFlex(comptime V: type, meshlets: []Meshlet, meshlet_vertices: []u32, meshlet_triangles: []u8, indices: []const u32, vertices: []const V, max_vertices: usize, min_triangles: usize, max_triangles: usize, cone_weight: f32, split_factor: f32, failure: *failure_.Failure) failure_.Error![]Meshlet {
    contract.checkVertex(V, 3);
    try failure_.apart(failure, .build_meshlets_flex, .{ meshlets, meshlet_vertices, meshlet_triangles }, .{ indices, vertices });
    try failure_.held(failure, .build_meshlets_flex, checkBuildBuffers(meshlets, meshlet_vertices, meshlet_triangles, indices.len, max_vertices, min_triangles, max_triangles));
    try failure_.held(failure, .build_meshlets_flex, check.range(cone_weight >= 0 and cone_weight <= 1));
    try failure_.held(failure, .build_meshlets_flex, check.atLeast(split_factor, 0));
    try failure_.bounded(failure, .build_meshlets_flex, indices, vertices.len);
    try failure_.placedAt(failure, .build_meshlets_flex, V, vertices, indices);
    const n = shim.zmeshopt_shim_buildMeshletsFlex(cone_weight, split_factor, meshlets.ptr, meshlet_vertices.ptr, meshlet_triangles.ptr, indices.ptr, indices.len, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V), max_vertices, min_triangles, max_triangles);
    return meshlets[0..n];
}

/// Meshlet builder optimizing cluster subdivision for raytracing;
/// `fill_weight`, 0 or more, trades cluster fill for SAH quality (0.5 is a
/// safe default).
pub fn buildMeshletsSpatial(comptime V: type, meshlets: []Meshlet, meshlet_vertices: []u32, meshlet_triangles: []u8, indices: []const u32, vertices: []const V, max_vertices: usize, min_triangles: usize, max_triangles: usize, fill_weight: f32, failure: *failure_.Failure) failure_.Error![]Meshlet {
    contract.checkVertex(V, 3);
    try failure_.apart(failure, .build_meshlets_spatial, .{ meshlets, meshlet_vertices, meshlet_triangles }, .{ indices, vertices });
    try failure_.held(failure, .build_meshlets_spatial, checkBuildBuffers(meshlets, meshlet_vertices, meshlet_triangles, indices.len, max_vertices, min_triangles, max_triangles));
    try failure_.held(failure, .build_meshlets_spatial, check.atLeast(fill_weight, 0));
    try failure_.bounded(failure, .build_meshlets_spatial, indices, vertices.len);
    try failure_.placedAt(failure, .build_meshlets_spatial, V, vertices, indices);
    const n = shim.zmeshopt_shim_buildMeshletsSpatial(fill_weight, meshlets.ptr, meshlet_vertices.ptr, meshlet_triangles.ptr, indices.ptr, indices.len, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V), max_vertices, min_triangles, max_triangles);
    return meshlets[0..n];
}

/// Reorders one meshlet's vertices and triangles for locality; pass the
/// slices `vertexSlice`/`triangleSlice` produce, at most 256 vertices and
/// 512 triangles.
pub fn optimizeMeshlet(meshlet_vertices: []u32, meshlet_triangles: []u8, failure: *failure_.Failure) failure_.Error!void {
    try failure_.apart(failure, .optimize_meshlet, .{ meshlet_vertices, meshlet_triangles }, .{});
    try failure_.held(failure, .optimize_meshlet, checkMeshlet(meshlet_vertices.len, meshlet_triangles.len));
    try failure_.bounded(failure, .optimize_meshlet, meshlet_triangles, meshlet_vertices.len);
    c.meshopt_optimizeMeshlet(meshlet_vertices.ptr, meshlet_triangles.ptr, meshlet_triangles.len / 3, meshlet_vertices.len);
}

/// `optimizeMeshlet` with a compression-oriented `level` ([0, 9]; ~3 is the
/// codec sweet spot). Levels >= 1 may rotate triangle corners, which changes
/// the provoking vertex and affects OMM data.
pub fn optimizeMeshletLevel(meshlet_vertices: []u32, meshlet_triangles: []u8, level: u4, failure: *failure_.Failure) failure_.Error!void {
    try failure_.apart(failure, .optimize_meshlet_level, .{ meshlet_vertices, meshlet_triangles }, .{});
    try failure_.held(failure, .optimize_meshlet_level, checkMeshlet(meshlet_vertices.len, meshlet_triangles.len));
    try failure_.held(failure, .optimize_meshlet_level, check.range(level <= 9));
    try failure_.bounded(failure, .optimize_meshlet_level, meshlet_triangles, meshlet_vertices.len);
    c.meshopt_optimizeMeshletLevel(meshlet_vertices.ptr, meshlet_vertices.len, meshlet_triangles.ptr, meshlet_triangles.len / 3, level);
}

/// Bounding volumes for a cluster given absolute indices (at most 256 unique
/// vertices, `indices.len / 3 <= 512`); `vertices` is the WHOLE mesh.
pub fn computeClusterBounds(comptime V: type, indices: []const u32, vertices: []const V, failure: *failure_.Failure) failure_.Error!Bounds {
    contract.checkVertex(V, 3);
    try failure_.held(failure, .compute_cluster_bounds, check.triangles(indices.len));
    try failure_.held(failure, .compute_cluster_bounds, check.range(indices.len / 3 <= 512));
    try failure_.bounded(failure, .compute_cluster_bounds, indices, vertices.len);
    try failure_.placedAt(failure, .compute_cluster_bounds, V, vertices, indices);
    return c.meshopt_computeClusterBounds(indices.ptr, indices.len, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V));
}

/// Bounding volumes for a built meshlet: pass the slices
/// `vertexSlice`/`triangleSlice` produce, at most 512 triangles, and the
/// whole mesh's vertices.
pub fn computeMeshletBounds(comptime V: type, meshlet_vertices: []const u32, meshlet_triangles: []const u8, vertices: []const V, failure: *failure_.Failure) failure_.Error!Bounds {
    contract.checkVertex(V, 3);
    try failure_.held(failure, .compute_meshlet_bounds, checkMeshlet(0, meshlet_triangles.len));
    try failure_.bounded(failure, .compute_meshlet_bounds, meshlet_vertices, vertices.len);
    try failure_.placedAt(failure, .compute_meshlet_bounds, V, vertices, meshlet_vertices);
    try failure_.bounded(failure, .compute_meshlet_bounds, meshlet_triangles, meshlet_vertices.len);
    return c.meshopt_computeMeshletBounds(meshlet_vertices.ptr, meshlet_triangles.ptr, meshlet_triangles.len / 3, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V));
}

/// Bounding sphere around points (or spheres, when `radii` is given — one
/// tightly packed float per point); only `center` and `radius` of the result
/// are set.
pub fn computeSphereBounds(comptime V: type, positions: []const V, radii: ?[]const f32, failure: *failure_.Failure) failure_.Error!Bounds {
    contract.checkVertex(V, 3);
    if (radii) |r| try failure_.held(failure, .compute_sphere_bounds, check.same(r.len, positions.len));
    try failure_.placedEach(failure, .compute_sphere_bounds, V, positions);
    return c.meshopt_computeSphereBounds(contract.floatPtr(V, positions), positions.len, @sizeOf(V), if (radii) |r| r.ptr else null, @sizeOf(f32));
}

/// Extracts meshlet-local vertex and triangle indices from absolute cluster
/// indices, such that `vertices[triangles[i]] == indices[i]`; returns the
/// unique vertex count. `indices.len / 3` is at most 512, and more than 256
/// different indices are refused.
pub fn extractMeshletIndices(vertices: []u32, triangles: []u8, indices: []const u32, failure: *failure_.Failure) failure_.Error!usize {
    try failure_.apart(failure, .extract_meshlet_indices, .{ vertices, triangles }, .{indices});
    try failure_.held(failure, .extract_meshlet_indices, check.triangles(indices.len));
    try failure_.held(failure, .extract_meshlet_indices, check.range(indices.len / 3 <= 512));
    try failure_.held(failure, .extract_meshlet_indices, check.room(vertices.len, @min(indices.len, 256)));
    try failure_.held(failure, .extract_meshlet_indices, check.room(triangles.len, indices.len));
    if (indices.len > 256) try failure_.held(failure, .extract_meshlet_indices, check.range(fewDifferent(indices)));
    return c.meshopt_extractMeshletIndices(vertices.ptr, triangles.ptr, indices.ptr, indices.len);
}

/// Whether at most 256 of `indices`, themselves at most 512 triangles, are
/// different: upstream numbers each in a table of 256 (meshletutils.cpp).
fn fewDifferent(indices: []const u32) bool {
    const slots = 1024;
    var seen: [slots]u32 = undefined;
    var used: std.bit_set.Static(slots) = .empty;
    var different: usize = 0;
    for (indices) |index| {
        var at: usize = (index *% 0x9e3779b1) >> 22;
        while (used.isSet(at) and seen[at] != index) at = (at + 1) % slots;
        if (used.isSet(at)) continue;
        if (different == 256) return false;
        used.set(at);
        seen[at] = index;
        different += 1;
    }
    return true;
}

/// A tetrahedron fan mesh big enough to split into several meshlets.
fn testMesh() struct { vertices: [66][3]f32, indices: [192]u32 } {
    var vertices: [66][3]f32 = undefined;
    vertices[0] = .{ 0, 0, 1 };
    vertices[1] = .{ 0, 0, -1 };
    for (2..66) |i| {
        const angle = @as(f32, @floatFromInt(i - 2)) * std.math.tau / 64.0;
        vertices[i] = .{ @cos(angle), @sin(angle), 0 };
    }
    var indices: [192]u32 = undefined;
    for (0..32) |i| {
        const a: u32 = @intCast(2 + i * 2);
        const b: u32 = @intCast(2 + (i * 2 + 2) % 64);
        indices[i * 6 ..][0..6].* = .{ 0, a, b, 1, b, a };
    }
    return .{ .vertices = vertices, .indices = indices };
}

test buildMeshlets {
    var failure: failure_.Failure = .{};
    const mesh = testMesh();
    const max_vertices = 16;
    const max_triangles = 8;
    var meshlets: [64]Meshlet = undefined;
    var meshlet_vertices: [mesh.indices.len]u32 = undefined;
    var meshlet_triangles: [mesh.indices.len]u8 = undefined;
    const built = try buildMeshlets([3]f32, &meshlets, &meshlet_vertices, &meshlet_triangles, &mesh.indices, &mesh.vertices, max_vertices, max_triangles, 0, &failure);

    try std.testing.expect(built.len >= mesh.indices.len / 3 / max_triangles);
    try std.testing.expect(built.len <= try buildMeshletsBound(mesh.indices.len, max_vertices, max_triangles, &failure));
    var total_triangles: usize = 0;
    for (built) |m| {
        try std.testing.expect(m.vertex_count <= max_vertices);
        try std.testing.expect(m.triangle_count <= max_triangles);
        total_triangles += m.triangle_count;
        const mv = vertexSlice(m, &meshlet_vertices);
        for (triangleSlice(m, &meshlet_triangles)) |local| {
            try std.testing.expect(local < m.vertex_count);
            try std.testing.expect(mv[local] < mesh.vertices.len);
        }
    }
    try std.testing.expectEqual(mesh.indices.len / 3, total_triangles);

    // Optimize and bound the first meshlet; the sphere must be sane.
    const first = built[0];
    try optimizeMeshlet(vertexSlice(first, &meshlet_vertices), triangleSlice(first, &meshlet_triangles), &failure);
    try optimizeMeshletLevel(vertexSlice(first, &meshlet_vertices), triangleSlice(first, &meshlet_triangles), 3, &failure);
    const bounds = try computeMeshletBounds([3]f32, vertexSlice(first, &meshlet_vertices), triangleSlice(first, &meshlet_triangles), &mesh.vertices, &failure);
    try std.testing.expect(bounds.radius > 0 and bounds.radius <= 2.5);
    try std.testing.expect(bounds.cone_cutoff <= 1.0);
}

test withinMeshletLimits {
    // The legal floor is 3 vertices and 1 triangle. 2 vertices makes
    // upstream's `max_vertices - 2` divisor 0 and fewer wraps it
    // (clusterizer.cpp), and 0 triangles per meshlet divides by 0 too.
    try std.testing.expect(withinMeshletLimits(3, 1, 1));
    try std.testing.expect(withinMeshletLimits(256, 1, 512));
    for ([_]usize{ 0, 1, 2, 257 }) |bad| {
        try std.testing.expect(!withinMeshletLimits(bad, 1, 8));
    }
    try std.testing.expect(!withinMeshletLimits(64, 0, 8));
    try std.testing.expect(!withinMeshletLimits(64, 9, 8));
    try std.testing.expect(!withinMeshletLimits(64, 1, 513));
}

test buildMeshletsBound {
    var failure: failure_.Failure = .{};
    // At the vertex floor the conservative divisor is 1, so the vertex limit
    // is one meshlet per index and dominates; at the ceiling the triangle
    // limit does.
    try std.testing.expectEqual(@as(usize, 9), try buildMeshletsBound(9, 3, 1, &failure));
    try std.testing.expectEqual(@as(usize, 3), try buildMeshletsBound(9, 256, 1, &failure));
    try std.testing.expectEqual(@as(usize, 1), try buildMeshletsBound(9, 256, 512, &failure));
}

test buildMeshletsScan {
    var failure: failure_.Failure = .{};
    const mesh = testMesh();
    var meshlets: [64]Meshlet = undefined;
    var meshlet_vertices: [mesh.indices.len]u32 = undefined;
    var meshlet_triangles: [mesh.indices.len]u8 = undefined;
    const built = try buildMeshletsScan(&meshlets, &meshlet_vertices, &meshlet_triangles, &mesh.indices, mesh.vertices.len, 16, 8, &failure);
    try std.testing.expect(built.len > 0);
}

test buildMeshletsFlex {
    var failure: failure_.Failure = .{};
    const mesh = testMesh();
    var meshlets: [64]Meshlet = undefined;
    var meshlet_vertices: [mesh.indices.len]u32 = undefined;
    var meshlet_triangles: [mesh.indices.len]u8 = undefined;
    const built = try buildMeshletsFlex([3]f32, &meshlets, &meshlet_vertices, &meshlet_triangles, &mesh.indices, &mesh.vertices, 32, 4, 8, 0, 2.0, &failure);
    try std.testing.expect(built.len > 0);
    for (built) |m| try std.testing.expect(m.triangle_count <= 8);
}

test checkBuildBuffers {
    var failure: failure_.Failure = .{};
    // The gate takes `meshlets` because that array's size is a bound the
    // caller computes rather than a length upstream derives. Sized exactly,
    // as the doc comments prescribe: the flexible builders have to be
    // bounded with `min_triangles`, and this array fits nothing looser.
    const mesh = testMesh();
    var storage: [64]Meshlet = undefined;
    var meshlet_vertices: [mesh.indices.len]u32 = undefined;
    var meshlet_triangles: [mesh.indices.len]u8 = undefined;
    const bound = try buildMeshletsBound(mesh.indices.len, 32, 4, &failure);
    try std.testing.expect(bound > try buildMeshletsBound(mesh.indices.len, 32, 8, &failure));
    try checkBuildBuffers(storage[0..bound], &meshlet_vertices, &meshlet_triangles, mesh.indices.len, 32, 4, 8);
    const built = try buildMeshletsFlex([3]f32, storage[0..bound], &meshlet_vertices, &meshlet_triangles, &mesh.indices, &mesh.vertices, 32, 4, 8, 0, 2.0, &failure);
    try std.testing.expect(built.len > 0 and built.len <= bound);
}

test buildMeshletsSpatial {
    var failure: failure_.Failure = .{};
    const mesh = testMesh();
    var meshlets: [64]Meshlet = undefined;
    var meshlet_vertices: [mesh.indices.len]u32 = undefined;
    var meshlet_triangles: [mesh.indices.len]u8 = undefined;
    const built = try buildMeshletsSpatial([3]f32, &meshlets, &meshlet_vertices, &meshlet_triangles, &mesh.indices, &mesh.vertices, 32, 4, 8, 0.5, &failure);
    try std.testing.expect(built.len > 0);
}

test computeClusterBounds {
    var failure: failure_.Failure = .{};
    const vertices = [_][3]f32{ .{ -1, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } };
    const indices = [_]u32{ 0, 1, 2 };
    const bounds = try computeClusterBounds([3]f32, &indices, &vertices, &failure);
    // One triangle: its normal cone is the face normal with zero spread.
    try std.testing.expect(bounds.radius > 0.9 and bounds.radius < 1.3);
    try std.testing.expectApproxEqAbs(@as(f32, 1), @abs(bounds.cone_axis[2]), 1e-3);
}

test computeSphereBounds {
    var failure: failure_.Failure = .{};
    const points = [_][3]f32{ .{ -2, 0, 0 }, .{ 2, 0, 0 } };
    const bounds = try computeSphereBounds([3]f32, &points, null, &failure);
    try std.testing.expectApproxEqAbs(@as(f32, 2), bounds.radius, 1e-3);
    const with_radii = try computeSphereBounds([3]f32, &points, &.{ 1, 1 }, &failure);
    try std.testing.expectApproxEqAbs(@as(f32, 3), with_radii.radius, 1e-3);
}

test extractMeshletIndices {
    var failure: failure_.Failure = .{};
    const indices = [_]u32{ 10, 20, 30, 30, 20, 40 };
    var vertices: [6]u32 = undefined;
    var triangles: [6]u8 = undefined;
    const unique = try extractMeshletIndices(&vertices, &triangles, &indices, &failure);
    try std.testing.expectEqual(@as(usize, 4), unique);
    for (indices, 0..) |want, i| {
        try std.testing.expectEqual(want, vertices[triangles[i]]);
    }
}

test "a meshlet optimization level past upstream's range is refused" {
    var failure: failure_.Failure = .{};
    var vertices = [_]u32{ 0, 1, 2 };
    var triangles = [_]u8{ 0, 1, 2 };
    try std.testing.expectError(error.OutOfRange, optimizeMeshletLevel(&vertices, &triangles, 10, &failure));
}

test "a meshlet triangle past the meshlet's vertices is refused, naming its position" {
    var failure: failure_.Failure = .{};
    var storage = [_]u32{ 0, 1, 2, 3 };
    var triangles = [_]u8{ 0, 1, 3 };
    try std.testing.expectError(error.OutOfRange, optimizeMeshlet(storage[0..3], &triangles, &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .optimize_meshlet, .reason = .index_out_of_range, .at = 2 }}, failure.frames());
    failure = .{};
    try std.testing.expectError(error.OutOfRange, optimizeMeshletLevel(storage[0..3], &triangles, 1, &failure));
    try std.testing.expectEqual(@as(u64, 2), failure.frames()[0].at);
}

test "a meshlet vertex past the vertices is refused, naming its position" {
    var failure: failure_.Failure = .{};
    const storage = [_][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 1, 0 } };
    try std.testing.expectError(error.OutOfRange, computeMeshletBounds([3]f32, &.{ 0, 3, 1 }, &.{ 0, 1, 2 }, storage[0..3], &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .compute_meshlet_bounds, .reason = .index_out_of_range, .at = 1 }}, failure.frames());
}

/// `corners` corners over `vertices` vertices, every vertex named.
fn fillCorners(comptime T: type, corners: []T, vertices: usize) void {
    for (corners, 0..) |*corner, i| corner.* = @intCast(i % vertices);
}

test "a meshlet past upstream's limits is refused, and one at them is not" {
    var failure: failure_.Failure = .{};
    const positions: [257][3]f32 = @splat(.{ 0, 1, 2 });
    var vertices: [257]u32 = undefined;
    fillCorners(u32, &vertices, 257);
    var triangles: [513 * 3]u8 = undefined;
    fillCorners(u8, &triangles, 256);

    try optimizeMeshlet(vertices[0..256], triangles[0 .. 512 * 3], &failure);
    try optimizeMeshletLevel(vertices[0..256], triangles[0 .. 512 * 3], 9, &failure);
    _ = try computeMeshletBounds([3]f32, vertices[0..256], triangles[0 .. 512 * 3], &positions, &failure);

    try std.testing.expectError(error.OutOfRange, optimizeMeshlet(&vertices, triangles[0..3], &failure));
    try std.testing.expectError(error.OutOfRange, optimizeMeshlet(vertices[0..256], &triangles, &failure));
    failure = .{};
    try std.testing.expectError(error.OutOfRange, optimizeMeshletLevel(&vertices, triangles[0..3], 1, &failure));
    try std.testing.expectError(error.OutOfRange, optimizeMeshletLevel(vertices[0..256], &triangles, 1, &failure));
    failure = .{};
    try std.testing.expectError(error.OutOfRange, computeMeshletBounds([3]f32, vertices[0..256], &triangles, &positions, &failure));
}

test "a cluster of more than 256 vertices or 512 triangles is refused" {
    var failure: failure_.Failure = .{};
    const positions: [257][3]f32 = @splat(.{ 0, 1, 2 });
    var corners: [513 * 3]u32 = undefined;
    var vertices: [257]u32 = undefined;
    var triangles: [513 * 3]u8 = undefined;
    fillCorners(u32, &corners, 256);
    try std.testing.expectEqual(@as(usize, 256), try extractMeshletIndices(&vertices, &triangles, corners[0 .. 512 * 3], &failure));
    try std.testing.expectError(error.OutOfRange, extractMeshletIndices(&vertices, &triangles, &corners, &failure));
    try std.testing.expectError(error.OutOfRange, computeClusterBounds([3]f32, &corners, &positions, &failure));
    fillCorners(u32, &corners, 257);
    try std.testing.expectError(error.OutOfRange, extractMeshletIndices(&vertices, &triangles, corners[0..258], &failure));
}

test fewDifferent {
    // Values that share a slot are told apart.
    var indices: [512 * 3]u32 = undefined;
    for (&indices, 0..) |*index, i| index.* = @intCast((i % 256) << 22);
    try std.testing.expect(fewDifferent(&indices));
    indices[1535] = 1;
    try std.testing.expect(!fewDifferent(&indices));
}

test "a builder's weight outside its range is refused, NaN among them" {
    var failure: failure_.Failure = .{};
    const mesh = testMesh();
    var meshlets: [128]Meshlet = undefined;
    var vertices: [mesh.indices.len]u32 = undefined;
    var triangles: [mesh.indices.len]u8 = undefined;
    for ([_]f32{ -0.5, 1.5, std.math.nan(f32) }) |bad| {
        failure = .{};
        try std.testing.expectError(error.OutOfRange, buildMeshlets([3]f32, &meshlets, &vertices, &triangles, &mesh.indices, &mesh.vertices, 16, 8, bad, &failure));
        try std.testing.expectError(error.OutOfRange, buildMeshletsFlex([3]f32, &meshlets, &vertices, &triangles, &mesh.indices, &mesh.vertices, 16, 8, 8, bad, 0, &failure));
    }
    for ([_]f32{ -0.5, std.math.nan(f32) }) |bad| {
        failure = .{};
        try std.testing.expectError(error.OutOfRange, buildMeshletsFlex([3]f32, &meshlets, &vertices, &triangles, &mesh.indices, &mesh.vertices, 16, 8, 8, 0, bad, &failure));
        try std.testing.expectError(error.OutOfRange, buildMeshletsSpatial([3]f32, &meshlets, &vertices, &triangles, &mesh.indices, &mesh.vertices, 16, 8, 8, bad, &failure));
    }
}

test "a builder limit upstream does not take is refused" {
    const mesh = testMesh();
    var meshlets: [256]Meshlet = undefined;
    var vertices: [mesh.indices.len]u32 = undefined;
    var triangles: [mesh.indices.len]u8 = undefined;
    const Limits = struct { vertices: usize = 16, min: usize = 8, max: usize = 8 };
    for ([_]Limits{ .{ .vertices = 2 }, .{ .vertices = 257 }, .{ .min = 0, .max = 0 }, .{ .min = 513, .max = 513 } }) |bad| {
        var failure: failure_.Failure = .{};
        try std.testing.expectError(error.OutOfRange, buildMeshletsBound(mesh.indices.len, bad.vertices, bad.max, &failure));
        try std.testing.expectError(error.OutOfRange, buildMeshletsScan(&meshlets, &vertices, &triangles, &mesh.indices, mesh.vertices.len, bad.vertices, bad.max, &failure));
        try std.testing.expectError(error.OutOfRange, buildMeshlets([3]f32, &meshlets, &vertices, &triangles, &mesh.indices, &mesh.vertices, bad.vertices, bad.max, 0, &failure));
    }
    for ([_]Limits{ .{ .vertices = 2 }, .{ .vertices = 257 }, .{ .min = 0 }, .{ .min = 9 }, .{ .max = 513 } }) |bad| {
        var failure: failure_.Failure = .{};
        try std.testing.expectError(error.OutOfRange, buildMeshletsFlex([3]f32, &meshlets, &vertices, &triangles, &mesh.indices, &mesh.vertices, bad.vertices, bad.min, bad.max, 0, 0, &failure));
        try std.testing.expectError(error.OutOfRange, buildMeshletsSpatial([3]f32, &meshlets, &vertices, &triangles, &mesh.indices, &mesh.vertices, bad.vertices, bad.min, bad.max, 0, &failure));
    }
}
