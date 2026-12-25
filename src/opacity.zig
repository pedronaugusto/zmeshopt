//! Idiomatic layer: opacity micromap generation.
//!
//! Slice-based wrappers over `src/c/opacity.zig`: measure the levels, then
//! rasterize each entry, then compact them all.

const std = @import("std");
const check = @import("check.zig");
const failure_ = @import("failure.zig");
const c = @import("c.zig").opacity;
const contract = @import("contract.zig");
// opacityMapMeasure has a late float; it crosses through src/abi_shim.c on
// every backend (src/shim.zig has the measurement).
const shim = @import("shim.zig");

/// The OMM state count: 2-state (opaque/transparent) or 4-state (adding
/// unknown-opaque/unknown-transparent).
pub const OpacityStates = enum(c_int) {
    two = 2,
    four = 4,
};

/// The alpha texture the rasterizer samples: `data` points at UNORM8 alpha
/// values, `stride` bytes apart within a row, 1 to 4, rows `pitch` bytes
/// apart. Each side is 1 to 16384 texels.
pub const AlphaTexture = struct {
    data: []const u8,
    stride: usize,
    pitch: usize,
    width: u32,
    height: u32,

    fn held(texture: AlphaTexture) check.Error!void {
        try checkSize(texture.width, texture.height);
        try check.range(texture.stride >= 1 and texture.stride <= 4);
        const row = texture.stride * texture.width;
        try check.range(texture.pitch >= row);
        try check.runs(texture.data.len, texture.height, texture.pitch, row - (texture.stride - 1));
    }
};

/// The texture sizes upstream takes (opacitymap.cpp).
fn checkSize(width: u32, height: u32) check.Error!void {
    try check.range(width >= 1 and width <= 16384 and height >= 1 and height <= 16384);
}

/// The finest subdivision: 4^12 triangles.
const max_subdivision = 12;

/// Whether `uv` names a texel of the repeated texture that upstream's integer
/// texel coordinates reach.
fn inTexels(uv: *const [2]f32, width: u32, height: u32) bool {
    const farthest = 1 << 28;
    return @abs(uv[0]) * @as(f32, @floatFromInt(width)) <= farthest and @abs(uv[1]) * @as(f32, @floatFromInt(height)) <= farthest;
}

/// The smallest target edge beside 0. Upstream divides a triangle's size, up to
/// 2^30 texels, by it and converts the logarithm to an integer
/// (`opacitymap.cpp:424`), which one that overflowed a float has none for.
const smallest_edge: f32 = 1e-20;

/// Computes a subdivision level per triangle, one entry for triangles of the
/// same UVs; returns the entry count. `levels`, `sources` and `omm_indices`
/// hold `indices.len / 3`. Each texture side is 1 to 16384, `max_level` at most
/// 12; a `target_edge` of 1e-20 or more subdivides adaptively, to its square in
/// texels of area, and one of 0 does not. `V` leads with the UV float2, finite and within 2^28 texels.
pub fn opacityMapMeasure(comptime V: type, levels: []u8, sources: []u32, omm_indices: []c_int, indices: []const u32, uvs: []const V, texture_width: u32, texture_height: u32, max_level: u4, target_edge: f32, failure: *failure_.Failure) failure_.Error!usize {
    contract.checkVertex(V, 2);
    try failure_.apart(failure, .opacity_map_measure, .{ levels, sources, omm_indices }, .{ indices, uvs });
    try failure_.held(failure, .opacity_map_measure, check.triangles(indices.len));
    const triangle_count = indices.len / 3;
    try failure_.held(failure, .opacity_map_measure, check.room(levels.len, triangle_count));
    try failure_.held(failure, .opacity_map_measure, check.room(sources.len, triangle_count));
    try failure_.held(failure, .opacity_map_measure, check.room(omm_indices.len, triangle_count));
    try failure_.held(failure, .opacity_map_measure, check.range(max_level <= max_subdivision));
    try failure_.held(failure, .opacity_map_measure, checkSize(texture_width, texture_height));
    try failure_.held(failure, .opacity_map_measure, check.atLeast(target_edge, 0));
    try failure_.held(failure, .opacity_map_measure, check.range(target_edge == 0 or target_edge >= smallest_edge));
    try failure_.bounded(failure, .opacity_map_measure, indices, uvs.len);
    for (uvs, 0..) |*uv, at| if (!inTexels(contract.leading(V, 2, uv), texture_width, texture_height)) return failure_.refuseValue(failure, .opacity_map_measure, at);
    return shim.zmeshopt_shim_opacityMapMeasure(target_edge, levels.ptr, sources.ptr, omm_indices.ptr, indices.ptr, indices.len, contract.floatPtr(V, uvs), uvs.len, @sizeOf(V), texture_width, texture_height, max_level);
}

/// Rasterizes opacity for one triangle entry by
/// sampling the alpha texture (bilinear, 0.5 cutoff). Size `result` with
/// `opacityMapEntrySize`.
pub fn opacityMapRasterize(result: []u8, level: u4, states: OpacityStates, uv0: *const [2]f32, uv1: *const [2]f32, uv2: *const [2]f32, texture: AlphaTexture, failure: *failure_.Failure) failure_.Error!void {
    try failure_.apart(failure, .opacity_map_rasterize, .{result}, .{ texture.data, uv0, uv1, uv2 });
    try failure_.held(failure, .opacity_map_rasterize, check.range(level <= max_subdivision));
    try failure_.held(failure, .opacity_map_rasterize, check.room(result.len, c.meshopt_opacityMapEntrySize(level, @backingInt(states))));
    try failure_.held(failure, .opacity_map_rasterize, texture.held());
    for ([_]*const [2]f32{ uv0, uv1, uv2 }, 0..) |uv, at| if (!inTexels(uv, texture.width, texture.height)) return failure_.refuseValue(failure, .opacity_map_rasterize, at);
    c.meshopt_opacityMapRasterize(result.ptr, level, @backingInt(states), uv0, uv1, uv2, texture.data.ptr, texture.stride, texture.pitch, texture.width, texture.height);
}

/// Bytes one OMM entry occupies at `level`, at most 12, and `states`.
pub fn opacityMapEntrySize(level: u4, states: OpacityStates, failure: *failure_.Failure) failure_.Error!usize {
    try failure_.held(failure, .opacity_map_entry_size, check.range(level <= max_subdivision));
    return c.meshopt_opacityMapEntrySize(level, @backingInt(states));
}

/// Merges identical entries and puts the special indices (-4..-1) where they
/// can stand; returns the entry count left. `levels.len` entries go in, all
/// updated in place: `data` ends at the last offset plus its entry's size.
/// Each level is at most 12, each entry lies in `data`, which also holds the
/// sum of their sizes, and each index, one a triangle, is negative or names an
/// entry.
pub fn opacityMapCompact(data: []u8, levels: []u8, offsets: []u32, omm_indices: []c_int, states: OpacityStates, failure: *failure_.Failure) failure_.Error!usize {
    try failure_.apart(failure, .opacity_map_compact, .{ data, levels, offsets, omm_indices }, .{});
    try failure_.held(failure, .opacity_map_compact, check.same(offsets.len, levels.len));
    // Upstream writes each entry behind those it kept before it knows whether
    // to keep it, so entries that share bytes would run past `data`.
    var total: usize = 0;
    for (levels, offsets, 0..) |level, offset, at| {
        try failure_.held(failure, .opacity_map_compact, check.range(level <= max_subdivision));
        const size = c.meshopt_opacityMapEntrySize(level, @backingInt(states));
        if (offset > data.len or size > data.len - offset) return failure_.refuseAt(failure, .opacity_map_compact, at);
        total += size;
        try failure_.held(failure, .opacity_map_compact, check.room(data.len, total));
    }
    for (omm_indices, 0..) |index, at| {
        if (index >= 0 and @as(c_uint, @intCast(index)) >= levels.len) return failure_.refuseAt(failure, .opacity_map_compact, at);
    }
    return c.meshopt_opacityMapCompact(data.ptr, data.len, levels.ptr, offsets.ptr, levels.len, omm_indices.ptr, omm_indices.len, @backingInt(states));
}

test opacityMapMeasure {
    var failure: failure_.Failure = .{};
    // Two triangles over the same UVs: measure deduplicates them to one entry.
    const uvs = [_][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 } };
    const indices = [_]u32{ 0, 1, 2, 0, 1, 2 };
    var levels: [2]u8 = undefined;
    var sources: [2]u32 = undefined;
    var omm_indices: [2]c_int = undefined;
    const entries = try opacityMapMeasure([2]f32, &levels, &sources, &omm_indices, &indices, &uvs, 64, 64, 4, 0, &failure);
    try std.testing.expectEqual(@as(usize, 1), entries);
    try std.testing.expectEqual(omm_indices[0], omm_indices[1]);
    try std.testing.expect(levels[0] <= 4);
}

test opacityMapRasterize {
    var failure: failure_.Failure = .{};
    // A fully opaque texture rasterizes to all-opaque 2-state bits.
    const texture_data = @as([(8 * 8)]u8, @splat(255));
    const texture = AlphaTexture{ .data = &texture_data, .stride = 1, .pitch = 8, .width = 8, .height = 8 };
    const level = 2;
    const size = try opacityMapEntrySize(level, .two, &failure);
    try std.testing.expectEqual(@as(usize, 2), size); // 4^2 tris / 8 bits
    var result: [2]u8 = undefined;
    try opacityMapRasterize(&result, level, .two, &.{ 0, 0 }, &.{ 1, 0 }, &.{ 0, 1 }, texture, &failure);
    try std.testing.expectEqualSlices(u8, &.{ 0xff, 0xff }, &result);
}

test opacityMapCompact {
    var failure: failure_.Failure = .{};
    // Two identical all-opaque entries compact to the special index -1
    // (predefined fully-opaque), leaving zero stored entries.
    var data = [_]u8{ 0xff, 0xff };
    var levels = [_]u8{ 0, 0 };
    var offsets = [_]u32{ 0, 1 };
    var omm_indices = [_]c_int{ 0, 1 };
    const remaining = try opacityMapCompact(&data, &levels, &offsets, &omm_indices, .two, &failure);
    try std.testing.expectEqual(@as(usize, 0), remaining);
    for (omm_indices) |i| try std.testing.expect(i < 0);
}

test "a texture whose bytes do not hold what its sizes say is refused" {
    var failure: failure_.Failure = .{};
    var result: [2]u8 = undefined;
    const data: [64]u8 = @splat(255);
    const good: AlphaTexture = .{ .data = data[0..61], .stride = 4, .pitch = 16, .width = 4, .height = 4 };
    try opacityMapRasterize(&result, 2, .two, &.{ 0, 0 }, &.{ 1, 0 }, &.{ 0, 1 }, good, &failure);

    var short = good;
    short.data = data[0..60];
    try std.testing.expectError(error.BufferTooSmall, opacityMapRasterize(&result, 2, .two, &.{ 0, 0 }, &.{ 1, 0 }, &.{ 0, 1 }, short, &failure));
    const bad = [_]AlphaTexture{
        .{ .data = &data, .stride = 0, .pitch = 16, .width = 4, .height = 4 },
        .{ .data = &data, .stride = 5, .pitch = 20, .width = 4, .height = 1 },
        .{ .data = &data, .stride = 4, .pitch = 15, .width = 4, .height = 4 },
        .{ .data = &data, .stride = 1, .pitch = 4, .width = 0, .height = 4 },
        .{ .data = &data, .stride = 1, .pitch = 4, .width = 4, .height = 0 },
        .{ .data = &data, .stride = 1, .pitch = 16385, .width = 16385, .height = 1 },
        .{ .data = &data, .stride = 1, .pitch = 4, .width = 4, .height = 16385 },
    };
    for (bad) |texture| {
        failure = .{};
        try std.testing.expectError(error.OutOfRange, opacityMapRasterize(&result, 2, .two, &.{ 0, 0 }, &.{ 1, 0 }, &.{ 0, 1 }, texture, &failure));
    }
}

test "a UV upstream has no texel for is refused, naming it" {
    var failure: failure_.Failure = .{};
    var result: [1]u8 = undefined;
    const data: [4]u8 = @splat(255);
    const texture: AlphaTexture = .{ .data = &data, .stride = 1, .pitch = 2, .width = 2, .height = 2 };
    var levels: [1]u8 = undefined;
    var sources: [1]u32 = undefined;
    var omm_indices: [1]c_int = undefined;
    // 2^27 repeats of two texels.
    const last = 1 << 27;
    try opacityMapRasterize(&result, 0, .two, &.{ 0, 0 }, &.{ last, 0 }, &.{ 0, -last }, texture, &failure);
    _ = try opacityMapMeasure([2]f32, &levels, &sources, &omm_indices, &.{ 0, 1, 2 }, &.{ .{ 0, 0 }, .{ last, 0 }, .{ 0, -last } }, 2, 2, 1, 1, &failure);
    for ([_]f32{ last * 1.01, std.math.nan(f32), -std.math.inf(f32) }) |far| {
        failure = .{};
        try std.testing.expectError(error.OutOfRange, opacityMapRasterize(&result, 0, .two, &.{ 0, 0 }, &.{ 0, far }, &.{ 0, 1 }, texture, &failure));
        try std.testing.expectError(error.OutOfRange, opacityMapMeasure([2]f32, &levels, &sources, &omm_indices, &.{ 0, 1, 2 }, &.{ .{ 0, 0 }, .{ 1, 0 }, .{ far, 0 } }, 2, 2, 1, 1, &failure));
        try std.testing.expectEqualSlices(failure_.Frame, &.{
            .{ .call = .opacity_map_rasterize, .reason = .value_out_of_range, .at = 1 },
            .{ .call = .opacity_map_measure, .reason = .value_out_of_range, .at = 2 },
        }, failure.frames());
    }
}

test "a subdivision level past 12 is refused" {
    var failure: failure_.Failure = .{};
    try std.testing.expectEqual(@as(usize, 1 << 21), try opacityMapEntrySize(12, .two, &failure));
    try std.testing.expectError(error.OutOfRange, opacityMapEntrySize(13, .two, &failure));
    var result: [2]u8 = undefined;
    const data: [1]u8 = .{0};
    try std.testing.expectError(error.OutOfRange, opacityMapRasterize(&result, 13, .two, &.{ 0, 0 }, &.{ 1, 0 }, &.{ 0, 1 }, .{ .data = &data, .stride = 1, .pitch = 1, .width = 1, .height = 1 }, &failure));
}

test "a measured texture's size and target edge are held to their ranges" {
    var failure: failure_.Failure = .{};
    const uvs = [_][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 } };
    var levels: [1]u8 = undefined;
    var sources: [1]u32 = undefined;
    var omm_indices: [1]c_int = undefined;
    const Case = struct { u32, u32, u4, f32 };
    for ([_]Case{ .{ 0, 4, 4, 0 }, .{ 4, 0, 4, 0 }, .{ 16385, 4, 4, 0 }, .{ 4, 16385, 4, 0 }, .{ 4, 4, 13, 0 }, .{ 4, 4, 4, -1 }, .{ 4, 4, 4, std.math.nan(f32) } }) |bad| {
        failure = .{};
        try std.testing.expectError(error.OutOfRange, opacityMapMeasure([2]f32, &levels, &sources, &omm_indices, &.{ 0, 1, 2 }, &uvs, bad[0], bad[1], bad[2], bad[3], &failure));
    }
}

test "compacting entries that are not where they say is refused, naming the entry" {
    // Four 4-state entries of level 1, a byte each, all different.
    const Case = struct { levels: [4]u8 = @splat(1), offsets: [4]u32 = .{ 0, 1, 2, 3 }, indices: [4]c_int = .{ 0, 1, 2, 3 }, bytes: usize = 4, err: ?failure_.Error = null, frame: failure_.Frame = .{ .call = .opacity_map_compact, .reason = .index_out_of_range } };
    const cases = [_]Case{
        .{},
        .{ .levels = .{ 1, 13, 1, 1 }, .err = error.OutOfRange, .frame = .{ .call = .opacity_map_compact, .reason = .out_of_range } },
        .{ .offsets = .{ 0, 1, 4, 3 }, .err = error.OutOfRange, .frame = .{ .call = .opacity_map_compact, .reason = .index_out_of_range, .at = 2 } },
        .{ .offsets = .{ 0, 1, 2, std.math.maxInt(u32) }, .err = error.OutOfRange, .frame = .{ .call = .opacity_map_compact, .reason = .index_out_of_range, .at = 3 } },
        .{ .indices = .{ 0, 4, 2, -1 }, .err = error.OutOfRange, .frame = .{ .call = .opacity_map_compact, .reason = .index_out_of_range, .at = 1 } },
        // Two entries over the same bytes: each lies in `data`, both do not.
        .{ .bytes = 3, .offsets = .{ 0, 1, 2, 2 }, .err = error.BufferTooSmall, .frame = .{ .call = .opacity_map_compact, .reason = .buffer_too_small } },
    };
    for (cases) |case| {
        var failure: failure_.Failure = .{};
        var data = [_]u8{ 0b00011011, 0b00011010, 0b00010011, 0b00010010 };
        var levels = case.levels;
        var offsets = case.offsets;
        var indices = case.indices;
        const result = opacityMapCompact(data[0..case.bytes], &levels, &offsets, &indices, .four, &failure);
        if (case.err) |want| {
            try std.testing.expectError(want, result);
            try std.testing.expectEqualSlices(failure_.Frame, &.{case.frame}, failure.frames());
        } else try std.testing.expectEqual(@as(usize, 4), try result);
    }
}

test "a target edge too small to divide by is refused, and the smallest taken subdivides to the last" {
    var failure: failure_.Failure = .{};
    var levels: [1]u8 = undefined;
    var sources: [1]u32 = undefined;
    var omm_indices: [1]c_int = undefined;
    // The largest triangle the texel limit leaves: 2^28 texels each way from 0.
    const far = 1 << 14;
    const uvs = [_][2]f32{ .{ -far, -far }, .{ far, -far }, .{ -far, far } };
    _ = try opacityMapMeasure([2]f32, &levels, &sources, &omm_indices, &.{ 0, 1, 2 }, &uvs, 16384, 16384, 12, smallest_edge, &failure);
    try std.testing.expectEqual(@as(u8, 12), levels[0]);
    for ([_]f32{ smallest_edge / 2.0, 1e-38, std.math.floatTrueMin(f32) }) |edge|
        try std.testing.expectError(error.OutOfRange, opacityMapMeasure([2]f32, &levels, &sources, &omm_indices, &.{ 0, 1, 2 }, &uvs, 16384, 16384, 12, edge, &failure));
}
