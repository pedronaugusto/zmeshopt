//! Idiomatic layer: cache, fetch, overdraw and coverage analyzers.
//!
//! Slice-based wrappers over `src/c/analyze.zig`. All four are diagnostics
//! over simplified hardware models — treat the numbers as relative quality
//! signals, not GPU predictions.

const std = @import("std");
const check = @import("check.zig");
const failure_ = @import("failure.zig");
const c = @import("c.zig").analyze;
const contract = @import("contract.zig");
const shim = @import("shim.zig");

pub const VertexCacheStatistics = c.VertexCacheStatistics;
pub const VertexFetchStatistics = c.VertexFetchStatistics;
pub const OverdrawStatistics = c.OverdrawStatistics;
pub const CoverageStatistics = c.CoverageStatistics;

/// Vertex transform cache statistics under a simplified FIFO model.
/// `cache_size` is at least 3, and `warp_size` too unless it is 0, which
/// skips that model, as a `primgroup_size` of 0 skips its own.
/// Upstream allocates by `vertex_count`, and an allocation that fails ends the
/// process: hold a count from a file to the vertices the file has.
pub fn analyzeVertexCache(indices: []const u32, vertex_count: usize, cache_size: u32, warp_size: u32, primgroup_size: u32, failure: *failure_.Failure) failure_.Error!VertexCacheStatistics {
    try failure_.held(failure, .analyze_vertex_cache, check.triangles(indices.len));
    try failure_.held(failure, .analyze_vertex_cache, check.range(cache_size >= 3 and (warp_size == 0 or warp_size >= 3)));
    try failure_.bounded(failure, .analyze_vertex_cache, indices, vertex_count);
    return c.meshopt_analyzeVertexCache(indices.ptr, indices.len, vertex_count, cache_size, warp_size, primgroup_size);
}

/// Vertex fetch statistics under a simplified direct-mapped cache model,
/// for a buffer of `vertex_count` vertices of type `V`.
/// Upstream allocates by `vertex_count`, and an allocation that fails ends the
/// process: hold a count from a file to the vertices the file has.
pub fn analyzeVertexFetch(comptime V: type, indices: []const u32, vertex_count: usize, failure: *failure_.Failure) failure_.Error!VertexFetchStatistics {
    contract.checkVertexSize(V);
    try failure_.bounded(failure, .analyze_vertex_fetch, indices, vertex_count);
    return c.meshopt_analyzeVertexFetch(indices.ptr, indices.len, vertex_count, @sizeOf(V));
}

/// Overdraw statistics from a software rasterizer. `V`'s first 12 bytes are
/// the position float3.
pub fn analyzeOverdraw(comptime V: type, indices: []const u32, vertices: []const V, failure: *failure_.Failure) failure_.Error!OverdrawStatistics {
    contract.checkVertex(V, 3);
    try failure_.held(failure, .analyze_overdraw, check.triangles(indices.len));
    try failure_.bounded(failure, .analyze_overdraw, indices, vertices.len);
    try failure_.placed(failure, .analyze_overdraw, V, vertices);
    return c.meshopt_analyzeOverdraw(indices.ptr, indices.len, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V));
}

/// Coverage statistics (per-axis covered viewport ratio) from a software
/// rasterizer.
pub fn analyzeCoverage(comptime V: type, indices: []const u32, vertices: []const V, failure: *failure_.Failure) failure_.Error!CoverageStatistics {
    contract.checkVertex(V, 3);
    try failure_.held(failure, .analyze_coverage, check.triangles(indices.len));
    // Out-parameter crossing via src/abi_shim.c: the all-float by-value
    // return is a measured self-hosted-backend miscompile (src/shim.zig).
    try failure_.bounded(failure, .analyze_coverage, indices, vertices.len);
    try failure_.placed(failure, .analyze_coverage, V, vertices);
    var stats: CoverageStatistics = undefined;
    shim.zmeshopt_shim_analyzeCoverage(&stats, indices.ptr, indices.len, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V));
    return stats;
}

test analyzeVertexCache {
    var failure: failure_.Failure = .{};
    const indices = [_]u32{ 0, 1, 2, 2, 1, 3 };
    const stats = try analyzeVertexCache(&indices, 4, 16, 0, 0, &failure);
    // 4 unique vertices in cache 16: each transforms exactly once.
    try std.testing.expectEqual(@as(u32, 4), stats.vertices_transformed);
    try std.testing.expectApproxEqRel(@as(f32, 2.0), stats.acmr, 1e-6);
    try std.testing.expectApproxEqRel(@as(f32, 1.0), stats.atvr, 1e-6);
}

test analyzeVertexFetch {
    var failure: failure_.Failure = .{};
    const indices = [_]u32{ 0, 1, 2 };
    const stats = try analyzeVertexFetch([3]f32, &indices, 3, &failure);
    try std.testing.expect(stats.bytes_fetched >= 3 * @sizeOf([3]f32));
    try std.testing.expect(stats.overfetch >= 1.0);
}

test analyzeOverdraw {
    var failure: failure_.Failure = .{};
    // Two identical overlapping triangles: every covered pixel shades twice.
    const vertices = [_][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } };
    const indices = [_]u32{ 0, 1, 2, 0, 1, 2 };
    const stats = try analyzeOverdraw([3]f32, &indices, &vertices, &failure);
    try std.testing.expectApproxEqRel(@as(f32, 2.0), stats.overdraw, 1e-6);
}

test analyzeCoverage {
    var failure: failure_.Failure = .{};
    // A quad spanning the whole XY bounding square covers that axis fully.
    const vertices = [_][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 1, 0 } };
    const indices = [_]u32{ 0, 1, 2, 2, 1, 3 };
    const stats = try analyzeCoverage([3]f32, &indices, &vertices, &failure);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), stats.coverage[2], 0.05);
}

test "a cache or a warp too small for a triangle is refused" {
    var failure: failure_.Failure = .{};
    try std.testing.expectError(error.OutOfRange, analyzeVertexCache(&.{ 0, 1, 2 }, 3, 2, 0, 0, &failure));
    try std.testing.expectError(error.OutOfRange, analyzeVertexCache(&.{ 0, 1, 2 }, 3, 16, 2, 0, &failure));
    _ = try analyzeVertexCache(&.{ 0, 1, 2 }, 3, 3, 3, 1, &failure);
}
