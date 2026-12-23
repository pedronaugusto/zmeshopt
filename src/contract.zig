//! Comptime contracts shared by the idiomatic layer.
//!
//! Every wrapper that takes a `[]const V` vertex stream funnels through these,
//! so the rules the C API states in prose — "positions must have a float3 in
//! the first 12 bytes", "stride must be a multiple of 4", "stride must not
//! exceed 256 bytes" — fail compilation instead of corrupting a run. The
//! typed streams become the flat pointers upstream reads here, nowhere else.

const std = @import("std");

/// A vertex type whose first `leading_floats * 4` bytes are the floats the
/// C function reads; the stride is `@sizeOf(V)`. Data whose float stream does
/// not lead the vertex layout can always call the raw externs under `c`.
pub fn checkVertex(comptime V: type, comptime leading_floats: usize) void {
    comptime {
        if (@sizeOf(V) < leading_floats * @sizeOf(f32)) @compileError("zmeshopt: " ++ @typeName(V) ++ " is smaller than the " ++
            "leading floats this function reads from each vertex");
        if (@sizeOf(V) > 256) @compileError("zmeshopt: " ++ @typeName(V) ++ " is larger than the 256-byte stride " ++
            "ceiling every position- and vertex-taking meshoptimizer entry point asserts");
        if (@sizeOf(V) % 4 != 0) @compileError("zmeshopt: " ++ @typeName(V) ++ "'s size is not a multiple of 4, " ++
            "which meshoptimizer requires of every vertex stride");
        if (@alignOf(V) < @alignOf(f32)) @compileError("zmeshopt: " ++ @typeName(V) ++ " is under-aligned for the f32 " ++
            "reads meshoptimizer performs on it");
    }
}

/// A vertex type upstream takes as opaque bytes rather than floats: it hashes
/// or copies `@sizeOf(V)` of each vertex and bounds that at both ends
/// (indexgenerator.cpp). No stride rule applies — these entry points read
/// whole vertices, not a leading float run.
pub fn checkVertexSize(comptime V: type) void {
    comptime if (@sizeOf(V) == 0 or @sizeOf(V) > 256) @compileError("zmeshopt: " ++ @typeName(V) ++ "'s size is outside " ++
        "the 1 to 256 bytes meshoptimizer reads from each vertex");
}

/// The leading-float3 pointer of a checked vertex stream.
pub fn floatPtr(comptime V: type, vertices: []const V) [*]const f32 {
    return @ptrCast(@alignCast(vertices.ptr)); // safe: checkVertex proved V holds leading f32s at f32 alignment
}

/// The `n` floats one checked vertex leads with.
pub fn leading(comptime V: type, comptime n: usize, vertex: *const V) *const [n]f32 {
    return floatPtr(V, @as(*const [1]V, vertex))[0..n];
}

/// Mutable variant of `floatPtr`, for the in-place update entry points.
pub fn floatPtrMut(comptime V: type, vertices: []V) [*]f32 {
    return @ptrCast(@alignCast(vertices.ptr)); // safe: checkVertex proved V holds leading f32s at f32 alignment
}

/// The floats `items`, each an array of them however nested, are made of.
pub fn floats(items: anytype) [*]const f32 {
    comptime checkFloats(@TypeOf(items[0]));
    return @ptrCast(items.ptr);
}

/// The same, for upstream to write.
pub fn floatsMut(items: anytype) [*]f32 {
    comptime checkFloats(@TypeOf(items[0]));
    return @ptrCast(items.ptr);
}

/// The bytes one-byte `items` are.
pub fn bytes(items: anytype) [*]const u8 {
    comptime if (@sizeOf(@TypeOf(items[0])) != 1) @compileError("zmeshopt: " ++ @typeName(@TypeOf(items[0])) ++ " is not one byte");
    return @ptrCast(items.ptr);
}

fn checkFloats(comptime E: type) void {
    if (E == f32) return;
    switch (@typeInfo(E)) {
        .array => |array| checkFloats(array.child),
        else => @compileError("zmeshopt: " ++ @typeName(E) ++ " is not made of floats"),
    }
}

/// An encoded element whose size is one of `sizes`, the strides upstream takes.
pub fn checkElement(comptime E: type, comptime sizes: []const usize) void {
    comptime for (sizes) |size| {
        if (@sizeOf(E) == size) break;
    } else @compileError("zmeshopt: " ++ @typeName(E) ++ " is no size this filter encodes");
}

test floats {
    var corners = [_][2][3]f32{.{ .{ 1, 2, 3 }, .{ 4, 5, 6 } }};
    const triangles: [][2][3]f32 = &corners;
    try std.testing.expectEqualSlices(f32, &.{ 1, 2, 3, 4, 5, 6 }, floats(triangles)[0..6]);
    floatsMut(triangles)[4] = 9;
    try std.testing.expectEqual(@as(f32, 9), corners[0][1][1]);
}

test bytes {
    const flags = [_]packed struct(u8) { a: bool, rest: u7 }{ .{ .a = true, .rest = 0 }, .{ .a = false, .rest = 1 } };
    try std.testing.expectEqualSlices(u8, &.{ 1, 2 }, bytes(@as([]const @TypeOf(flags[0]), &flags))[0..2]);
}

test checkVertex {
    // Both ceilings are inclusive: a 256-byte vertex is the largest one
    // meshoptimizer accepts, so it must still compile.
    checkVertex([64]f32, 3);
    checkVertex([3]f32, 3);
    checkVertex([2]f32, 2);
    checkVertexSize([256]u8);
    checkVertexSize(u8);
}
