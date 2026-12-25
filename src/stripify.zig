//! Idiomatic layer: triangle strip conversion.
//!
//! Slice-based wrappers over `src/c/stripify.zig`.

const std = @import("std");
const check = @import("check.zig");
const failure_ = @import("failure.zig");
const c = @import("c.zig").stripify;

/// Converts a (vertex-cache-optimized) triangle list to a strip, stitching
/// with `restart_index` (0xffff / 0xffffffff) or, when it is 0, degenerate
/// triangles; returns the written prefix. Size `destination`, which shares
/// no bytes with `indices`, with `stripifyBound`.
/// Upstream allocates by `vertex_count`, and an allocation that fails ends the
/// process: hold a count from a file to the vertices the file has.
pub fn stripify(destination: []u32, indices: []const u32, vertex_count: usize, restart_index: u32, failure: *failure_.Failure) failure_.Error![]u32 {
    try failure_.held(failure, .stripify, check.triangles(indices.len));
    try failure_.held(failure, .stripify, check.apart(destination, indices));
    try failure_.held(failure, .stripify, check.room(destination.len, try stripifyBound(indices.len, failure)));
    try failure_.bounded(failure, .stripify, indices, vertex_count);
    // Two empty slices may point to one place, which upstream asserts against.
    if (indices.len == 0) return destination[0..0];
    const n = c.meshopt_stripify(destination.ptr, indices.ptr, indices.len, vertex_count, restart_index);
    return destination[0..n];
}

/// Worst-case output size for `stripify`.
pub fn stripifyBound(index_count: usize, failure: *failure_.Failure) failure_.Error!usize {
    try failure_.held(failure, .stripify_bound, check.triangles(index_count));
    try failure_.held(failure, .stripify_bound, check.countable(index_count, 2)); // 5 indices a triangle
    return c.meshopt_stripifyBound(index_count);
}

/// Converts a triangle strip back to a triangle list; returns the written
/// prefix. Size `destination`, which shares no bytes with `indices`, with
/// `unstripifyBound`.
pub fn unstripify(destination: []u32, indices: []const u32, restart_index: u32, failure: *failure_.Failure) failure_.Error![]u32 {
    try failure_.held(failure, .unstripify, check.apart(destination, indices));
    const bound = try unstripifyBound(indices.len, failure);
    try failure_.held(failure, .unstripify, check.room(destination.len, bound));
    if (bound == 0) return destination[0..0]; // as in `stripify`
    const n = c.meshopt_unstripify(destination.ptr, indices.ptr, indices.len, restart_index);
    return destination[0..n];
}

/// Worst-case output size for `unstripify`.
pub fn unstripifyBound(index_count: usize, failure: *failure_.Failure) failure_.Error!usize {
    try failure_.held(failure, .unstripify_bound, check.countable(index_count, 3));
    // Fewer than three hold no triangle, where upstream's formula wraps.
    return if (index_count < 3) 0 else c.meshopt_unstripifyBound(index_count);
}

test "a strip of nothing is empty, wherever its slices point" {
    var failure: failure_.Failure = .{};
    var one: [2]u32 = .{ 0, 1 };
    try std.testing.expectEqual(@as(usize, 0), (try stripify(one[0..0], one[0..0], 2, 0, &failure)).len);
    for (0..3) |n| try std.testing.expectEqual(@as(usize, 0), (try unstripify(one[0..0], one[0..n], 0, &failure)).len);
}

test stripify {
    var failure: failure_.Failure = .{};
    const indices = [_]u32{ 0, 1, 2, 2, 1, 3, 2, 3, 4 };
    var strip_buffer: [64]u32 = undefined;
    const strip = try stripify(&strip_buffer, &indices, 5, 0xffffffff, &failure);
    try std.testing.expect(strip.len >= 5);

    var list_buffer: [64]u32 = undefined;
    const list = try unstripify(&list_buffer, strip, 0xffffffff, &failure);
    try std.testing.expectEqual(indices.len, list.len);
    // The round trip preserves the triangle SET (winding-normalized), not
    // necessarily the order.
    var found: usize = 0;
    var i: usize = 0;
    while (i < indices.len) : (i += 3) {
        var j: usize = 0;
        while (j < list.len) : (j += 3) {
            const a = [3]u32{ indices[i], indices[i + 1], indices[i + 2] };
            for (0..3) |r| {
                const b = [3]u32{ list[j + r], list[j + (r + 1) % 3], list[j + (r + 2) % 3] };
                if (std.mem.eql(u32, &a, &b)) {
                    found += 1;
                    break;
                }
            } else continue;
            break;
        }
    }
    try std.testing.expectEqual(@as(usize, 3), found);
}

test "a strip written over its own indices is refused" {
    var failure: failure_.Failure = .{};
    var words = [_]u32{ 0, 1, 2, 0, 0, 0, 0, 0 };
    try std.testing.expectError(error.Overlap, stripify(&words, words[0..3], 3, 0, &failure));
    try std.testing.expectError(error.Overlap, stripify(words[2..], words[0..3], 3, 0, &failure));
    try std.testing.expectError(error.Overlap, unstripify(&words, words[0..3], 0, &failure));
    try std.testing.expectEqual(failure_.Reason.overlap, failure.frames()[0].reason);
}

test "a list with less room than its strip may fill is refused" {
    var failure: failure_.Failure = .{};
    var list: [6]u32 = undefined;
    const strip = [_]u32{ 0, 1, 2, 3 };
    try std.testing.expectEqual(@as(usize, 6), (try unstripify(&list, &strip, 0xffffffff, &failure)).len);
    try std.testing.expectError(error.BufferTooSmall, unstripify(list[0..5], &strip, 0xffffffff, &failure));
}

test "a strip too short for a triangle has none" {
    var failure: failure_.Failure = .{};
    for (0..3) |n| {
        try std.testing.expectEqual(@as(usize, 0), try unstripifyBound(n, &failure));
        try std.testing.expectEqual(@as(usize, 0), (try unstripify(&.{}, ([_]u32{ 5, 6 })[0..@min(n, 2)], 0, &failure)).len);
    }
    try std.testing.expectEqual(@as(usize, 3), try unstripifyBound(3, &failure));
}
