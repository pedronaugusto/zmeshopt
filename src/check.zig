//! The preconditions the idiomatic layer holds before it calls upstream,
//! checked in every build. Upstream asserts each one, and with `NDEBUG` a
//! violation is a heap write or a wrong answer, so none may rest on
//! `std.debug.assert`.

const std = @import("std");
const builtin = @import("builtin");
const aegis = @import("aegis");
const contract = @import("contract.zig");

pub const Error = error{
    /// An index buffer whose length is not a whole number of triangles.
    NotTriangles,
    /// A destination shorter than the result it must hold.
    BufferTooSmall,
    /// Two slices whose lengths the contract ties together differ.
    LengthMismatch,
    /// A parameter outside the range upstream accepts.
    OutOfRange,
    /// A destination that shares bytes with the input it is made from.
    Overlap,
};

/// `index_count` indices make whole triangles.
pub fn triangles(index_count: usize) Error!void {
    if (index_count % 3 != 0) return error.NotTriangles;
}

/// A destination of `have` elements holds the `need` the result takes.
pub fn room(have: usize, need: usize) Error!void {
    if (have < need) return error.BufferTooSmall;
}

/// A count whose bound, at most `each` for one of it, a `usize` holds:
/// upstream's bounds multiply unchecked, and one that wrapped is a size too
/// small. `rest` is what a bound may add for a header and a block begun.
pub fn countable(count: usize, each: usize) Error!void {
    const rest = 1 << 16;
    if (count > (std.math.maxInt(usize) - rest) / each) return error.OutOfRange;
}

/// Two lengths the contract ties together agree.
pub fn same(a: usize, b: usize) Error!void {
    if (a != b) return error.LengthMismatch;
}

/// A parameter upstream bounds is inside its range.
pub fn range(inside: bool) Error!void {
    if (!inside) return error.OutOfRange;
}

/// `value` is at least `min`, which a NaN is not.
pub fn atLeast(value: f32, min: f32) Error!void {
    if (!(value >= min)) return error.OutOfRange;
}

/// No bit of an options mask is set that no option names: upstream reads
/// some of them as switches of its own development.
pub fn options(mask: anytype) Error!void {
    if (mask._padding != 0) return error.OutOfRange;
}

/// `have` elements hold `count` runs of `run`, one every `stride`.
pub fn runs(have: usize, count: usize, stride: usize, run: usize) Error!void {
    if (count == 0) return;
    const last = std.math.mul(usize, count - 1, stride) catch return error.BufferTooSmall;
    const need = std.math.add(usize, last, run) catch return error.BufferTooSmall;
    try room(have, need);
}

/// The farthest a coordinate may lie from the origin, itself taken. Upstream
/// sums the squares of three differences of two (`clusterizer.cpp:345`): at
/// most 3 * (2 * 1e18)^2 = 1.2e37 here, where a float ends at 3.4e38. That
/// allows 5.3e18; this is the power of ten below it.
pub const farthest: f32 = 1e18;

/// The smallest extent a mesh may have beside 0. Upstream divides its grids
/// by it, which overflows a float below.
const smallest_extent: f32 = 1e-30;

/// The first of `vertices` that is not a finite position within `farthest`,
/// or null. `V` leads with the position's three floats.
pub fn firstFar(comptime V: type, vertices: []const V) ?usize {
    for (vertices, 0..) |*vertex, at| if (!near(position(V, vertex))) return at;
    return null;
}

pub fn near(p: @Vector(3, f32)) bool {
    return @reduce(.And, @abs(p) <= @as(@Vector(3, f32), @splat(farthest)));
}

/// How many positions this thread has read, for the tests alone.
pub threadlocal var positions_read: if (builtin.is_test) usize else void = if (builtin.is_test) 0 else {};

pub fn position(comptime V: type, vertex: *const V) [3]f32 {
    if (builtin.is_test) positions_read += 1;
    return contract.leading(V, 3, vertex).*;
}

/// `vertices`, each within `farthest`, are at one point or spread over an
/// extent upstream can divide by.
pub fn spread(comptime V: type, vertices: []const V) Error!void {
    if (vertices.len == 0) return;
    var low: @Vector(3, f32) = position(V, &vertices[0]);
    var high = low;
    for (vertices[1..]) |*vertex| {
        const p: @Vector(3, f32) = position(V, vertex);
        low = @min(low, p);
        high = @max(high, p);
    }
    try divisible(low, high);
}

/// `firstFar` and `spread` in one, for the vertices `indices` name alone,
/// each in `vertices`. Reads one position for each index, and nothing of a
/// vertex none names.
pub fn firstFarNamed(comptime V: type, vertices: []const V, indices: []const u32) Error!?u32 {
    if (indices.len == 0) return null;
    var low: @Vector(3, f32) = @splat(std.math.inf(f32));
    var high = -low;
    for (indices) |index| {
        const p: @Vector(3, f32) = position(V, &vertices[index]);
        if (!near(p)) return index;
        low = @min(low, p);
        high = @max(high, p);
    }
    try divisible(low, high);
    return null;
}

/// `firstFarNamed` where upstream divides by the extent of the triangles'
/// centroids, which can be far smaller than that of their vertices: it is
/// taken of the centroids upstream computes, to the last bit.
pub fn firstFarOfTriangles(comptime V: type, vertices: []const V, indices: []const u32) Error!?u32 {
    if (indices.len == 0) return null;
    var low: @Vector(3, f32) = @splat(std.math.inf(f32));
    var high = -low;
    var at: usize = 0;
    while (at < indices.len) : (at += 3) {
        var corners: [3]@Vector(3, f32) = undefined;
        for (&corners, indices[at..][0..3]) |*corner, index| {
            corner.* = position(V, &vertices[index]);
            if (!near(corner.*)) return index;
        }
        const centroid = (corners[0] + corners[1] + corners[2]) / @as(@Vector(3, f32), @splat(3));
        low = @min(low, centroid);
        high = @max(high, centroid);
    }
    try divisible(low, high);
    return null;
}

fn divisible(low: @Vector(3, f32), high: @Vector(3, f32)) Error!void {
    const extent = @reduce(.Max, high - low);
    try range(extent == 0 or extent >= smallest_extent);
}

/// `destination` shares no byte with `input`.
pub fn apart(destination: []const u32, input: []const u32) Error!void {
    if (destination.len == 0 or input.len == 0) return;
    const a = @intFromPtr(destination.ptr);
    const b = @intFromPtr(input.ptr);
    if (a < b + input.len * @sizeOf(u32) and b < a + destination.len * @sizeOf(u32)) return error.Overlap;
}

/// The position of the first of `indices` at or past `count`, or null.
/// Upstream reads or writes at every index and only asserts the bound.
pub fn firstPast(indices: anytype, count: usize) ?usize {
    return firstPastExcept(indices, count, null);
}

/// `firstPast` over a remap table, skipping upstream's mark for an entry
/// that maps nowhere (`~0`).
pub fn firstRemapPast(remap: []const u32, count: usize) ?usize {
    return firstPastExcept(remap, count, std.math.maxInt(u32));
}

fn firstPastExcept(indices: anytype, count: usize, comptime unused: ?u32) ?usize {
    const Index = @typeInfo(@TypeOf(indices)).pointer.child;
    // The largest first, in a loop that vectorizes; the position is looked
    // for only when there is a refusal to name.
    var largest: Index = 0;
    for (indices) |index| largest = @max(largest, if (unused != null and index == unused.?) 0 else index);
    if (indices.len == 0 or largest < count) return null;
    for (indices, 0..) |index, at| {
        if (unused != null and index == unused.?) continue;
        if (index >= count) return at;
    }
    // Entries that map nowhere alone, and a count of 0 besides.
    if (unused != null) return null;
    aegis.assert.never("the largest index is at or past `count`, so some index is");
}

test triangles {
    try triangles(6);
    try std.testing.expectError(error.NotTriangles, triangles(4));
}

test room {
    try room(3, 3);
    try std.testing.expectError(error.BufferTooSmall, room(2, 3));
}

test same {
    try same(3, 3);
    try std.testing.expectError(error.LengthMismatch, same(3, 4));
}

test range {
    try range(true);
    try std.testing.expectError(error.OutOfRange, range(false));
}

test atLeast {
    try atLeast(0, 0);
    for ([_]f32{ -1, std.math.nan(f32) }) |bad| try std.testing.expectError(error.OutOfRange, atLeast(bad, 0));
}

test options {
    const Mask = packed struct(u8) { one: bool = false, _padding: u7 = 0 };
    try options(Mask{ .one = true });
    try std.testing.expectError(error.OutOfRange, options(Mask{ ._padding = 0x40 }));
}

test runs {
    try runs(0, 0, 12, 3);
    try runs(7, 2, 4, 3);
    try std.testing.expectError(error.BufferTooSmall, runs(6, 2, 4, 3));
    // A product, then a sum, past what a usize holds.
    try std.testing.expectError(error.BufferTooSmall, runs(7, std.math.maxInt(usize), 4, 3));
    try std.testing.expectError(error.BufferTooSmall, runs(7, 2, std.math.maxInt(usize), 3));
}

test firstFar {
    const nan = std.math.nan(f32);
    try std.testing.expectEqual(@as(?usize, null), firstFar([3]f32, &.{ .{ 0, -1e18, 1e18 }, .{ 1e-40, 0, 0 } }));
    try std.testing.expectEqual(@as(?usize, 1), firstFar([3]f32, &.{ .{ 0, 0, 0 }, .{ 0, 0, 1.1e18 }, .{ nan, 0, 0 } }));
    try std.testing.expectEqual(@as(?usize, 0), firstFar([4]f32, &.{.{ 0, nan, 0, 0 }}));
    try std.testing.expectEqual(@as(?usize, 0), firstFar([3]f32, &.{.{ -std.math.inf(f32), 0, 0 }}));
    // What follows the position is not read as one.
    try std.testing.expectEqual(@as(?usize, null), firstFar([4]f32, &.{.{ 0, 0, 0, nan }}));
}

test spread {
    try spread([3]f32, &.{});
    try spread([3]f32, &.{ .{ 5, 5, 5 }, .{ 5, 5, 5 } });
    try spread([3]f32, &.{ .{ 0, 0, 0 }, .{ 0, 1e-29, 0 } });
    try std.testing.expectError(error.OutOfRange, spread([3]f32, &.{ .{ 0, 0, 0 }, .{ 0, 1e-31, 0 } }));
}

test firstFarNamed {
    const vertices = [_][3]f32{ .{ 0, 0, 0 }, @splat(std.math.nan(f32)), .{ 0, 1e-31, 0 }, .{ 5, 0, 0 } };
    try std.testing.expectEqual(@as(?u32, null), try firstFarNamed([3]f32, &vertices, &.{}));
    try std.testing.expectEqual(@as(?u32, null), try firstFarNamed([3]f32, &vertices, &.{ 0, 2, 3 }));
    try std.testing.expectEqual(@as(?u32, 1), try firstFarNamed([3]f32, &vertices, &.{ 0, 2, 1 }));
    try std.testing.expectError(error.OutOfRange, firstFarNamed([3]f32, &vertices, &.{ 0, 2, 0 }));
}

test firstFarOfTriangles {
    const vertices = [_][3]f32{ .{ 1.1e-30, 0, 0 }, .{ 2.3e-30, 0, 0 }, .{ 3.7e-30, 0, 0 }, @splat(std.math.nan(f32)), .{ 9, 0, 0 } };
    try std.testing.expectEqual(@as(?u32, null), try firstFarOfTriangles([3]f32, &vertices, &.{}));
    // One centroid has no extent, and two orders of one triangle may have two.
    try std.testing.expectEqual(@as(?u32, null), try firstFarOfTriangles([3]f32, &vertices, &.{ 0, 1, 2 }));
    try std.testing.expectError(error.OutOfRange, firstFarOfTriangles([3]f32, &vertices, &.{ 0, 1, 2, 0, 2, 1, 1, 0, 2, 1, 2, 0, 2, 0, 1, 2, 1, 0 }));
    try std.testing.expectEqual(@as(?u32, null), try firstFarOfTriangles([3]f32, &vertices, &.{ 0, 1, 2, 0, 2, 4 }));
    try std.testing.expectEqual(@as(?u32, 3), try firstFarOfTriangles([3]f32, &vertices, &.{ 0, 1, 2, 0, 3, 4 }));
}

test apart {
    var words: [6]u32 = undefined;
    try apart(words[0..3], words[3..]);
    try apart(words[0..0], &words);
    try std.testing.expectError(error.Overlap, apart(&words, &words));
    try std.testing.expectError(error.Overlap, apart(words[0..4], words[3..]));
}

test firstPast {
    try std.testing.expectEqual(@as(?usize, null), firstPast(@as([]const u32, &.{ 0, 2, 1 }), 3));
    try std.testing.expectEqual(@as(?usize, 1), firstPast(@as([]const u32, &.{ 0, 3, 4 }), 3));
    try std.testing.expectEqual(@as(?usize, 2), firstPast(@as([]const u8, &.{ 1, 0, 9 }), 2));
    try std.testing.expectEqual(@as(?usize, null), firstPast(@as([]const u32, &.{}), 0));
    try std.testing.expectEqual(@as(?usize, 0), firstPast(@as([]const u32, &.{0}), 0));
}

test firstRemapPast {
    const unused = std.math.maxInt(u32);
    try std.testing.expectEqual(@as(?usize, null), firstRemapPast(&.{ 1, unused, 0 }, 2));
    try std.testing.expectEqual(@as(?usize, 2), firstRemapPast(&.{ 1, unused, 2 }, 2));
    try std.testing.expectEqual(@as(?usize, 1), firstRemapPast(&.{ unused, 0 }, 0));
    try std.testing.expectEqual(@as(?usize, null), firstRemapPast(&.{ unused, unused }, 0));
}

test countable {
    const max = std.math.maxInt(usize);
    try countable(0, 1);
    try countable((max - (1 << 16)) / 6, 6);
    try std.testing.expectError(error.OutOfRange, countable((max - (1 << 16)) / 6 + 1, 6));
}
