//! What every call that takes a mesh refuses alike. One list of the calls,
//! made with whatever indices a test gives.
const std = @import("std");
const zmeshopt = @import("../zmeshopt.zig");
const check = @import("../check.zig");

const P = [3]f32;
const Uv = [2]f32;

/// Three vertices, and room for what any call here makes of two triangles.
const Room = struct {
    vertices: [3]P = .{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } },
    uvs: [3]Uv = .{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 } },
    indices: [8]u32 = undefined,
    words: [64]u32 = undefined,
    more: [64]u32 = undefined,
    ints: [8]c_int = undefined,
    bytes: [256]u8 = undefined,
    meshlets: [16]zmeshopt.Meshlet = undefined,
    corners: [8]P = undefined,
    tangents: [8][4]f32 = undefined,
    triangles: [8]zmeshopt.RemeshTriangle = undefined,
};

const Asks = enum { triangles, indices };

/// Makes every call that asks for `asks` with `corners`, and expects `want`
/// of each, its frame naming the call's own refusal.
fn expectRefused(comptime asks: Asks, corners: []const u32, want: zmeshopt.Error) !void {
    var room: Room = .{};
    const r = &room;
    const v = &r.vertices;
    const n = v.len;
    const streams: []const zmeshopt.Stream = &.{.of(P, v)};
    const tests = struct {
        want: zmeshopt.Error,
        failure: zmeshopt.Failure = .{},
        calls: usize = 0,

        fn refused(t: *@This(), result: anytype) !void {
            try std.testing.expectError(t.want, result);
            try std.testing.expectEqual(@as(usize, 1), t.failure.frames().len);
            t.failure = .{};
            t.calls += 1;
        }
    };
    var t: tests = .{ .want = want };
    const f = &t.failure;
    const own = r.indices[0..corners.len];
    @memcpy(own, corners);

    if (asks == .triangles) {
        try t.refused(zmeshopt.buildMeshletsBound(corners.len, 3, 1, f));
        try t.refused(zmeshopt.encodeIndexBufferBound(corners.len, n, f));
        try t.refused(zmeshopt.encodeIndexBuffer(&r.bytes, corners, f));
        try t.refused(zmeshopt.decodeIndexBuffer(u32, r.words[0..corners.len], .init(&r.bytes), f));
        try t.refused(zmeshopt.extractMeshletIndices(&r.words, &r.bytes, corners, f));
        try t.refused(zmeshopt.stripifyBound(corners.len, f));
    } else {
        try t.refused(zmeshopt.analyzeVertexFetch(P, corners, n, f));
        try t.refused(zmeshopt.optimizeVertexFetch(P, r.corners[0..n], own, v, f));
        try t.refused(zmeshopt.optimizeVertexFetchRemap(r.words[0..n], corners, f));
        try t.refused(zmeshopt.generateVertexRemap(P, r.words[0..n], corners, v, f));
        try t.refused(zmeshopt.generateVertexRemapMulti(r.words[0..n], corners, streams, f));
        try t.refused(zmeshopt.generateVertexRemapCustom(P, r.words[0..n], corners, v, null, null, f));
    }
    try t.refused(zmeshopt.buildMeshlets(P, &r.meshlets, &r.words, &r.bytes, corners, v, 3, 1, 0, f));
    try t.refused(zmeshopt.buildMeshletsScan(&r.meshlets, &r.words, &r.bytes, corners, n, 3, 1, f));
    try t.refused(zmeshopt.buildMeshletsFlex(P, &r.meshlets, &r.words, &r.bytes, corners, v, 3, 1, 1, 0, 0, f));
    try t.refused(zmeshopt.buildMeshletsSpatial(P, &r.meshlets, &r.words, &r.bytes, corners, v, 3, 1, 1, 0, f));
    try t.refused(zmeshopt.computeClusterBounds(P, corners, v, f));
    try t.refused(zmeshopt.analyzeVertexCache(corners, n, 16, 0, 0, f));
    try t.refused(zmeshopt.analyzeOverdraw(P, corners, v, f));
    try t.refused(zmeshopt.analyzeCoverage(P, corners, v, f));
    try t.refused(zmeshopt.optimizeVertexCache(&r.words, corners, n, f));
    try t.refused(zmeshopt.optimizeVertexCacheStrip(&r.words, corners, n, f));
    try t.refused(zmeshopt.optimizeVertexCacheFifo(&r.words, corners, n, 16, f));
    try t.refused(zmeshopt.optimizeOverdraw(P, &r.words, corners, v, 1, f));
    try t.refused(zmeshopt.filterIndexBuffer(P, &r.words, corners, v, 12, f));
    try t.refused(zmeshopt.filterIndexBufferMulti(&r.words, corners, n, streams, f));
    try t.refused(zmeshopt.generateShadowIndexBuffer(P, &r.words, corners, v, 12, f));
    try t.refused(zmeshopt.generateShadowIndexBufferMulti(&r.words, corners, n, streams, f));
    try t.refused(zmeshopt.generateAdjacencyIndexBuffer(P, &r.words, corners, v, f));
    try t.refused(zmeshopt.generateTessellationIndexBuffer(P, &r.words, corners, v, f));
    try t.refused(zmeshopt.generateProvokingIndexBuffer(&r.words, &r.more, corners, n, f));
    try t.refused(zmeshopt.opacityMapMeasure(Uv, &r.bytes, &r.words, &r.ints, corners, &r.uvs, 4, 4, 1, 0, f));
    try t.refused(zmeshopt.simplify(P, &r.words, corners, v, 0, 0, .{}, f));
    try t.refused(zmeshopt.simplifyWithAttributes(P, &r.words, corners, v, null, null, 0, 0, .{}, f));
    try t.refused(zmeshopt.simplifyWithUpdate(P, own, v, null, null, 0, 0, .{}, f));
    try t.refused(zmeshopt.simplifySloppy(P, &r.words, corners, v, null, 0, 0, f));
    try t.refused(zmeshopt.simplifyPrune(P, &r.words, corners, v, 0, f));
    try t.refused(zmeshopt.spatialSortTriangles(P, &r.words, corners, v, f));
    try t.refused(zmeshopt.stripify(&r.words, corners, n, 0, f));
    try t.refused(zmeshopt.generateTangents(P, P, Uv, &r.tangents, corners, v, v, &r.uvs, .{}, f));
    try t.refused(zmeshopt.generateNormals(P, &r.corners, corners, v, .{ .crease_angle = 1 }, f));
    try t.refused(zmeshopt.remeshBound(P, corners, v, .literal(4), .{}, f));
    try t.refused(zmeshopt.remesh(P, &r.triangles, corners, v, .literal(4), .{}, f));
    try std.testing.expect(t.calls > 35);
}

test "an index count that is not whole triangles is refused by every call upstream asserts it in" {
    try expectRefused(.triangles, &.{ 0, 1, 2, 0 }, error.NotTriangles);
}

test "an index past the vertices is refused by every call upstream asserts it in" {
    try expectRefused(.indices, &.{ 0, 1, 2, 2, 1, 3 }, error.OutOfRange);
}

/// Makes every call that computes with positions on two triangles over `v`,
/// and expects `error.OutOfRange` of each, its frame giving `reason` and `at`,
/// or no refusal where `reason` is null.
fn expectPlaced(v: *[3]P, reason: ?@FieldType(zmeshopt.Frame, "reason"), at: u64) !void {
    var room: Room = .{};
    const r = &room;
    const corners: []const u32 = &.{ 0, 1, 2, 2, 1, 0 };
    r.indices[0..6].* = .{ 0, 1, 2, 2, 1, 0 };
    const Tests = struct {
        want: ?@FieldType(zmeshopt.Frame, "reason"),
        at: u64,
        failure: zmeshopt.Failure = .{},
        calls: usize = 0,

        fn ends(t: *@This(), result: anytype) !void {
            t.calls += 1;
            if (t.want == null) {
                _ = try result;
                return std.testing.expectEqual(@as(usize, 0), t.failure.frames().len);
            }
            try std.testing.expectError(error.OutOfRange, result);
            try std.testing.expectEqual(@as(usize, 1), t.failure.frames().len);
            try std.testing.expectEqual(t.want.?, t.failure.frames()[0].reason);
            try std.testing.expectEqual(t.at, t.failure.frames()[0].at);
            t.failure = .{};
        }

        /// `ends` for a call that divides by no extent of the vertices, which
        /// answers however near they are to each other.
        fn endsAnySize(t: *@This(), result: anytype) !void {
            if (t.want != .out_of_range) return t.ends(result);
            t.calls += 1;
            _ = try result;
            try std.testing.expectEqual(@as(usize, 0), t.failure.frames().len);
        }
    };
    var t: Tests = .{ .want = reason, .at = at };
    const f = &t.failure;
    try t.ends(zmeshopt.analyzeOverdraw(P, corners, v, f));
    try t.ends(zmeshopt.analyzeCoverage(P, corners, v, f));
    try t.endsAnySize(zmeshopt.optimizeOverdraw(P, &r.words, corners, v, 1, f));
    try t.endsAnySize(zmeshopt.buildMeshlets(P, &r.meshlets, &r.words, &r.bytes, corners, v, 3, 1, 0, f));
    try t.endsAnySize(zmeshopt.buildMeshletsFlex(P, &r.meshlets, &r.words, &r.bytes, corners, v, 3, 1, 1, 0, 0, f));
    try t.endsAnySize(zmeshopt.buildMeshletsSpatial(P, &r.meshlets, &r.words, &r.bytes, corners, v, 3, 1, 1, 0, f));
    try t.endsAnySize(zmeshopt.computeSphereBounds(P, v, null, f));
    try t.endsAnySize(zmeshopt.partitionClusters(P, &r.words, corners, &.{ 3, 3 }, v, 1, f));
    try t.ends(zmeshopt.simplify(P, &r.words, corners, v, 0, 0, .{}, f));
    try t.ends(zmeshopt.simplifyWithAttributes(P, &r.words, corners, v, null, null, 0, 0, .{}, f));
    var moved = v.*;
    try t.ends(zmeshopt.simplifyWithUpdate(P, r.indices[0..6], &moved, null, null, 0, 0, .{}, f));
    try t.ends(zmeshopt.simplifySloppy(P, &r.words, corners, v, null, 0, 0, f));
    try t.ends(zmeshopt.simplifyPrune(P, &r.words, corners, v, 0, f));
    try t.ends(zmeshopt.simplifyPoints(P, r.words[0..2], v, null, 0, f));
    try t.ends(zmeshopt.spatialSortRemap(P, r.words[0..3], v, f));
    try t.endsAnySize(zmeshopt.spatialSortTriangles(P, &r.words, corners, v, f));
    try t.ends(zmeshopt.spatialClusterPoints(P, r.words[0..3], v, 1, f));
    try t.endsAnySize(zmeshopt.generateTangents(P, P, Uv, &r.tangents, corners, v, v, &r.uvs, .{}, f));
    try t.endsAnySize(zmeshopt.generateNormals(P, &r.corners, corners, v, .{ .crease_angle = 1 }, f));
    try t.ends(zmeshopt.remeshBound(P, corners, v, .literal(4), .{}, f));
    try t.ends(zmeshopt.remesh(P, &r.triangles, corners, v, .literal(4), .{}, f));
    try std.testing.expect(t.calls > 20);
    if (reason == .out_of_range) return;
    // The two that take one cluster of a mesh read its vertices alone, and
    // divide by no extent.
    try t.ends(zmeshopt.computeClusterBounds(P, corners, v, f));
    try t.ends(zmeshopt.computeMeshletBounds(P, &.{ 0, 1, 2 }, &.{ 0, 1, 2 }, v, f));
    _ = try zmeshopt.computeClusterBounds(P, &.{ 0, 1, 1 }, v, f);
    _ = try zmeshopt.computeMeshletBounds(P, &.{ 0, 1 }, &.{ 0, 1, 1 }, v, f);
}

test "a position upstream cannot compute with is refused by every call that would, naming the vertex" {
    for ([_]f32{ std.math.nan(f32), std.math.inf(f32), -1.1e18 }) |far| {
        var v: [3]P = .{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, far } };
        try expectPlaced(&v, .value_out_of_range, 2);
    }
}

test "a position at the limit is taken by every call, and the next float past it by none" {
    const limit: f32 = 1e18;
    var v: [3]P = .{ .{ -limit, -limit, -limit }, .{ limit, -limit, limit }, .{ limit, limit, limit } };
    try expectPlaced(&v, null, 0);
    v[2][0] = std.math.nextAfter(f32, limit, std.math.inf(f32));
    try expectPlaced(&v, .value_out_of_range, 2);
}

test "a mesh too small to divide by is refused by every call that would" {
    var v: [3]P = .{ .{ 0, 0, 0 }, .{ 1e-37, 0, 0 }, .{ 0, 1e-37, 0 } };
    try expectPlaced(&v, .out_of_range, 0);
}

/// Makes every call where upstream reads only the vertices the indices name,
/// on one triangle of a mesh of 4,096 where every other vertex is `rest`, and
/// expects `reason` and `at`, or no refusal where `reason` is null. A part too
/// small to divide by, `.out_of_range`, is refused by those alone that do.
fn expectNamed(rest: P, named: [3]P, reason: ?@FieldType(zmeshopt.Frame, "reason"), at: u64) !void {
    var v: [4096]P = @splat(rest);
    const corners: []const u32 = &.{ 9, 2048, 4000, 4000, 2048, 9 };
    v[9], v[2048], v[4000] = named;
    var room: Room = .{};
    const r = &room;
    r.indices[0..6].* = corners[0..6].*;
    var failure: zmeshopt.Failure = .{};
    const f = &failure;
    const sparse: zmeshopt.SimplifyOptions = .{ .sparse = true };
    inline for (0..8) |which| {
        failure = .{};
        errdefer std.log.err("call {d}", .{which});
        const before = check.positions_read;
        const result = switch (which) {
            0 => zmeshopt.buildMeshlets(P, &r.meshlets, &r.words, &r.bytes, corners, &v, 3, 1, 0, f),
            1 => zmeshopt.buildMeshletsFlex(P, &r.meshlets, &r.words, &r.bytes, corners, &v, 3, 1, 1, 0, 0, f),
            2 => zmeshopt.buildMeshletsSpatial(P, &r.meshlets, &r.words, &r.bytes, corners, &v, 3, 1, 1, 0, f),
            3 => zmeshopt.partitionClusters(P, &r.words, corners, &.{ 3, 3 }, &v, 1, f),
            4 => zmeshopt.spatialSortTriangles(P, &r.words, corners, &v, f),
            5 => zmeshopt.simplify(P, &r.words, corners, &v, 0, 0, sparse, f),
            6 => zmeshopt.simplifyWithAttributes(P, &r.words, corners, &v, null, null, 0, 0, sparse, f),
            7 => zmeshopt.simplifyWithUpdate(P, r.indices[0..6], &v, null, null, 0, 0, sparse, f),
            else => comptime unreachable,
        };
        try std.testing.expect(check.positions_read - before <= corners.len);
        const any_size = reason == .out_of_range and which <= 4;
        if (if (any_size) null else reason) |want| {
            try std.testing.expectError(error.OutOfRange, result);
            try std.testing.expectEqual(want, failure.frames()[0].reason);
            try std.testing.expectEqual(at, failure.frames()[0].at);
        } else {
            _ = try result;
            try std.testing.expectEqual(@as(usize, 0), failure.frames().len);
        }
    }
}

test "a call on a part of a mesh reads the positions of that part alone, one for each index" {
    const nan: P = @splat(std.math.nan(f32));
    const triangle = [3]P{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } };
    const small = [3]P{ .{ 0, 0, 0 }, .{ 1e-37, 0, 0 }, .{ 0, 1e-37, 0 } };
    try expectNamed(.{ 5, 5, 5 }, triangle, null, 0);
    // A vertex no index names refuses nothing.
    try expectNamed(nan, triangle, null, 0);
    try expectNamed(.{ 5, 5, 5 }, .{ triangle[0], nan, triangle[2] }, .value_out_of_range, 2048);
    // The extent is the part's, and not the mesh's.
    try expectNamed(.{ 5, 5, 5 }, small, .out_of_range, 0);
}

test "a bound past what a usize holds is refused, and no bound is below a smaller count's" {
    var failure: zmeshopt.Failure = .{};
    const V = [64]u32;
    var last: [6]usize = @splat(0);
    var refused: [6]bool = @splat(false);
    // Every power of two, as a whole number of triangles.
    for (0..@bitSizeOf(usize)) |bit| {
        const count = (@as(usize, 1) << @intCast(bit)) / 3 * 3; // safe: below the bits of a usize
        const bounds = [6]zmeshopt.Error!usize{
            zmeshopt.encodeIndexBufferBound(count, std.math.maxInt(u32), &failure),
            zmeshopt.encodeIndexSequenceBound(count, std.math.maxInt(u32), &failure),
            zmeshopt.encodeVertexBufferBound(V, count, &failure),
            zmeshopt.stripifyBound(count, &failure),
            zmeshopt.unstripifyBound(count, &failure),
            zmeshopt.buildMeshletsBound(count, 3, 1, &failure),
        };
        for (bounds, &last, &refused, 0..) |bound, *before, *was, i| {
            errdefer std.log.err("bound {d} of {d}", .{ i, count });
            if (bound) |size| {
                try std.testing.expect(!was.* and size >= before.* and size >= count / 3);
                before.* = size;
            } else |err| {
                try std.testing.expectEqual(error.OutOfRange, err);
                was.* = true;
            }
        }
    }
    try std.testing.expectError(error.OutOfRange, zmeshopt.encodeMeshletBound(257, 1, &failure));
    try std.testing.expectError(error.OutOfRange, zmeshopt.encodeMeshletBound(1, 257, &failure));
}
