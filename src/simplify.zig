//! Idiomatic layer: mesh, point cloud and prune simplifiers.
//!
//! Slice-based wrappers over `src/c/simplify.zig`. Simplifiers that report a
//! result error always receive an out slot and return it in `Result` — the
//! C API's nullable pointer exists only to make the report optional, and a
//! float is not worth an optional parameter.

const std = @import("std");
const check = @import("check.zig");
const failure_ = @import("failure.zig");
const c = @import("c.zig").simplify;
const contract = @import("contract.zig");
// The four simplifiers with a late float cross through src/abi_shim.c on
// every backend — see src/shim.zig for the measured miscompilation this
// sidesteps. `meshopt_simplifyPrune` and `meshopt_simplifyPoints` keep the
// direct call: their float sits within the first 6 integer-class slots.
const shim = @import("shim.zig");

pub const Options = c.SimplifyOptions;
pub const VertexFlags = c.SimplifyVertexFlags;

/// What a simplifier produced: the surviving indices (a prefix of the
/// destination buffer) and the resulting error, in the units the call's
/// options selected (relative to mesh extents unless `.error_absolute`;
/// convert with `scale`).
pub const Result = struct {
    indices: []u32,
    err: f32,
};

/// Extra per-vertex attributes folded into the simplifier's error metric:
/// `weights.len` floats per vertex, at most 32, weighted per component, each
/// weight 0 or more.
pub const Attributes = struct {
    values: []const f32,
    /// Bytes between consecutive vertices' attributes in `values`: a
    /// multiple of 4, no less than the weighted floats take, at most 256.
    stride: usize,
    weights: []const f32,
};

/// `Attributes` for the in-place update simplifier, which rewrites them.
pub const MutableAttributes = struct {
    values: []f32,
    stride: usize,
    weights: []const f32,
};

/// Vertex colors for the point simplifier: a float3 per vertex, read every
/// `stride` bytes, a multiple of 4 from 12 to 256.
pub const Colors = struct {
    values: []const f32,
    stride: usize,
};

/// What the three simplifiers that take options share, an error of 0 or
/// more and a target no larger than the mesh among it.
fn checkMesh(indices: []const u32, target_index_count: usize, target_error: f32, options: Options) check.Error!void {
    try check.triangles(indices.len);
    try check.range(target_index_count <= indices.len);
    try check.atLeast(target_error, 0);
    try check.options(options);
}

fn checkAttributes(attributes: anytype, vertex_count: usize) check.Error!void {
    const attr = attributes orelse return;
    const floats = attr.weights.len;
    try check.range(floats <= 32 and attr.stride <= 256 and attr.stride % @sizeOf(f32) == 0);
    try check.range(attr.stride >= floats * @sizeOf(f32));
    for (attr.weights) |weight| try check.atLeast(weight, 0);
    if (floats > 0) try check.runs(attr.values.len, vertex_count, attr.stride / @sizeOf(f32), floats);
}

/// What `apart` is told of an optional stream's own memory.
fn valuesOf(stream: anytype) ?@FieldType(@typeInfo(@TypeOf(stream)).optional.child, "values") {
    return if (stream) |given| given.values else null;
}

fn weightsOf(attributes: anytype) ?[]const f32 {
    return if (attributes) |given| given.weights else null;
}

fn lockPtr(vertex_lock: ?[]const VertexFlags, vertex_count: usize) check.Error!?[*]const u8 {
    const lock = vertex_lock orelse return null;
    try check.same(lock.len, vertex_count);
    return contract.bytes(lock);
}

/// Reduces triangle count while preserving appearance; `destination` needs
/// `indices.len` elements worst case (NOT `target_index_count`, at most
/// `indices.len` — the simplifier may stop short on topology or
/// `target_error`, 0 or more).
pub fn simplify(comptime V: type, destination: []u32, indices: []const u32, vertices: []const V, target_index_count: usize, target_error: f32, options: Options, failure: *failure_.Failure) failure_.Error!Result {
    contract.checkVertex(V, 3);
    try failure_.apart(failure, .simplify, .{destination}, .{ indices, vertices });
    try failure_.held(failure, .simplify, checkMesh(indices, target_index_count, target_error, options));
    try failure_.held(failure, .simplify, check.room(destination.len, indices.len));
    try failure_.bounded(failure, .simplify, indices, vertices.len);
    try placed(failure, .simplify, V, vertices, indices, options);
    var err: f32 = 0;
    const n = shim.zmeshopt_shim_simplify(target_error, destination.ptr, indices.ptr, indices.len, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V), target_index_count, options, &err);
    return .{ .indices = destination[0..n], .err = err };
}

/// `simplify` with attribute values folded into the error metric and an
/// optional per-vertex lock/protect/priority array.
pub fn simplifyWithAttributes(comptime V: type, destination: []u32, indices: []const u32, vertices: []const V, attributes: ?Attributes, vertex_lock: ?[]const VertexFlags, target_index_count: usize, target_error: f32, options: Options, failure: *failure_.Failure) failure_.Error!Result {
    contract.checkVertex(V, 3);
    try failure_.apart(failure, .simplify_with_attributes, .{destination}, .{ indices, vertices, valuesOf(attributes), weightsOf(attributes), vertex_lock });
    try failure_.held(failure, .simplify_with_attributes, checkMesh(indices, target_index_count, target_error, options));
    try failure_.held(failure, .simplify_with_attributes, check.room(destination.len, indices.len));
    try failure_.held(failure, .simplify_with_attributes, checkAttributes(attributes, vertices.len));
    try failure_.bounded(failure, .simplify_with_attributes, indices, vertices.len);
    try placed(failure, .simplify_with_attributes, V, vertices, indices, options);
    var err: f32 = 0;
    const n = shim.zmeshopt_shim_simplifyWithAttributes(
        target_error,
        destination.ptr,
        indices.ptr,
        indices.len,
        contract.floatPtr(V, vertices),
        vertices.len,
        @sizeOf(V),
        if (attributes) |attr| attr.values.ptr else null,
        if (attributes) |attr| attr.stride else 0,
        if (attributes) |attr| attr.weights.ptr else null,
        if (attributes) |attr| attr.weights.len else 0,
        try failure_.held(failure, .simplify_with_attributes, lockPtr(vertex_lock, vertices.len)),
        target_index_count,
        options,
        &err,
    );
    return .{ .indices = destination[0..n], .err = err };
}

/// `simplifyWithAttributes` variant that destructively updates `indices`,
/// `vertices` and the attribute values in place for optimal appearance;
/// the returned indices are a prefix of `indices`.
pub fn simplifyWithUpdate(comptime V: type, indices: []u32, vertices: []V, attributes: ?MutableAttributes, vertex_lock: ?[]const VertexFlags, target_index_count: usize, target_error: f32, options: Options, failure: *failure_.Failure) failure_.Error!Result {
    contract.checkVertex(V, 3);
    try failure_.apart(failure, .simplify_with_update, .{ indices, vertices, valuesOf(attributes) }, .{ weightsOf(attributes), vertex_lock });
    try failure_.held(failure, .simplify_with_update, checkMesh(indices, target_index_count, target_error, options));
    try failure_.held(failure, .simplify_with_update, checkAttributes(attributes, vertices.len));
    try failure_.bounded(failure, .simplify_with_update, indices, vertices.len);
    try placed(failure, .simplify_with_update, V, vertices, indices, options);
    var err: f32 = 0;
    const n = shim.zmeshopt_shim_simplifyWithUpdate(
        target_error,
        indices.ptr,
        indices.len,
        contract.floatPtrMut(V, vertices),
        vertices.len,
        @sizeOf(V),
        if (attributes) |attr| attr.values.ptr else null,
        if (attributes) |attr| attr.stride else 0,
        if (attributes) |attr| attr.weights.ptr else null,
        if (attributes) |attr| attr.weights.len else 0,
        try failure_.held(failure, .simplify_with_update, lockPtr(vertex_lock, vertices.len)),
        target_index_count,
        options,
        &err,
    );
    return .{ .indices = indices[0..n], .err = err };
}

/// Refuses positions upstream cannot compute with, among those it reads.
fn placed(failure: *failure_.Failure, call: failure_.Call, comptime V: type, vertices: []const V, indices: []const u32, options: Options) check.Error!void {
    return if (options.sparse) failure_.placedNamed(failure, call, V, vertices, indices) else failure_.placed(failure, call, V, vertices);
}

/// Sloppy simplifier: does not preserve topology, sacrifices appearance for
/// speed. Locked vertices must be flagged consistently across all indices
/// sharing a position; `target_error` is in [0..1].
pub fn simplifySloppy(comptime V: type, destination: []u32, indices: []const u32, vertices: []const V, vertex_lock: ?[]const VertexFlags, target_index_count: usize, target_error: f32, failure: *failure_.Failure) failure_.Error!Result {
    contract.checkVertex(V, 3);
    try failure_.apart(failure, .simplify_sloppy, .{destination}, .{ indices, vertices, vertex_lock });
    try failure_.held(failure, .simplify_sloppy, checkMesh(indices, target_index_count, target_error, .{}));
    try failure_.held(failure, .simplify_sloppy, check.room(destination.len, indices.len));
    try failure_.bounded(failure, .simplify_sloppy, indices, vertices.len);
    try failure_.placed(failure, .simplify_sloppy, V, vertices);
    var err: f32 = 0;
    const n = shim.zmeshopt_shim_simplifySloppy(target_error, destination.ptr, indices.ptr, indices.len, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V), try failure_.held(failure, .simplify_sloppy, lockPtr(vertex_lock, vertices.len)), target_index_count, &err);
    return .{ .indices = destination[0..n], .err = err };
}

/// Removes small isolated parts of the mesh; returns the surviving prefix of
/// `destination`. `target_error` is in [0..1], relative to mesh extents.
pub fn simplifyPrune(comptime V: type, destination: []u32, indices: []const u32, vertices: []const V, target_error: f32, failure: *failure_.Failure) failure_.Error![]u32 {
    contract.checkVertex(V, 3);
    try failure_.apart(failure, .simplify_prune, .{destination}, .{ indices, vertices });
    try failure_.held(failure, .simplify_prune, checkMesh(indices, 0, target_error, .{}));
    try failure_.held(failure, .simplify_prune, check.room(destination.len, indices.len));
    try failure_.bounded(failure, .simplify_prune, indices, vertices.len);
    try failure_.placed(failure, .simplify_prune, V, vertices);
    const n = c.meshopt_simplifyPrune(destination.ptr, indices.ptr, indices.len, contract.floatPtr(V, vertices), vertices.len, @sizeOf(V), target_error);
    return destination[0..n];
}

/// Point cloud simplifier; writes the indices of kept points and returns the
/// written prefix. `destination.len` is the target point count, at most
/// `vertices.len`; a color weight of 1.0 is a safe default when colors are
/// given.
pub fn simplifyPoints(comptime V: type, destination: []u32, vertices: []const V, colors: ?Colors, color_weight: f32, failure: *failure_.Failure) failure_.Error![]u32 {
    contract.checkVertex(V, 3);
    try failure_.apart(failure, .simplify_points, .{destination}, .{ vertices, valuesOf(colors) });
    try failure_.held(failure, .simplify_points, check.range(destination.len <= vertices.len));
    try failure_.placed(failure, .simplify_points, V, vertices);
    if (colors) |col| {
        try failure_.held(failure, .simplify_points, check.range(col.stride >= 12 and col.stride <= 256 and col.stride % @sizeOf(f32) == 0));
        try failure_.held(failure, .simplify_points, check.runs(col.values.len, vertices.len, col.stride / @sizeOf(f32), 3));
    }
    const n = c.meshopt_simplifyPoints(
        destination.ptr,
        contract.floatPtr(V, vertices),
        vertices.len,
        @sizeOf(V),
        if (colors) |col| col.values.ptr else null,
        if (colors) |col| col.stride else 0,
        color_weight,
        destination.len,
    );
    return destination[0..n];
}

/// The factor converting between absolute and relative simplifier error:
/// divide absolute error by it before passing `target_error`, multiply a
/// relative `Result.err` by it to get absolute error.
pub fn scale(comptime V: type, vertices: []const V) f32 {
    contract.checkVertex(V, 3);
    return c.meshopt_simplifyScale(contract.floatPtr(V, vertices), vertices.len, @sizeOf(V));
}

/// A grid mesh for the simplifier tests: (n+1)^2 vertices, 2n^2 triangles,
/// all coplanar so simplification can be aggressive.
fn gridMesh(comptime n: usize) struct { vertices: [(n + 1) * (n + 1)][3]f32, indices: [n * n * 6]u32 } {
    var vertices: [(n + 1) * (n + 1)][3]f32 = undefined;
    for (0..n + 1) |y| for (0..n + 1) |x| {
        vertices[y * (n + 1) + x] = .{ @floatFromInt(x), @floatFromInt(y), 0 };
    };
    var indices: [n * n * 6]u32 = undefined;
    for (0..n) |y| for (0..n) |x| {
        const tl = y * (n + 1) + x;
        const quad = [6]usize{ tl, tl + 1, tl + n + 1, tl + 1, tl + n + 2, tl + n + 1 };
        for (quad, 0..) |q, k| indices[(y * n + x) * 6 + k] = @intCast(q);
    };
    return .{ .vertices = vertices, .indices = indices };
}

test simplify {
    var failure: failure_.Failure = .{};
    const mesh = gridMesh(8);
    var destination: [mesh.indices.len]u32 = undefined;
    const result = try simplify([3]f32, &destination, &mesh.indices, &mesh.vertices, 6, 1e-2, .{}, &failure);
    // A flat grid collapses hard; the result must honor the worst case
    // bound, stay triangles, and reference real vertices.
    try std.testing.expect(result.indices.len <= mesh.indices.len);
    try std.testing.expect(result.indices.len < mesh.indices.len / 2);
    try std.testing.expectEqual(@as(usize, 0), result.indices.len % 3);
    for (result.indices) |i| try std.testing.expect(i < mesh.vertices.len);
    try std.testing.expect(result.err <= 1e-2);
}

test simplifyWithAttributes {
    var failure: failure_.Failure = .{};
    const mesh = gridMesh(4);
    // One attribute (all equal), weight 1: must not prevent full collapse.
    var attribute_values: [mesh.vertices.len]f32 = @splat(0.5);
    var destination: [mesh.indices.len]u32 = undefined;
    const result = try simplifyWithAttributes([3]f32, &destination, &mesh.indices, &mesh.vertices, .{
        .values = &attribute_values,
        .stride = @sizeOf(f32),
        .weights = &.{1.0},
    }, null, 6, 1e-2, .{}, &failure);
    try std.testing.expect(result.indices.len < mesh.indices.len);
    try std.testing.expectEqual(@as(usize, 0), result.indices.len % 3);
}

test simplifyWithUpdate {
    var failure: failure_.Failure = .{};
    var mesh = gridMesh(4);
    const original_len = mesh.indices.len;
    const result = try simplifyWithUpdate([3]f32, &mesh.indices, &mesh.vertices, null, null, 6, 1e-2, .{}, &failure);
    try std.testing.expect(result.indices.len < original_len);
    try std.testing.expectEqual(@as(usize, 0), result.indices.len % 3);
}

test simplifySloppy {
    var failure: failure_.Failure = .{};
    const mesh = gridMesh(8);
    var destination: [mesh.indices.len]u32 = undefined;
    const result = try simplifySloppy([3]f32, &destination, &mesh.indices, &mesh.vertices, null, 12, 0.5, &failure);
    try std.testing.expect(result.indices.len <= mesh.indices.len);
    try std.testing.expectEqual(@as(usize, 0), result.indices.len % 3);
}

test simplifyPrune {
    var failure: failure_.Failure = .{};
    // A big quad and a tiny sliver triangle beside it: relative to the mesh
    // extents the quad is large and survives, the sliver is pruned.
    const vertices = [_][3]f32{
        .{ 0, 0, 0 },     .{ 100, 0, 0 },      .{ 0, 100, 0 },      .{ 100, 100, 0 },
        .{ 101, 101, 0 }, .{ 101.01, 101, 0 }, .{ 101, 101.01, 0 },
    };
    const indices = [_]u32{ 0, 1, 2, 1, 3, 2, 4, 5, 6 };
    var destination: [indices.len]u32 = undefined;
    const kept = try simplifyPrune([3]f32, &destination, &indices, &vertices, 1e-2, &failure);
    try std.testing.expectEqual(@as(usize, 6), kept.len);
    for (kept) |i| try std.testing.expect(i < 4);
}

test simplifyPoints {
    var failure: failure_.Failure = .{};
    var vertices: [64][3]f32 = undefined;
    for (&vertices, 0..) |*v, i| {
        v.* = .{ @floatFromInt(i % 4), @floatFromInt((i / 4) % 4), @floatFromInt(i / 16) };
    }
    var destination: [8]u32 = undefined;
    const kept = try simplifyPoints([3]f32, &destination, &vertices, null, 0, &failure);
    try std.testing.expectEqual(@as(usize, 8), kept.len);
    for (kept) |i| try std.testing.expect(i < vertices.len);
}

test scale {
    // The scale is the largest bounding-box axis extent (measured; a unit
    // cube reports 1, not the diagonal).
    const vertices = [_][3]f32{ .{ 0, 0, 0 }, .{ 2, 1, 1 } };
    try std.testing.expectApproxEqRel(@as(f32, 2.0), scale([3]f32, &vertices), 1e-6);
}

test "an index past the vertices is refused, naming its position" {
    var failure: failure_.Failure = .{};
    const storage = [_][3]f32{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 1, 0 } };
    var destination: [6]u32 = undefined;
    try std.testing.expectError(error.OutOfRange, simplify([3]f32, &destination, &.{ 0, 1, 2, 2, 1, 3 }, storage[0..3], 3, 0.01, .{}, &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .simplify, .reason = .index_out_of_range, .at = 5 }}, failure.frames());
}

test "attributes that do not hold what they say are refused, by both simplifiers" {
    const mesh = gridMesh(2);
    const count = mesh.vertices.len;
    var values: [count * 3]f32 = @splat(0.5);
    const Case = struct { len: usize, stride: usize, weights: []const f32, err: ?failure_.Error = null };
    const cases = [_]Case{
        .{ .len = count * 3 - 1, .stride = 12, .weights = &.{ 1, 0 } },
        .{ .len = count * 3 - 2, .stride = 12, .weights = &.{ 1, 0 }, .err = error.BufferTooSmall },
        .{ .len = 0, .stride = 0, .weights = &.{} },
        .{ .len = values.len, .stride = 4, .weights = &.{ 1, 1 }, .err = error.OutOfRange },
        .{ .len = values.len, .stride = 10, .weights = &.{ 1, 1 }, .err = error.OutOfRange },
        .{ .len = values.len, .stride = 260, .weights = &.{1}, .err = error.OutOfRange },
        .{ .len = values.len, .stride = 12, .weights = &.{ 1, -1 }, .err = error.OutOfRange },
        .{ .len = values.len, .stride = 12, .weights = &.{std.math.nan(f32)}, .err = error.OutOfRange },
        .{ .len = values.len, .stride = 132, .weights = &@as([33]f32, @splat(1)), .err = error.OutOfRange },
    };
    for (cases) |case| {
        var failure: failure_.Failure = .{};
        var destination: [mesh.indices.len]u32 = undefined;
        var changed = mesh;
        const kept = simplifyWithAttributes([3]f32, &destination, &mesh.indices, &mesh.vertices, .{ .values = values[0..case.len], .stride = case.stride, .weights = case.weights }, null, 6, 1e-2, .{}, &failure);
        const updated = simplifyWithUpdate([3]f32, &changed.indices, &changed.vertices, .{ .values = values[0..case.len], .stride = case.stride, .weights = case.weights }, null, 6, 1e-2, .{}, &failure);
        if (case.err) |want| {
            try std.testing.expectError(want, kept);
            try std.testing.expectError(want, updated);
        } else {
            _ = try kept;
            _ = try updated;
        }
    }
}

test "colors that do not hold what they say are refused" {
    var failure: failure_.Failure = .{};
    const vertices: [4][3]f32 = .{ .{ 0, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 1, 1, 1 } };
    const values: [16]f32 = @splat(0.5);
    var destination: [5]u32 = undefined;
    _ = try simplifyPoints([3]f32, destination[0..2], &vertices, .{ .values = values[0..15], .stride = 16 }, 1, &failure);
    try std.testing.expectError(error.BufferTooSmall, simplifyPoints([3]f32, destination[0..2], &vertices, .{ .values = values[0..14], .stride = 16 }, 1, &failure));
    for ([_]usize{ 0, 8, 14, 260 }) |stride| {
        failure = .{};
        try std.testing.expectError(error.OutOfRange, simplifyPoints([3]f32, destination[0..2], &vertices, .{ .values = &values, .stride = stride }, 1, &failure));
    }
    // More points than there are.
    failure = .{};
    try std.testing.expectError(error.OutOfRange, simplifyPoints([3]f32, &destination, &vertices, null, 0, &failure));
}

test "a target or an error bound outside its range is refused" {
    const mesh = gridMesh(2);
    const Case = struct { target: usize, err: f32 };
    for ([_]Case{ .{ .target = mesh.indices.len + 1, .err = 0 }, .{ .target = 6, .err = -0.1 }, .{ .target = 6, .err = std.math.nan(f32) } }) |bad| {
        var failure: failure_.Failure = .{};
        var destination: [mesh.indices.len]u32 = undefined;
        var changed = mesh;
        try std.testing.expectError(error.OutOfRange, simplify([3]f32, &destination, &mesh.indices, &mesh.vertices, bad.target, bad.err, .{}, &failure));
        try std.testing.expectError(error.OutOfRange, simplifyWithAttributes([3]f32, &destination, &mesh.indices, &mesh.vertices, null, null, bad.target, bad.err, .{}, &failure));
        try std.testing.expectError(error.OutOfRange, simplifyWithUpdate([3]f32, &changed.indices, &changed.vertices, null, null, bad.target, bad.err, .{}, &failure));
        try std.testing.expectError(error.OutOfRange, simplifySloppy([3]f32, &destination, &mesh.indices, &mesh.vertices, null, bad.target, bad.err, &failure));
        if (bad.target == 6) {
            failure = .{};
            try std.testing.expectError(error.OutOfRange, simplifyPrune([3]f32, &destination, &mesh.indices, &mesh.vertices, bad.err, &failure));
        }
    }
}

test "an option bit no option names is refused" {
    // Upstream's own switches: 29 writes to the vertices, 30 marks the
    // indices (simplifier.cpp).
    const mesh = gridMesh(2);
    for ([_]u5{ 29, 30, 31 }) |bit| {
        var failure: failure_.Failure = .{};
        var destination: [mesh.indices.len]u32 = undefined;
        var changed = mesh;
        const options: Options = @bitCast(@as(u32, 1) << bit); // safe: every bit pattern is a value of the mask
        try std.testing.expectError(error.OutOfRange, simplify([3]f32, &destination, &mesh.indices, &mesh.vertices, 6, 0, options, &failure));
        try std.testing.expectError(error.OutOfRange, simplifyWithAttributes([3]f32, &destination, &mesh.indices, &mesh.vertices, null, null, 6, 0, options, &failure));
        try std.testing.expectError(error.OutOfRange, simplifyWithUpdate([3]f32, &changed.indices, &changed.vertices, null, null, 6, 0, options, &failure));
    }
}
