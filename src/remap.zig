//! Idiomatic layer: indexing and remapping.
//!
//! Slice-based wrappers over `src/c/remap.zig`. Counts come from slice
//! lengths wherever the C contract lets them (`destination.len` is the vertex
//! count for the remap generators, because that is exactly what the C API
//! requires it to hold), and the documented sizing rules are checked in every
//! build (`src/check.zig`).

const std = @import("std");
const check = @import("check.zig");
const failure_ = @import("failure.zig");
const c = @import("c.zig").remap;
const contract = @import("contract.zig");

/// One of a mesh's vertex streams: each vertex's key is `size` bytes, 1 to
/// 256, found every `stride` bytes of `bytes`.
pub const Stream = struct {
    bytes: []const u8,
    size: usize,
    stride: usize,

    /// The whole of every element of `items`.
    pub fn of(comptime T: type, items: []const T) Stream {
        return .{ .bytes = std.mem.sliceAsBytes(items), .size = @sizeOf(T), .stride = @sizeOf(T) };
    }
};

/// The most streams upstream takes at once.
const max_streams = 16;
pub const RemapCallback = c.RemapCallback;

/// Generates a remap table (old vertex -> new vertex, no gaps) from binary
/// vertex equality; returns the unique vertex count. `destination.len` is the
/// vertex count; pass `indices == null` for unindexed input.
pub fn generateVertexRemap(comptime V: type, destination: []u32, indices: ?[]const u32, vertices: []const V, failure: *failure_.Failure) failure_.Error!usize {
    contract.checkVertexSize(V);
    try failure_.apart(failure, .generate_vertex_remap, .{destination}, .{ indices, vertices });
    try failure_.held(failure, .generate_vertex_remap, check.same(destination.len, vertices.len));
    if (indices) |ix| try failure_.bounded(failure, .generate_vertex_remap, ix, vertices.len);
    const index_count = if (indices) |ix| ix.len else vertices.len;
    return c.meshopt_generateVertexRemap(destination.ptr, if (indices) |ix| ix.ptr else null, index_count, vertices.ptr, vertices.len, @sizeOf(V));
}

/// `streams` as upstream takes them, once each is one it can hash
/// (indexgenerator.cpp) and holds `vertex_count` vertices.
fn checkStreams(storage: *[max_streams]c.Stream, streams: []const Stream, vertex_count: usize) check.Error![]const c.Stream {
    try check.range(streams.len >= 1 and streams.len <= max_streams);
    for (streams, storage[0..streams.len]) |stream, *raw| {
        try check.range(stream.size >= 1 and stream.size <= 256 and stream.size <= stream.stride);
        try check.runs(stream.bytes.len, vertex_count, stream.stride, stream.size);
        raw.* = .{ .data = stream.bytes.ptr, .size = stream.size, .stride = stream.stride };
    }
    return storage[0..streams.len];
}

/// `generateVertexRemap` over multiple vertex streams (1 to 16).
/// `destination.len` is the vertex count, which every stream holds.
pub fn generateVertexRemapMulti(destination: []u32, indices: ?[]const u32, streams: []const Stream, failure: *failure_.Failure) failure_.Error!usize {
    try failure_.apart(failure, .generate_vertex_remap_multi, .{destination}, .{ indices, streams });
    var storage: [max_streams]c.Stream = undefined;
    const raw = try failure_.held(failure, .generate_vertex_remap_multi, checkStreams(&storage, streams, destination.len));
    if (indices) |ix| try failure_.bounded(failure, .generate_vertex_remap_multi, ix, destination.len);
    const index_count = if (indices) |ix| ix.len else destination.len;
    return c.meshopt_generateVertexRemapMulti(destination.ptr, if (indices) |ix| ix.ptr else null, index_count, destination.len, raw.ptr, raw.len);
}

/// `generateVertexRemap` with position equality plus an optional user
/// equality callback. `V`'s first 12 bytes are the position float3.
pub fn generateVertexRemapCustom(comptime V: type, destination: []u32, indices: ?[]const u32, vertices: []const V, callback: ?RemapCallback, context: ?*anyopaque, failure: *failure_.Failure) failure_.Error!usize {
    contract.checkVertex(V, 3);
    try failure_.apart(failure, .generate_vertex_remap_custom, .{destination}, .{ indices, vertices });
    try failure_.held(failure, .generate_vertex_remap_custom, check.same(destination.len, vertices.len));
    if (indices) |ix| try failure_.bounded(failure, .generate_vertex_remap_custom, ix, vertices.len);
    const index_count = if (indices) |ix| ix.len else vertices.len;
    return c.meshopt_generateVertexRemapCustom(destination.ptr, if (indices) |ix| ix.ptr else null, index_count, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V), callback, context);
}

/// Applies a remap table to a vertex buffer; `destination.len` must be the
/// unique vertex count the generating call returned. An entry past either
/// buffer is refused.
pub fn remapVertexBuffer(comptime V: type, destination: []V, vertices: []const V, remap: []const u32, failure: *failure_.Failure) failure_.Error!void {
    contract.checkVertexSize(V);
    try failure_.apart(failure, .remap_vertex_buffer, .{destination}, .{ vertices, remap });
    try failure_.held(failure, .remap_vertex_buffer, check.same(remap.len, vertices.len));
    try failure_.boundedRemap(failure, .remap_vertex_buffer, remap, @min(destination.len, vertices.len));
    c.meshopt_remapVertexBuffer(destination.ptr, vertices.ptr, vertices.len, @sizeOf(V), remap.ptr);
}

/// Applies a remap table to an index buffer; `indices == null` remaps the
/// identity sequence (unindexed input). `destination.len` is the index count.
/// An index whose vertex the table leaves out (`~0`) is refused.
pub fn remapIndexBuffer(destination: []u32, indices: ?[]const u32, remap: []const u32, failure: *failure_.Failure) failure_.Error!void {
    try failure_.apart(failure, .remap_index_buffer, .{destination}, .{ indices, remap });
    if (indices) |ix| try failure_.held(failure, .remap_index_buffer, check.same(ix.len, destination.len));
    if (indices) |ix| try failure_.bounded(failure, .remap_index_buffer, ix, remap.len) else try failure_.held(failure, .remap_index_buffer, check.room(remap.len, destination.len));
    for (0..destination.len) |at| {
        if (remap[if (indices) |ix| ix[at] else at] == std.math.maxInt(u32)) return failure_.refuseAt(failure, .remap_index_buffer, at);
    }
    c.meshopt_remapIndexBuffer(destination.ptr, if (indices) |ix| ix.ptr else null, destination.len, remap.ptr);
}

/// Filters out degenerate and duplicate triangles
/// (opposite windings preserved); returns the remaining index count. The
/// first `key_bytes` of each vertex are the equality key.
pub fn filterIndexBuffer(comptime V: type, destination: []u32, indices: []const u32, vertices: []const V, key_bytes: usize, failure: *failure_.Failure) failure_.Error!usize {
    try failure_.apart(failure, .filter_index_buffer, .{destination}, .{ indices, vertices });
    try failure_.held(failure, .filter_index_buffer, check.triangles(indices.len));
    try failure_.held(failure, .filter_index_buffer, check.room(destination.len, indices.len));
    try failure_.held(failure, .filter_index_buffer, check.range(key_bytes >= 1));
    try failure_.held(failure, .filter_index_buffer, check.range(key_bytes <= 256));
    try failure_.held(failure, .filter_index_buffer, check.range(key_bytes <= @sizeOf(V)));
    try failure_.bounded(failure, .filter_index_buffer, indices, vertices.len);
    return c.meshopt_filterIndexBuffer(destination.ptr, indices.ptr, indices.len, vertices.ptr, vertices.len, key_bytes, @sizeOf(V));
}

/// `filterIndexBuffer` over multiple streams (1 to 16), each of
/// `vertex_count` vertices.
pub fn filterIndexBufferMulti(destination: []u32, indices: []const u32, vertex_count: usize, streams: []const Stream, failure: *failure_.Failure) failure_.Error!usize {
    try failure_.apart(failure, .filter_index_buffer_multi, .{destination}, .{ indices, streams });
    try failure_.held(failure, .filter_index_buffer_multi, check.triangles(indices.len));
    try failure_.held(failure, .filter_index_buffer_multi, check.room(destination.len, indices.len));
    var storage: [max_streams]c.Stream = undefined;
    const raw = try failure_.held(failure, .filter_index_buffer_multi, checkStreams(&storage, streams, vertex_count));
    try failure_.bounded(failure, .filter_index_buffer_multi, indices, vertex_count);
    return c.meshopt_filterIndexBufferMulti(destination.ptr, indices.ptr, indices.len, vertex_count, raw.ptr, raw.len);
}

/// Generates an index buffer that maps binary-equivalent vertices (wrt the
/// first `key_bytes` of each) to one representative, for Z pre-pass or
/// shadowmap draws with the original vertex buffer.
pub fn generateShadowIndexBuffer(comptime V: type, destination: []u32, indices: []const u32, vertices: []const V, key_bytes: usize, failure: *failure_.Failure) failure_.Error!void {
    try failure_.apart(failure, .generate_shadow_index_buffer, .{destination}, .{ indices, vertices });
    try failure_.held(failure, .generate_shadow_index_buffer, check.triangles(indices.len));
    try failure_.held(failure, .generate_shadow_index_buffer, check.room(destination.len, indices.len));
    try failure_.held(failure, .generate_shadow_index_buffer, check.range(key_bytes >= 1));
    try failure_.held(failure, .generate_shadow_index_buffer, check.range(key_bytes <= 256));
    try failure_.held(failure, .generate_shadow_index_buffer, check.range(key_bytes <= @sizeOf(V)));
    try failure_.bounded(failure, .generate_shadow_index_buffer, indices, vertices.len);
    c.meshopt_generateShadowIndexBuffer(destination.ptr, indices.ptr, indices.len, vertices.ptr, vertices.len, key_bytes, @sizeOf(V));
}

/// `generateShadowIndexBuffer` over multiple streams (1 to 16), each of
/// `vertex_count` vertices.
pub fn generateShadowIndexBufferMulti(destination: []u32, indices: []const u32, vertex_count: usize, streams: []const Stream, failure: *failure_.Failure) failure_.Error!void {
    try failure_.apart(failure, .generate_shadow_index_buffer_multi, .{destination}, .{ indices, streams });
    try failure_.held(failure, .generate_shadow_index_buffer_multi, check.triangles(indices.len));
    try failure_.held(failure, .generate_shadow_index_buffer_multi, check.room(destination.len, indices.len));
    var storage: [max_streams]c.Stream = undefined;
    const raw = try failure_.held(failure, .generate_shadow_index_buffer_multi, checkStreams(&storage, streams, vertex_count));
    try failure_.bounded(failure, .generate_shadow_index_buffer_multi, indices, vertex_count);
    c.meshopt_generateShadowIndexBufferMulti(destination.ptr, indices.ptr, indices.len, vertex_count, raw.ptr, raw.len);
}

/// Generates a remap table mapping all vertices with the same position to the
/// same existing index, for position-only connectivity.
pub fn generatePositionRemap(comptime V: type, destination: []u32, vertices: []const V, failure: *failure_.Failure) failure_.Error!void {
    contract.checkVertex(V, 3);
    try failure_.apart(failure, .generate_position_remap, .{destination}, .{vertices});
    try failure_.held(failure, .generate_position_remap, check.same(destination.len, vertices.len));
    c.meshopt_generatePositionRemap(destination.ptr, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V));
}

/// Converts each triangle to a 6-vertex patch with adjacency information for
/// geometry shaders; `destination.len` must be at least `indices.len * 2`.
pub fn generateAdjacencyIndexBuffer(comptime V: type, destination: []u32, indices: []const u32, vertices: []const V, failure: *failure_.Failure) failure_.Error!void {
    contract.checkVertex(V, 3);
    try failure_.apart(failure, .generate_adjacency_index_buffer, .{destination}, .{ indices, vertices });
    try failure_.held(failure, .generate_adjacency_index_buffer, check.triangles(indices.len));
    try failure_.held(failure, .generate_adjacency_index_buffer, check.room(destination.len, indices.len * 2));
    try failure_.bounded(failure, .generate_adjacency_index_buffer, indices, vertices.len);
    c.meshopt_generateAdjacencyIndexBuffer(destination.ptr, indices.ptr, indices.len, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V));
}

/// Converts each triangle to a 12-vertex PN-AEN tessellation patch;
/// `destination.len` must be at least `indices.len * 4`.
pub fn generateTessellationIndexBuffer(comptime V: type, destination: []u32, indices: []const u32, vertices: []const V, failure: *failure_.Failure) failure_.Error!void {
    contract.checkVertex(V, 3);
    try failure_.apart(failure, .generate_tessellation_index_buffer, .{destination}, .{ indices, vertices });
    try failure_.held(failure, .generate_tessellation_index_buffer, check.triangles(indices.len));
    try failure_.held(failure, .generate_tessellation_index_buffer, check.room(destination.len, indices.len * 4));
    try failure_.bounded(failure, .generate_tessellation_index_buffer, indices, vertices.len);
    c.meshopt_generateTessellationIndexBuffer(destination.ptr, indices.ptr, indices.len, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V));
}

/// Reorders indices so each triangle's provoking vertex index equals its
/// primitive id; returns the used prefix of `reorder`, which must hold
/// `vertex_count + indices.len / 3` elements worst case.
pub fn generateProvokingIndexBuffer(destination: []u32, reorder: []u32, indices: []const u32, vertex_count: usize, failure: *failure_.Failure) failure_.Error![]u32 {
    try failure_.apart(failure, .generate_provoking_index_buffer, .{ destination, reorder }, .{indices});
    try failure_.held(failure, .generate_provoking_index_buffer, check.triangles(indices.len));
    try failure_.held(failure, .generate_provoking_index_buffer, check.room(destination.len, indices.len));
    try failure_.held(failure, .generate_provoking_index_buffer, check.runs(reorder.len, 2, vertex_count, indices.len / 3));
    try failure_.bounded(failure, .generate_provoking_index_buffer, indices, vertex_count);
    const n = c.meshopt_generateProvokingIndexBuffer(destination.ptr, reorder.ptr, indices.ptr, indices.len, vertex_count);
    return reorder[0..n];
}

test generateVertexRemap {
    var failure: failure_.Failure = .{};
    // Vertex 3 duplicates vertex 1, so 5 vertices remap to 4 unique.
    const vertices = [_][3]f32{
        .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 0, 0 }, .{ 1, 1, 0 },
    };
    const indices = [_]u32{ 0, 1, 2, 3, 4, 2 };
    var remap: [5]u32 = undefined;
    const unique = try generateVertexRemap([3]f32, &remap, &indices, &vertices, &failure);
    try std.testing.expectEqual(@as(usize, 4), unique);
    try std.testing.expectEqual(remap[1], remap[3]);

    var new_vertices: [4][3]f32 = undefined;
    try remapVertexBuffer([3]f32, new_vertices[0..unique], &vertices, &remap, &failure);
    var new_indices: [6]u32 = undefined;
    try remapIndexBuffer(&new_indices, &indices, &remap, &failure);
    try std.testing.expectEqual(new_indices[1], new_indices[3]);
    for (new_indices) |i| try std.testing.expect(i < unique);
}

test generateVertexRemapMulti {
    var failure: failure_.Failure = .{};
    const positions = [_][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 1, 0, 0 } };
    const uvs = [_][2]f32{ .{ 0, 0 }, .{ 1, 1 }, .{ 1, 1 } };
    const streams = [_]Stream{
        .of([3]f32, &positions),
        .of([2]f32, &uvs),
    };
    var remap: [3]u32 = undefined;
    const indices = [_]u32{ 0, 1, 2 };
    const unique = try generateVertexRemapMulti(&remap, &indices, &streams, &failure);
    try std.testing.expectEqual(@as(usize, 2), unique);
}

test checkStreams {
    const data: [4]f32 = @splat(0);
    const bytes = std.mem.sliceAsBytes(&data);
    var storage: [max_streams]c.Stream = undefined;
    const one: Stream = .{ .bytes = bytes, .size = 4, .stride = 12 };
    try std.testing.expectEqual(@as(usize, 1), (try checkStreams(&storage, &.{one}, 2)).len);
    // Both ends of every rule upstream states on a stream: no streams at
    // all, a key of 0 bytes, a key over the ceiling, a key wider than the
    // stride it is read at. Then one that holds a vertex fewer.
    for ([_][]const Stream{
        &.{},
        &@as([17]Stream, @splat(one)),
        &.{.{ .bytes = bytes, .size = 0, .stride = 16 }},
        &.{.{ .bytes = bytes, .size = 257, .stride = 512 }},
        &.{.{ .bytes = bytes, .size = 16, .stride = 12 }},
    }) |bad| try std.testing.expectError(error.OutOfRange, checkStreams(&storage, bad, 1));
    try std.testing.expectError(error.BufferTooSmall, checkStreams(&storage, &.{ one, one }, 3));
}

test "a stream that holds fewer vertices than the mesh is refused" {
    var failure: failure_.Failure = .{};
    const positions = [_][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } };
    const short: []const Stream = &.{.of([3]f32, positions[0..2])};
    var destination: [3]u32 = undefined;
    try std.testing.expectError(error.BufferTooSmall, generateVertexRemapMulti(&destination, null, short, &failure));
    try std.testing.expectError(error.BufferTooSmall, filterIndexBufferMulti(&destination, &.{ 0, 1, 2 }, 3, short, &failure));
    try std.testing.expectError(error.BufferTooSmall, generateShadowIndexBufferMulti(&destination, &.{ 0, 1, 2 }, 3, short, &failure));
}

test generateShadowIndexBuffer {
    var failure: failure_.Failure = .{};
    // Positions equal, other attribute differs: the shadow buffer folds them.
    const Vertex = extern struct { position: [3]f32, uv: [2]f32 };
    const vertices = [_]Vertex{
        .{ .position = .{ 0, 0, 0 }, .uv = .{ 0, 0 } },
        .{ .position = .{ 0, 0, 0 }, .uv = .{ 1, 1 } },
        .{ .position = .{ 1, 0, 0 }, .uv = .{ 0, 0 } },
    };
    const indices = [_]u32{ 0, 1, 2 };
    var shadow: [3]u32 = undefined;
    try generateShadowIndexBuffer(Vertex, &shadow, &indices, &vertices, @sizeOf([3]f32), &failure);
    try std.testing.expectEqual(shadow[0], shadow[1]);
}

test generateProvokingIndexBuffer {
    var failure: failure_.Failure = .{};
    const indices = [_]u32{ 0, 1, 2, 2, 1, 3 };
    var destination: [6]u32 = undefined;
    var reorder: [6]u32 = undefined;
    const used = try generateProvokingIndexBuffer(&destination, &reorder, &indices, 4, &failure);
    try std.testing.expect(used.len >= 2);
    // Each triangle's provoking (first) vertex index equals its primitive id.
    try std.testing.expectEqual(@as(u32, 0), destination[0]);
    try std.testing.expectEqual(@as(u32, 1), destination[3]);
}

test "a remap table of the wrong length is refused" {
    var failure: failure_.Failure = .{};
    const vertices = [_][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 } };
    var remap: [2]u32 = undefined;
    try std.testing.expectError(error.LengthMismatch, generateVertexRemap([3]f32, &remap, null, &vertices, &failure));
}

test "an index past the vertices of an optional index buffer is refused, naming its position" {
    var failure: failure_.Failure = .{};
    const storage = [_][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 1, 0 } };
    var destination: [3]u32 = undefined;
    try std.testing.expectError(error.OutOfRange, generateVertexRemap([3]f32, &destination, &.{ 0, 1, 3 }, storage[0..3], &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .generate_vertex_remap, .reason = .index_out_of_range, .at = 2 }}, failure.frames());
}

test "a remap entry past the destination is refused, naming its position, and an unused one is not" {
    var failure: failure_.Failure = .{};
    const vertices = [_]u32{ 7, 8, 9 };
    var storage: [3]u32 = undefined;
    try remapVertexBuffer(u32, storage[0..2], &vertices, &.{ 1, std.math.maxInt(u32), 0 }, &failure);
    try std.testing.expectError(error.OutOfRange, remapVertexBuffer(u32, storage[0..2], &vertices, &.{ 1, std.math.maxInt(u32), 2 }, &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .remap_vertex_buffer, .reason = .index_out_of_range, .at = 2 }}, failure.frames());
}

test "a reorder table shorter than the worst case is refused, and so is a vertex count no table holds" {
    var failure: failure_.Failure = .{};
    var destination: [6]u32 = undefined;
    var reorder: [6]u32 = undefined;
    const indices = [_]u32{ 0, 1, 2, 2, 1, 3 };
    _ = try generateProvokingIndexBuffer(&destination, &reorder, &indices, 4, &failure);
    try std.testing.expectError(error.BufferTooSmall, generateProvokingIndexBuffer(&destination, reorder[0..5], &indices, 4, &failure));
    // The count and the two triangles wrap to 1.
    try std.testing.expectError(error.BufferTooSmall, generateProvokingIndexBuffer(&destination, &reorder, &indices, std.math.maxInt(usize), &failure));
}

test "the vertices of a mesh with no indices are remapped to none" {
    var failure: failure_.Failure = .{};
    const vertices: [3][2]f32 = @splat(.{ 1, 2 });
    var remap: [vertices.len]u32 = undefined;
    const unique = try generateVertexRemap([2]f32, &remap, @as([]const u32, &.{}), &vertices, &failure);
    try std.testing.expectEqual(@as(usize, 0), unique);
    try std.testing.expectEqualSlices(u32, &@as([vertices.len]u32, @splat(std.math.maxInt(u32))), &remap);
    var destination: [1][2]f32 = .{.{ 7, 7 }};
    try remapVertexBuffer([2]f32, destination[0..unique], &vertices, &remap, &failure);
    try std.testing.expectEqual([2]f32{ 7, 7 }, destination[0]);
    try std.testing.expectEqual(@as(usize, 0), failure.frames().len);
}

test "a remap entry past the vertices is refused, whatever the destination holds" {
    var failure: failure_.Failure = .{};
    var destination: [4]u32 = undefined;
    try std.testing.expectError(error.OutOfRange, remapVertexBuffer(u32, &destination, &.{ 7, 8 }, &.{ 0, 2 }, &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .remap_vertex_buffer, .reason = .index_out_of_range, .at = 1 }}, failure.frames());
}

test "an index past the remap table is refused, naming its position" {
    var failure: failure_.Failure = .{};
    const storage = [_]u32{ 0, 1, 2, 3 };
    var destination: [3]u32 = undefined;
    try std.testing.expectError(error.OutOfRange, remapIndexBuffer(&destination, &.{ 0, 1, 3 }, storage[0..3], &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .remap_index_buffer, .reason = .index_out_of_range, .at = 2 }}, failure.frames());
}

test "an index whose vertex the remap table leaves out is refused, naming its position" {
    var failure: failure_.Failure = .{};
    const remap = [_]u32{ 0, std.math.maxInt(u32), 1 };
    var destination: [3]u32 = undefined;
    try remapIndexBuffer(&destination, &.{ 0, 2, 0 }, &remap, &failure);
    try std.testing.expectError(error.OutOfRange, remapIndexBuffer(&destination, &.{ 0, 2, 1 }, &remap, &failure));
    try std.testing.expectError(error.OutOfRange, remapIndexBuffer(&destination, null, &remap, &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{
        .{ .call = .remap_index_buffer, .reason = .index_out_of_range, .at = 2 },
        .{ .call = .remap_index_buffer, .reason = .index_out_of_range, .at = 1 },
    }, failure.frames());
}

/// Two triangles over one edge, their corners in five vertices: 3 is 1
/// again with another uv, as a seam has it.
const seam = struct {
    const Vertex = extern struct { position: [3]f32, uv: [2]f32 };
    const vertices = [_]Vertex{
        .{ .position = .{ 0, 0, 0 }, .uv = .{ 0, 0 } },
        .{ .position = .{ 1, 0, 0 }, .uv = .{ 1, 0 } },
        .{ .position = .{ 0, 1, 0 }, .uv = .{ 0, 1 } },
        .{ .position = .{ 1, 0, 0 }, .uv = .{ 0.5, 0 } },
        .{ .position = .{ 1, 1, 0 }, .uv = .{ 1, 1 } },
    };
    /// (0 1 2) and (2 3 4).
    const indices = [_]u32{ 0, 1, 2, 2, 3, 4 };
    const positions: Stream = .{ .bytes = std.mem.sliceAsBytes(&vertices), .size = 12, .stride = @sizeOf(Vertex) };
    const uvs: Stream = .{ .bytes = std.mem.sliceAsBytes(&vertices)[12..], .size = 8, .stride = @sizeOf(Vertex) };
};

test filterIndexBuffer {
    var failure: failure_.Failure = .{};
    // By position: the second is the first turned round, the third has one
    // position twice, the fourth is the first wound the other way.
    const indices = [_]u32{ 0, 1, 2, 3, 2, 0, 1, 3, 4, 2, 1, 0 };
    var destination: [indices.len]u32 = undefined;
    const count = try filterIndexBuffer(seam.Vertex, &destination, &indices, &seam.vertices, 12, &failure);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 2, 1, 0 }, destination[0..count]);
    // By the whole vertex, 1 and 3 are two.
    const whole = try filterIndexBuffer(seam.Vertex, &destination, &indices, &seam.vertices, @sizeOf(seam.Vertex), &failure);
    try std.testing.expectEqualSlices(u32, &indices, destination[0..whole]);
    for ([_]usize{ 0, @sizeOf(seam.Vertex) + 1 }) |bad| try std.testing.expectError(error.OutOfRange, filterIndexBuffer(seam.Vertex, &destination, &indices, &seam.vertices, bad, &failure));
}

test filterIndexBufferMulti {
    var failure: failure_.Failure = .{};
    const indices = [_]u32{ 0, 1, 2, 3, 2, 0, 1, 3, 4 };
    var destination: [indices.len]u32 = undefined;
    const by_position = try filterIndexBufferMulti(&destination, &indices, seam.vertices.len, &.{seam.positions}, &failure);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, destination[0..by_position]);
    const by_both = try filterIndexBufferMulti(&destination, &indices, seam.vertices.len, &.{ seam.positions, seam.uvs }, &failure);
    try std.testing.expectEqualSlices(u32, &indices, destination[0..by_both]);
}

test generateShadowIndexBufferMulti {
    var failure: failure_.Failure = .{};
    var destination: [seam.indices.len]u32 = undefined;
    try generateShadowIndexBufferMulti(&destination, &seam.indices, seam.vertices.len, &.{seam.positions}, &failure);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 2, 1, 4 }, &destination);
    try generateShadowIndexBufferMulti(&destination, &seam.indices, seam.vertices.len, &.{ seam.positions, seam.uvs }, &failure);
    try std.testing.expectEqualSlices(u32, &seam.indices, &destination);
}

test generatePositionRemap {
    var failure: failure_.Failure = .{};
    var remap: [seam.vertices.len]u32 = undefined;
    try generatePositionRemap(seam.Vertex, &remap, &seam.vertices, &failure);
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 1, 4 }, &remap);
}

test generateAdjacencyIndexBuffer {
    var failure: failure_.Failure = .{};
    // Each corner, then the vertex across the edge that starts there, or the
    // edge's own start where there is no neighbour. The seam is closed.
    var patches: [seam.indices.len * 2]u32 = undefined;
    try generateAdjacencyIndexBuffer(seam.Vertex, &patches, &seam.indices, &seam.vertices, &failure);
    try std.testing.expectEqualSlices(u32, &.{ 0, 0, 1, 4, 2, 2, 2, 0, 3, 3, 4, 4 }, &patches);
}

test generateTessellationIndexBuffer {
    var failure: failure_.Failure = .{};
    // A PN-AEN patch: the corners, each edge as the triangle across it has
    // it, and each corner's one vertex for its position.
    var patches: [seam.indices.len * 4]u32 = undefined;
    try generateTessellationIndexBuffer(seam.Vertex, &patches, &seam.indices, &seam.vertices, &failure);
    try std.testing.expectEqualSlices(u32, &.{
        0, 1, 2, 0, 1, 3, 2, 2, 0, 0, 1, 2,
        2, 3, 4, 2, 1, 3, 4, 4, 2, 2, 1, 4,
    }, &patches);
}

fn sameUv(context: ?*anyopaque, a: u32, b: u32) callconv(.c) c_int {
    const vertices: *const [seam.vertices.len]seam.Vertex = @ptrCast(@alignCast(context.?)); // safe: the test passes the seam's vertices
    return @intFromBool(std.meta.eql(vertices[a].uv, vertices[b].uv));
}

test generateVertexRemapCustom {
    var failure: failure_.Failure = .{};
    var remap: [seam.vertices.len]u32 = undefined;
    // By position alone, 3 is 1; the callback then tells them apart.
    try std.testing.expectEqual(@as(usize, 4), try generateVertexRemapCustom(seam.Vertex, &remap, null, &seam.vertices, null, null, &failure));
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 1, 3 }, &remap);
    try std.testing.expectEqual(@as(usize, 5), try generateVertexRemapCustom(seam.Vertex, &remap, &seam.indices, &seam.vertices, sameUv, @constCast(&seam.vertices), &failure));
    try std.testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3, 4 }, &remap);
}

test "a key wider than its vertex is refused" {
    var failure: failure_.Failure = .{};
    const Wide = [300]u8;
    const vertices: [3]Wide = @splat(@splat(0));
    var destination: [3]u32 = undefined;
    for ([_]usize{ 0, 257, 301 }) |bad| {
        failure = .{};
        try std.testing.expectError(error.OutOfRange, filterIndexBuffer(Wide, &destination, &.{ 0, 1, 2 }, &vertices, bad, &failure));
        try std.testing.expectError(error.OutOfRange, generateShadowIndexBuffer(Wide, &destination, &.{ 0, 1, 2 }, &vertices, bad, &failure));
    }
    try std.testing.expectError(error.OutOfRange, filterIndexBuffer([12]u8, &destination, &.{ 0, 1, 2 }, &@as([3][12]u8, @splat(@splat(0))), 13, &failure));
}
