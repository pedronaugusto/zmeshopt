//! What a refusal leaves on the caller's `Failure`: the call that refused
//! and why. Every call that can refuse takes a `*Failure` last, since the
//! error alone says neither which call refused nor, for a decoder, which of
//! header, length or end upstream refused.

const std = @import("std");
const aegis = @import("aegis");
const check = @import("check.zig");

/// The call a refusal names: upstream's entry point without `meshopt_`, in
/// snake case.
pub const Call = enum {
    analyze_coverage,
    analyze_overdraw,
    analyze_vertex_fetch,
    analyze_vertex_cache,
    build_meshlets,
    build_meshlets_bound,
    build_meshlets_flex,
    build_meshlets_scan,
    build_meshlets_spatial,
    compute_cluster_bounds,
    compute_meshlet_bounds,
    compute_position_exponent,
    compute_sphere_bounds,
    decode_filter_color,
    decode_filter_oct,
    decode_index_buffer,
    decode_index_sequence,
    decode_meshlet,
    decode_meshlet_raw,
    decode_vertex_buffer,
    encode_filter_color,
    encode_filter_exp,
    encode_filter_oct,
    encode_filter_quat,
    encode_index_buffer,
    encode_index_buffer_bound,
    encode_index_sequence,
    encode_index_sequence_bound,
    encode_meshlet,
    encode_meshlet_bound,
    encode_vertex_buffer,
    encode_vertex_buffer_bound,
    encode_vertex_buffer_level,
    extract_meshlet_indices,
    filter_index_buffer,
    filter_index_buffer_multi,
    generate_adjacency_index_buffer,
    generate_normals,
    generate_position_remap,
    generate_provoking_index_buffer,
    generate_shadow_index_buffer,
    generate_shadow_index_buffer_multi,
    generate_tangents,
    generate_tessellation_index_buffer,
    generate_vertex_remap,
    generate_vertex_remap_custom,
    generate_vertex_remap_multi,
    opacity_map_compact,
    opacity_map_entry_size,
    opacity_map_measure,
    opacity_map_rasterize,
    optimize_meshlet,
    optimize_meshlet_level,
    optimize_overdraw,
    optimize_vertex_cache,
    optimize_vertex_cache_fifo,
    optimize_vertex_cache_strip,
    optimize_vertex_fetch,
    optimize_vertex_fetch_remap,
    partition_clusters,
    partition_clusters_by_sharing,
    remap_index_buffer,
    remap_vertex_buffer,
    remesh,
    remesh_bound,
    simplify,
    simplify_points,
    simplify_prune,
    simplify_sloppy,
    simplify_with_attributes,
    simplify_with_update,
    spatial_cluster_points,
    spatial_sort_remap,
    spatial_sort_triangles,
    stripify,
    stripify_bound,
    unstripify,
    unstripify_bound,
};

/// Why the call refused. The last three are upstream's decoder results
/// (`indexcodec.cpp`, `vertexcodec.cpp`,
/// `meshletcodec.cpp`); the rest are refused before upstream runs.
pub const Reason = enum {
    not_triangles,
    buffer_too_small,
    length_mismatch,
    out_of_range,
    /// An output shares bytes with an input or another output.
    overlap,
    /// Upstream's -1: a header that is not this codec's, or a version newer
    /// than this decoder reads.
    header,
    /// Upstream's -2: the bytes end before the encoding does.
    truncated,
    /// Upstream's -3: the encoding does not end where the bytes do.
    mismatched_end,
    /// An index or an offset at or past the end of what it reaches; `at` is
    /// its position. Upstream reads or writes there and only asserts.
    index_out_of_range,
    /// A coordinate or a value that is not finite, or is past what upstream's
    /// arithmetic holds; `at` is its vertex, or its own position.
    value_out_of_range,
};

/// One refusal.
pub const Frame = struct {
    pub const aegis_public_frame = true;
    call: Call,
    reason: Reason,
    /// For `index_out_of_range` and `value_out_of_range`, the position of the
    /// first one; 0 for every other reason.
    at: u64 = 0,
};

/// What refused, oldest first. A call that refuses pushes one frame; four
/// are kept, and a fifth sets `truncated`.
pub const Failure = aegis.err.Context(Frame, 4);

/// Encoded bytes from outside the program, which every decoder takes.
pub const Encoded = aegis.input.Untrusted([]const u8);

/// Every refusal: the boundary's checks, and encoded bytes upstream would
/// not decode.
pub const Error = check.Error || error{
    /// Encoded bytes upstream refused to decode; the frame says why.
    Malformed,
};

/// `result`'s value, or its refusal with a frame naming `call` and the check.
pub fn held(failure: *Failure, call: Call, result: anytype) check.Error!@typeInfo(@TypeOf(result)).error_union.payload {
    return result catch |e| return refuse(failure, call, e);
}

/// A boundary refusal: a frame naming `call` and the check, and the error.
pub fn refuse(failure: *Failure, call: Call, e: check.Error) check.Error {
    failure.push(.{ .call = call, .reason = switch (e) {
        error.NotTriangles => .not_triangles,
        error.BufferTooSmall => .buffer_too_small,
        error.LengthMismatch => .length_mismatch,
        error.OutOfRange => .out_of_range,
        error.Overlap => .overlap,
    } });
    return e;
}

/// Refuses `indices` unless each is below `count`, with a frame naming
/// `call` and the first that is not.
pub fn bounded(failure: *Failure, call: Call, indices: anytype, count: usize) error{OutOfRange}!void {
    return refuseAt(failure, call, check.firstPast(indices, count) orelse return);
}

/// `bounded` for a remap table, whose unused entries (`~0`) map nowhere.
pub fn boundedRemap(failure: *Failure, call: Call, remap: []const u32, count: usize) error{OutOfRange}!void {
    return refuseAt(failure, call, check.firstRemapPast(remap, count) orelse return);
}

/// Refuses `vertices` unless upstream can compute with their positions, with
/// a frame naming `call` and the first vertex it cannot.
pub fn placed(failure: *Failure, call: Call, comptime V: type, vertices: []const V) check.Error!void {
    if (check.firstFar(V, vertices)) |at| return refuseValue(failure, call, at);
    return held(failure, call, check.spread(V, vertices));
}

/// `placed` where upstream divides by no extent.
pub fn placedEach(failure: *Failure, call: Call, comptime V: type, vertices: []const V) error{OutOfRange}!void {
    if (check.firstFar(V, vertices)) |at| return refuseValue(failure, call, at);
}

/// `placed` for the vertices `indices` name alone, each in `vertices`: for
/// the calls where upstream reads no other, many of which may share a mesh.
pub fn placedNamed(failure: *Failure, call: Call, comptime V: type, vertices: []const V, indices: []const u32) check.Error!void {
    if (try held(failure, call, check.firstFarNamed(V, vertices, indices))) |at| return refuseValue(failure, call, at);
}

/// `placedNamed` where upstream divides by the extent of the centroids of the
/// triangles `indices` make, a whole number of them.
pub fn placedTriangles(failure: *Failure, call: Call, comptime V: type, vertices: []const V, indices: []const u32) check.Error!void {
    if (try held(failure, call, check.firstFarOfTriangles(V, vertices, indices))) |at| return refuseValue(failure, call, at);
}

/// `placedNamed` where upstream divides by no extent.
pub fn placedAt(failure: *Failure, call: Call, comptime V: type, vertices: []const V, indices: []const u32) error{OutOfRange}!void {
    for (indices) |index| if (!check.near(check.position(V, &vertices[index]))) return refuseValue(failure, call, index);
}

/// Whether `call` may be given its first input's own memory as its first
/// output, from the same address: the calls where upstream copies the input
/// first, or has read each element before it writes there. Nothing else may
/// share bytes with an output of any call. A call that writes no caller's slice
/// is here as well, so that a new one has to be read for this too.
pub fn inPlace(call: Call) bool {
    return switch (call) {
        // It copies the input when the two are at one address.
        .optimize_overdraw,
        .optimize_vertex_cache,
        .optimize_vertex_cache_fifo,
        .optimize_vertex_cache_strip,
        .optimize_vertex_fetch,
        .remap_vertex_buffer,
        .spatial_sort_triangles,
        // It writes each element, or triangle, after it read it.
        .filter_index_buffer,
        .filter_index_buffer_multi,
        .generate_provoking_index_buffer,
        .generate_shadow_index_buffer,
        .generate_shadow_index_buffer_multi,
        .remap_index_buffer,
        // It works on the indices in its destination, from a copy or not.
        .simplify,
        .simplify_prune,
        .simplify_sloppy,
        .simplify_with_attributes,
        => true,
        // It fills the output, or writes ahead, while it reads the input.
        .build_meshlets,
        .build_meshlets_flex,
        .build_meshlets_scan,
        .build_meshlets_spatial,
        .decode_index_buffer,
        .decode_index_sequence,
        .decode_meshlet,
        .decode_meshlet_raw,
        .decode_vertex_buffer,
        .encode_filter_color,
        .encode_filter_exp,
        .encode_filter_oct,
        .encode_filter_quat,
        .encode_index_buffer,
        .encode_index_sequence,
        .encode_meshlet,
        .encode_vertex_buffer,
        .encode_vertex_buffer_level,
        .extract_meshlet_indices,
        .generate_adjacency_index_buffer,
        .generate_normals,
        .generate_position_remap,
        .generate_tangents,
        .generate_tessellation_index_buffer,
        .generate_vertex_remap,
        .generate_vertex_remap_custom,
        .generate_vertex_remap_multi,
        .opacity_map_measure,
        .opacity_map_rasterize,
        .optimize_vertex_fetch_remap,
        .partition_clusters,
        .partition_clusters_by_sharing,
        .remesh,
        .simplify_points,
        .spatial_cluster_points,
        .spatial_sort_remap,
        .stripify,
        .unstripify,
        // Every slice is an output of its own.
        .decode_filter_color,
        .decode_filter_oct,
        .opacity_map_compact,
        .optimize_meshlet,
        .optimize_meshlet_level,
        .simplify_with_update,
        // It writes nothing.
        .analyze_coverage,
        .analyze_overdraw,
        .analyze_vertex_cache,
        .analyze_vertex_fetch,
        .build_meshlets_bound,
        .compute_cluster_bounds,
        .compute_meshlet_bounds,
        .compute_position_exponent,
        .compute_sphere_bounds,
        .encode_index_buffer_bound,
        .encode_index_sequence_bound,
        .encode_meshlet_bound,
        .encode_vertex_buffer_bound,
        .opacity_map_entry_size,
        .remesh_bound,
        .stripify_bound,
        .unstripify_bound,
        => false,
    };
}

/// The bytes of one slice.
const Span = struct {
    from: usize,
    to: usize,

    fn of(bytes: []const u8) Span {
        return .{ .from = @intFromPtr(bytes.ptr), .to = @intFromPtr(bytes.ptr) + bytes.len };
    }

    fn meets(a: Span, b: Span) bool {
        return a.from < b.to and b.from < a.to and a.from < a.to and b.from < b.to;
    }
};

/// The spans of a tuple's slices: each may be optional, a pointer to one
/// value, or a slice of `remap.Stream`, whose own `bytes` count.
const Spans = struct {
    all: [32]Span = undefined,
    len: usize = 0,

    fn of(slices: anytype) Spans {
        var spans: Spans = .{};
        inline for (slices) |slice| spans.add(slice);
        return spans;
    }

    fn add(spans: *Spans, given: anytype) void {
        const slice = if (@typeInfo(@TypeOf(given)) == .optional) given orelse return spans.push(.{ .from = 0, .to = 0 }) else given;
        const pointer = @typeInfo(@TypeOf(slice)).pointer;
        if (pointer.size == .one) return spans.push(.of(std.mem.asBytes(slice)));
        if (@typeInfo(pointer.child) == .@"struct" and @hasField(pointer.child, "bytes") and @hasField(pointer.child, "stride")) {
            for (slice[0..@min(slice.len, 16)]) |stream| spans.push(.of(stream.bytes));
        } else spans.push(.of(std.mem.sliceAsBytes(slice)));
    }

    fn push(spans: *Spans, span: Span) void {
        spans.all[spans.len] = span;
        spans.len += 1;
    }
};

/// Refuses an output that shares bytes with an input or another output, but
/// for the one pair `inPlace` allows `call`. Upstream reads and writes as if
/// each were memory of its own: where they meet it can read an index it has
/// just written and go wherever that says.
pub fn apart(failure: *Failure, call: Call, outputs: anytype, inputs: anytype) error{Overlap}!void {
    const written: Spans = .of(outputs);
    const read: Spans = .of(inputs);
    for (written.all[0..written.len], 0..) |output, i| {
        for (written.all[i + 1 .. written.len]) |other| if (output.meets(other)) return overlapped(failure, call);
        for (read.all[0..read.len], 0..) |input, j| {
            if (!output.meets(input)) continue;
            if (i == 0 and j == 0 and output.from == input.from and inPlace(call)) continue;
            return overlapped(failure, call);
        }
    }
}

fn overlapped(failure: *Failure, call: Call) error{Overlap} {
    failure.push(.{ .call = call, .reason = .overlap });
    return error.Overlap;
}

/// The refusal of the value at `at`.
pub fn refuseValue(failure: *Failure, call: Call, at: usize) error{OutOfRange} {
    failure.push(.{ .call = call, .reason = .value_out_of_range, .at = at });
    return error.OutOfRange;
}

/// The refusal of the index or the offset at `at`.
pub fn refuseAt(failure: *Failure, call: Call, at: usize) error{OutOfRange} {
    failure.push(.{ .call = call, .reason = .index_out_of_range, .at = at });
    return error.OutOfRange;
}

/// Nothing for upstream's 0; otherwise a frame naming `call` and the code,
/// and `error.Malformed`.
pub fn decoded(failure: *Failure, call: Call, result: c_int) error{Malformed}!void {
    const reason: Reason = switch (result) {
        0 => return,
        -1 => .header,
        -2 => .truncated,
        -3 => .mismatched_end,
        else => aegis.assert.never("upstream's decoders return 0, -1, -2 or -3"),
    };
    failure.push(.{ .call = call, .reason = reason });
    return error.Malformed;
}

test decoded {
    var failure: Failure = .{};
    try decoded(&failure, .decode_vertex_buffer, 0);
    try std.testing.expectEqual(@as(usize, 0), failure.frames().len);
    try std.testing.expectError(error.Malformed, decoded(&failure, .decode_vertex_buffer, -2));
    try std.testing.expectEqual(Frame{ .call = .decode_vertex_buffer, .reason = .truncated }, failure.frames()[0]);
}

test held {
    var failure: Failure = .{};
    try std.testing.expectError(error.NotTriangles, held(&failure, .decode_index_buffer, check.triangles(4)));
    try std.testing.expectEqual(Frame{ .call = .decode_index_buffer, .reason = .not_triangles }, failure.frames()[0]);
}

/// `generateVertexRemap` -> `generate_vertex_remap`, as `Call` spells it.
fn callName(fn_name: []const u8, buf: []u8) []const u8 {
    var len: usize = 0;
    for (fn_name) |ch| {
        if (std.ascii.isUpper(ch)) {
            buf[len] = '_';
            len += 1;
        }
        buf[len] = std.ascii.toLower(ch);
        len += 1;
    }
    return buf[0..len];
}

/// Every module that refuses, read as it is compiled.
const sources = [_][]const u8{
    @embedFile("analyze.zig"),        @embedFile("cache.zig"),          @embedFile("clusterize.zig"),
    @embedFile("decode_filters.zig"), @embedFile("encode_filters.zig"), @embedFile("index_codec.zig"),
    @embedFile("memory.zig"),         @embedFile("meshlet_codec.zig"),  @embedFile("opacity.zig"),
    @embedFile("partition.zig"),      @embedFile("quantize.zig"),       @embedFile("remap.zig"),
    @embedFile("simplify.zig"),       @embedFile("spatial.zig"),        @embedFile("stripify.zig"),
    @embedFile("tangents.zig"),       @embedFile("vertex_codec.zig"),   @embedFile("zmeshopt.zig"),
    @embedFile("normals.zig"),        @embedFile("remesh.zig"),
};

test "every frame a call pushes names that call" {
    // Inside `pub fn x`, every function that pushes must name `.x` as
    // `Call` spells it, so a frame can never name a call other than the one
    // that refused. The compiler proves the name exists.
    var checked: usize = 0;
    for (sources) |source| {
        var function: []const u8 = "";
        var lines = std.mem.splitScalar(u8, source, '\n');
        while (lines.next()) |line| {
            if (std.mem.startsWith(u8, line, "pub fn ") or std.mem.startsWith(u8, line, "fn ")) {
                const name = line[std.mem.findScalar(u8, line, ' ').? + 1 ..];
                function = if (std.mem.startsWith(u8, line, "pub fn ")) name["fn ".len..std.mem.findScalar(u8, name, '(').?] else "";
            }
            inline for (.{ "apart", "held", "refuse", "refuseAt", "refuseValue", "decoded", "bounded", "boundedRemap", "placed", "placedEach", "placedNamed", "placedTriangles", "placedAt" }) |pusher| {
                const marker = "failure_." ++ pusher ++ "(failure, .";
                var rest: []const u8 = line;
                while (std.mem.find(u8, rest, marker)) |at| {
                    rest = rest[at + marker.len ..];
                    const named = rest[0..std.mem.findScalar(u8, rest, ',').?];
                    // A private helper pushes no frame; its public caller does.
                    try std.testing.expect(function.len != 0);
                    var buf: [64]u8 = undefined;
                    try std.testing.expectEqualStrings(callName(function, &buf), named);
                    checked += 1;
                }
            }
        }
    }
    try std.testing.expect(checked > 100);
}

test "every call that writes says so of each slice it takes" {
    // A public function with a `*Failure` that may write a caller's memory and
    // is given more of it passes `apart` all of it by name, what it may write
    // as an output and the rest as inputs.
    var checked: usize = 0;
    for (sources) |source| {
        var rest: []const u8 = source;
        while (std.mem.find(u8, rest, "\npub fn ")) |at| {
            rest = rest[at + "\npub fn ".len ..];
            const line = rest[0..std.mem.findScalar(u8, rest, '\n').?];
            const body = rest[0..std.mem.find(u8, rest, "\n}").?];
            const open = std.mem.findScalar(u8, line, '(').?;
            if (std.mem.find(u8, line, "failure: *failure_.Failure") == null) continue;
            errdefer std.debug.print("{s}\n", .{line[0..open]});
            checked += @intFromBool(try namesItsMemory(line[open + 1 ..], body));
        }
    }
    try std.testing.expect(checked >= 59);
}

/// Whether a function of these parameters has to call `apart`, once it is seen
/// that the call in `body` names each of them where it belongs.
fn namesItsMemory(line: []const u8, body: []const u8) !bool {
    var given_count: usize = 0;
    var writes = false;
    var parameters = std.mem.splitSequence(u8, line, ", ");
    while (parameters.next()) |parameter| {
        const given = Memory.of(parameter) orelse continue;
        given_count += 1;
        writes = writes or given.written;
    }
    if (!writes or given_count < 2) return false;
    const marker = "failure_.apart(failure, .";
    const named = body[(std.mem.find(u8, body, marker) orelse return error.WritesUnnamed) + marker.len ..];
    const lists = named[0..std.mem.find(u8, named, ");\n").?];
    const between = std.mem.find(u8, lists, "}, .{") orelse return error.WritesUnnamed;
    parameters.reset();
    while (parameters.next()) |parameter| {
        const given = Memory.of(parameter) orelse continue;
        const outputs = hasWord(lists[0..between], given.name);
        const inputs = hasWord(lists[between..], given.name);
        if (!outputs and !inputs) return error.SliceUnnamed;
        if (given.written and !outputs) return error.OutputNamedAsInput;
        if (!given.written and outputs) return error.InputNamedAsOutput;
    }
    return true;
}

/// A parameter that points at a caller's memory.
const Memory = struct {
    name: []const u8,
    written: bool,

    fn of(parameter: []const u8) ?Memory {
        const colon = std.mem.find(u8, parameter, ": ") orelse return null;
        const name = parameter[0..colon];
        var kind = parameter[colon + 2 ..];
        if (std.mem.startsWith(u8, kind, "failure_.Encoded")) return .{ .name = "bytes", .written = false };
        if (std.mem.startsWith(u8, kind, "?")) kind = kind[1..];
        if (std.mem.startsWith(u8, kind, "MutableAttributes")) return .{ .name = name, .written = true };
        inline for (.{ "Attributes", "Colors", "AlphaTexture" }) |holder| {
            if (std.mem.startsWith(u8, kind, holder)) return .{ .name = name, .written = false };
        }
        // Neither is the call's to write to: the frames, and what a callback
        // is handed back.
        if (std.mem.startsWith(u8, kind, "*failure_.Failure") or std.mem.startsWith(u8, kind, "*anyopaque")) return null;
        const pointer = inline for (.{ "[]", "[*]", "*" }) |start| {
            if (std.mem.startsWith(u8, kind, start)) break kind[start.len..];
        } else return null;
        return .{ .name = name, .written = !std.mem.startsWith(u8, pointer, "const ") };
    }
};

/// Whether `text` has `word`, not as a part of a longer name.
fn hasWord(text: []const u8, word: []const u8) bool {
    var from: usize = 0;
    while (std.mem.findPos(u8, text, from, word)) |at| {
        from = at + word.len;
        const starts = at == 0 or !isNamed(text[at - 1]);
        if (starts and (from == text.len or !isNamed(text[from]))) return true;
    }
    return false;
}

fn isNamed(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

test namesItsMemory {
    const call = "x\n    try failure_.apart(failure, .f, .{ meshlet_vertices, out }, .{ indices, a.data });\n";
    try std.testing.expect(try namesItsMemory("meshlet_vertices: []u32, out: ?[]u8, indices: []const u32, a: AlphaTexture, failure: *failure_.Failure) !void {", call));
    // One slice, or none to write, asks for no call.
    try std.testing.expect(!try namesItsMemory("out: []u8, count: usize) !void {", "x"));
    try std.testing.expect(!try namesItsMemory("a: []const u8, b: ?[]const u8) !void {", "x"));
    // A longer name is not this one's.
    try std.testing.expectError(error.SliceUnnamed, namesItsMemory("out: []u8, vertices: []const u32) !void {", call));
    // Each form a parameter may write by.
    inline for (.{ "?[]u32", "*u32", "*[4]u32", "[*]u32", "?*u32", "[]align(4) u8", "MutableAttributes" }) |form| {
        try std.testing.expectError(error.OutputNamedAsInput, namesItsMemory("out: []u8, indices: " ++ form ++ ") !void {", call));
    }
    try std.testing.expectError(error.InputNamedAsOutput, namesItsMemory("indices: []const u32, out: []const u8, meshlet_vertices: []u32) !void {", call));
    try std.testing.expectError(error.WritesUnnamed, namesItsMemory("out: []u8, indices: []const u32) !void {", "x"));
}

test apart {
    var words: [8]u32 = undefined;
    var failure: Failure = .{};
    const whole: []u32 = &words;
    const input: []const u32 = words[0..4];
    // In place from the same address, for a call that works so and for none
    // other, and never from an address beside it.
    try apart(&failure, .optimize_vertex_cache, .{whole[0..4]}, .{input});
    try apart(&failure, .optimize_vertex_cache, .{whole}, .{input});
    try std.testing.expectError(error.Overlap, apart(&failure, .generate_vertex_remap, .{whole[0..4]}, .{input}));
    try std.testing.expectEqual(Frame{ .call = .generate_vertex_remap, .reason = .overlap }, failure.frames()[0]);
    try std.testing.expectError(error.Overlap, apart(&failure, .optimize_vertex_cache, .{whole[1..5]}, .{input}));
    // The first output and the first input alone, and outputs never.
    try std.testing.expectError(error.Overlap, apart(&failure, .simplify, .{whole[0..4]}, .{ words[4..], input }));
    failure.reset();
    try std.testing.expectError(error.Overlap, apart(&failure, .optimize_meshlet, .{ whole[0..4], std.mem.sliceAsBytes(whole)[15..20] }, .{}));
    // Side by side, of no length and absent they share nothing.
    try apart(&failure, .generate_vertex_remap, .{whole[4..]}, .{ input, @as(?[]const u32, null) });
    try apart(&failure, .generate_vertex_remap, .{whole[2..2]}, .{input});
}

test "no module refuses without a frame" {
    // A refusal is made by `held`, `refuse`, `refuseAt`, `refuseValue` or
    // `decoded`, which push the frame; only `check.zig`'s checks return the bare error they wrap. One
    // returned any other way would reach the caller with nothing on its
    // `Failure`.
    inline for (@typeInfo(Error).error_set.error_names.?) |error_name| {
        inline for (.{ "return ", "catch ", "orelse " }) |verb| {
            inline for (.{ "error.", "Error." }) |spelling| {
                for (sources) |source| {
                    try std.testing.expect(std.mem.find(u8, source, verb ++ spelling ++ error_name) == null);
                }
            }
        }
    }
    for (sources) |source| {
        // A module never makes a `Failure` of its own outside a test, since
        // no caller would see its frames.
        var in_test = false;
        var lines = std.mem.splitScalar(u8, source, '\n');
        while (lines.next()) |line| {
            if (std.mem.startsWith(u8, line, "test ")) in_test = true;
            if (std.mem.startsWith(u8, line, "fn ") or std.mem.startsWith(u8, line, "pub fn ")) in_test = false;
            if (std.mem.find(u8, line, "Failure = .{}") != null) try std.testing.expect(in_test);
        }
    }
}

test bounded {
    var failure: Failure = .{};
    try bounded(&failure, .optimize_vertex_cache, @as([]const u32, &.{ 0, 1, 2 }), 3);
    try std.testing.expectError(error.OutOfRange, bounded(&failure, .optimize_vertex_cache, @as([]const u32, &.{ 0, 1, 2, 2, 1, 3 }), 3));
    try std.testing.expectEqualSlices(Frame, &.{.{ .call = .optimize_vertex_cache, .reason = .index_out_of_range, .at = 5 }}, failure.frames());
}
