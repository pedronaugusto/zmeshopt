//! Idiomatic layer: vertex decode filters.
//!
//! Slice-based wrappers over `src/c/decode_filters.zig`; each transforms the
//! output of `decodeVertexBuffer` in place. Generic over the element type so
//! the C API's "stride must be 4 or 8" prose becomes a compile error.

const std = @import("std");
const failure_ = @import("failure.zig");
const c = @import("c.zig").decode_filters;

fn checkStride(comptime E: type, comptime valid: []const usize, comptime what: []const u8) void {
    comptime for (valid) |s| {
        if (@sizeOf(E) == s) break;
    } else @compileError("zmeshopt: " ++ what ++ " does not accept elements of " ++
        @typeName(E) ++ "'s size");
}

/// Decodes octahedral unit vectors (signed K-bit X/Y, Z storing 1.0) in
/// place. Elements are 4 or 8 bytes of normalized integers (e.g. `[4]i8`,
/// `[4]i16`); the W component is preserved as is. An element whose X, Y and
/// Z are all 0, which no encoder writes, is refused.
pub fn decodeFilterOct(comptime E: type, buffer: []E, failure: *failure_.Failure) failure_.Error!void {
    checkStride(E, &.{ 4, 8 }, "the octahedral filter");
    if (firstZero(E, buffer, 0, 3)) |at| return failure_.refuseValue(failure, .decode_filter_oct, at);
    c.meshopt_decodeFilterOct(buffer.ptr, buffer.len, @sizeOf(E));
}

/// Decodes 3-component quaternion encoding in place. Elements are 8 bytes of
/// 16-bit integers (e.g. `[4]i16`).
pub fn decodeFilterQuat(comptime E: type, buffer: []E) void {
    checkStride(E, &.{8}, "the quaternion filter");
    c.meshopt_decodeFilterQuat(buffer.ptr, buffer.len, @sizeOf(E));
}

/// Decodes exponential floating-point encoding (`2^E*M`) in place, each
/// 32-bit component in isolation; the element size must be divisible by 4.
pub fn decodeFilterExp(comptime E: type, buffer: []E) void {
    comptime if (@sizeOf(E) == 0 or @sizeOf(E) % 4 != 0) @compileError("zmeshopt: the exponential filter needs an element size divisible " ++
        "by 4 and not 0, not " ++ @typeName(E) ++ "'s");
    c.meshopt_decodeFilterExp(buffer.ptr, buffer.len, @sizeOf(E));
}

/// Decodes YCoCg(+A) color encoding back to RGBA in place. Elements are 4 or
/// 8 bytes of normalized integers. An element whose alpha is 0, where an
/// encoder marks the scale, is refused.
pub fn decodeFilterColor(comptime E: type, buffer: []E, failure: *failure_.Failure) failure_.Error!void {
    checkStride(E, &.{ 4, 8 }, "the color filter");
    if (firstZero(E, buffer, 3, 4)) |at| return failure_.refuseValue(failure, .decode_filter_color, at);
    c.meshopt_decodeFilterColor(buffer.ptr, buffer.len, @sizeOf(E));
}

/// The first element of four components whose components `from` to `to` are
/// all 0, or null. Upstream divides by what they make up, and its scalar
/// kernels convert the result to an integer.
fn firstZero(comptime E: type, buffer: []const E, comptime from: usize, comptime to: usize) ?usize {
    const size = @sizeOf(E) / 4;
    for (buffer, 0..) |*element, at| {
        if (std.mem.allEqual(u8, std.mem.asBytes(element)[from * size .. to * size], 0)) return at;
    }
    return null;
}

test "an element a filter divides by zero for is refused, naming it" {
    var failure: failure_.Failure = .{};
    var vectors: [6][4]i16 = @splat(.{ 0, 0, 127, 0 });
    try decodeFilterOct([4]i16, &vectors, &failure);
    vectors = @splat(.{ 0, 1, 0, 0 });
    try decodeFilterOct([4]i16, &vectors, &failure);
    vectors = @splat(.{ 1, 0, 0, 0 });
    vectors[5] = .{ 0, 0, 0, 9 };
    try std.testing.expectError(error.OutOfRange, decodeFilterOct([4]i16, &vectors, &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .decode_filter_oct, .reason = .value_out_of_range, .at = 5 }}, failure.frames());

    failure = .{};
    var colors: [6][4]u8 = @splat(.{ 0, 0, 0, 0x80 });
    try decodeFilterColor([4]u8, &colors, &failure);
    colors = @splat(.{ 0, 0, 0, 1 });
    colors[4] = .{ 9, 9, 9, 0 };
    try std.testing.expectError(error.OutOfRange, decodeFilterColor([4]u8, &colors, &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .decode_filter_color, .reason = .value_out_of_range, .at = 4 }}, failure.frames());
}

// Round-trip tests for these live next to the encoders in
// `src/encode_filters.zig` — a decode filter is only meaningful on data its
// encoder produced.
