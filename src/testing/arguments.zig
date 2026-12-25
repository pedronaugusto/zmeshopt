//! Every public function, called with arguments no caller promised anything
//! about. A call answers or refuses with one frame, writes only the slices it
//! was given and reads only what they hold: each slice ends at a page no
//! access may touch and begins after guard bytes. Upstream's asserts are on
//! in Debug and ReleaseSafe, so a precondition a wrapper lets through ends
//! the run there; the release arm runs the same calls with them compiled out.
const std = @import("std");
const shakedown = @import("shakedown");
const zmeshopt = @import("../zmeshopt.zig");
const failure_ = @import("../failure.zig");
const gen = shakedown.gen;

const P = [3]f32;
const Uv = [2]f32;

/// The most bytes one slice holds.
const region_bytes = 128 << 10;
/// Bytes before each slice that no call may write.
const guard_bytes = 64;
const guard_byte: u8 = 0xa5;

/// A run of pages with one no access may touch at its end.
const Region = struct {
    pages: []align(std.heap.page_size_min) u8,

    fn init() !Region {
        const page = std.heap.pageSize();
        const pages = try std.heap.page_allocator.alignedAlloc(u8, .fromByteUnits(std.heap.page_size_min), region_bytes + page);
        try std.process.protectMemory(@alignCast(pages[region_bytes..]), .{}); // safe: region_bytes is a whole number of pages of every size in use
        return .{ .pages = pages };
    }

    fn deinit(region: Region) void {
        std.process.protectMemory(@alignCast(region.pages[region_bytes..]), .{ .read = true, .write = true }) catch |e| std.debug.panic("the guard page stays shut: {t}", .{e}); // safe: as in `init`
        std.heap.page_allocator.free(region.pages);
    }
};

const Regions = struct {
    all: [10]Region,

    fn init() !Regions {
        var regions: Regions = undefined;
        for (&regions.all, 0..) |*region, i| {
            errdefer for (regions.all[0..i]) |made| made.deinit();
            region.* = try .init();
        }
        return regions;
    }

    fn deinit(regions: *const Regions) void {
        for (regions.all) |region| region.deinit();
    }
};

/// One call's arguments: a mesh of `index_count` corners over
/// `vertex_count` vertices, and slices of about the length each parameter
/// takes for it.
const Draw = struct {
    s: *shakedown.Source,
    regions: *const Regions,
    used: usize = 0,
    slices: [10]struct { region: usize, from: usize, to: usize, writes: bool = false } = undefined,
    /// Whether a slice yet to be taken lies over an earlier one.
    sharing: bool,
    /// Whether the call may be given its first input's memory as its first
    /// output.
    in_place: bool = false,
    failure: zmeshopt.Failure = .{},
    /// Whether any argument of this call may be wrong. Half the calls have
    /// none, so that every function is also seen to answer.
    wild: bool,
    index_count: usize,
    vertex_count: usize,

    fn init(s: *shakedown.Source, regions: *const Regions) Draw {
        const triangles = switch (gen.weighted(s, &.{ 6, 1, 1 })) {
            0 => gen.intRange(s, usize, 0, 6),
            1 => gen.intRange(s, usize, 254, 258),
            else => gen.intRange(s, usize, 510, 514),
        };
        const vertex_count = switch (gen.weighted(s, &.{ 6, 1 })) {
            0 => gen.intRange(s, usize, 1, 9),
            else => gen.intRange(s, usize, 254, 258),
        };
        const wild = gen.boolean(s);
        return .{ .s = s, .regions = regions, .wild = wild, .sharing = wild and gen.weighted(s, &.{ 3, 1 }) == 1, .index_count = triangles * 3, .vertex_count = vertex_count };
    }

    /// Whether this one argument is wrong.
    fn odd(d: *Draw) bool {
        return d.wild and gen.weighted(d.s, &.{ 3, 1 }) == 1;
    }

    /// `n`, or a count beside it or beside a limit.
    fn near(d: *Draw, n: usize) usize {
        if (!d.odd()) return n;
        return switch (gen.weighted(d.s, &.{ 2, 2, 1, 1 })) {
            0 => n + 1,
            1 => n -| 1,
            2 => 0,
            else => gen.intRange(d.s, usize, 0, 600),
        };
    }

    /// A slice of `n` elements that ends at the closed page, filled with
    /// the guard byte, or one over an earlier slice: at its start or some
    /// elements into it, with what it holds.
    fn take(d: *Draw, comptime T: type, comptime alignment: usize, n: usize) []align(alignment) T {
        if (d.sharing and d.used > 0 and gen.weighted(d.s, &.{ 1, 2 }) == 1) {
            d.sharing = false;
            const under = d.slices[gen.intRange(d.s, usize, 0, d.used - 1)];
            const into = @sizeOf(T) * gen.oneOf(d.s, usize, &.{ 0, 0, 1, 3, 4 });
            const count: usize = @min(n, (region_bytes - guard_bytes) / @sizeOf(T));
            // Where that leaves too few elements, from as far before the end
            // as they take, which is over the earlier slice as well.
            const from = @min(std.mem.alignForward(usize, under.from + into, @max(alignment, 4)), std.mem.alignBackward(usize, region_bytes - count * @sizeOf(T), alignment));
            const region = d.regions.all[under.region];
            if (from < under.from) @memset(region.pages[from - guard_bytes .. under.from], guard_byte);
            d.slices[d.used] = .{ .region = under.region, .from = from, .to = from + count * @sizeOf(T) };
            d.used += 1;
            return @as([*]align(alignment) T, @ptrCast(@alignCast(region.pages.ptr + from)))[0..count]; // safe: `from` is aligned, and `count` elements end inside the region
        }
        const region = d.regions.all[d.used];
        const count: usize = @min(n, (region_bytes - guard_bytes) / @sizeOf(T));
        const from = std.mem.alignBackward(usize, region_bytes - count * @sizeOf(T), alignment);
        const to = from + count * @sizeOf(T);
        @memset(region.pages[from - guard_bytes .. region_bytes], guard_byte);
        d.slices[d.used] = .{ .region = d.used, .from = from, .to = to };
        d.used += 1;
        return @as([*]align(alignment) T, @ptrCast(@alignCast(region.pages.ptr + from)))[0..count]; // safe: `from` is aligned, and `count` elements end inside the region
    }

    /// Somewhere to write about `n` elements.
    fn out(d: *Draw, comptime T: type, n: usize) []T {
        return d.written(d.take(T, @alignOf(T), d.near(n)));
    }

    /// `slice`, which the call writes to.
    fn written(d: *Draw, slice: anytype) @TypeOf(slice) {
        // The last taken there: one it lies over is not written for that.
        var i = d.used;
        while (i > 0) {
            i -= 1;
            const taken = &d.slices[i];
            if (@intFromPtr(d.regions.all[taken.region].pages.ptr) + taken.from != @intFromPtr(slice.ptr)) continue;
            taken.writes = true;
            break;
        }
        return slice;
    }

    /// `n` indices below `count`.
    fn below(d: *Draw, comptime T: type, n: usize, count: usize) []T {
        const slice = d.take(T, @alignOf(T), n);
        const top: usize = @min(count -| 1, std.math.maxInt(T));
        for (slice, 0..) |*index, i| index.* = if (i < 32) @intCast(gen.intRange(d.s, usize, 0, top)) else @intCast((i * 7) % (top + 1));
        if (slice.len > 0 and d.odd()) slice[gen.intRange(d.s, usize, 0, slice.len - 1)] = gen.oneOf(d.s, T, &.{ @truncate(count), @truncate(count + 1), std.math.maxInt(T) });
        return slice;
    }

    /// The mesh's indices, or more different ones than a meshlet holds.
    fn indices(d: *Draw) []u32 {
        return d.below(u32, d.near(d.index_count), d.vertex_count);
    }

    fn maybeIndices(d: *Draw) ?[]u32 {
        return if (gen.boolean(d.s)) d.indices() else null;
    }

    /// Floats of a small lattice, now and then as large or as small as one may
    /// be, or with one of them what no lattice has.
    fn points(d: *Draw, comptime T: type, n: usize) []T {
        const slice = d.take(T, @alignOf(T), n);
        const values: [*]f32 = @ptrCast(slice.ptr); // safe: every T here is an array of floats
        const count = slice.len * (@sizeOf(T) / @sizeOf(f32));
        const scale: f32 = if (d.odd()) gen.oneOf(d.s, f32, &.{ 1e18 / 3.0, 1e17, 1e10, 1e-20, 1e-30, 1e-37 }) else 1;
        for (values[0..count], 0..) |*value, i| value.* = scale * @as(f32, @floatFromInt(if (i < 48) gen.intRange(d.s, u8, 0, 3) else (i * 5 + i / 7) % 11));
        if (count > 0 and d.odd()) values[gen.intRange(d.s, usize, 0, count - 1)] = d.wildFloat();
        return slice;
    }

    fn vertices(d: *Draw) []P {
        return d.points(P, d.near(d.vertex_count));
    }

    fn wildFloat(d: *Draw) f32 {
        return gen.oneOf(d.s, f32, &.{ -1, -0.0, 1e18, -1e18, 1e30, -1e30, std.math.floatMax(f32), std.math.inf(f32), -std.math.inf(f32), std.math.nan(f32), 1e-40 });
    }

    /// A float in 0 to 1.
    fn unit(d: *Draw) f32 {
        if (d.odd()) return d.wildFloat();
        return gen.oneOf(d.s, f32, &.{ 0, 0.01, 0.25, 0.5, 1 });
    }

    fn integer(d: *Draw, comptime T: type, min: T, max: T) T {
        if (d.odd()) return gen.oneOf(d.s, T, &.{ 0, std.math.minInt(T), std.math.maxInt(T), min -| 1, max +| 1 });
        return gen.intRange(d.s, T, min, max);
    }

    /// Any bits of an options mask, those no option names among the wrong
    /// ones.
    fn mask(d: *Draw, comptime T: type) T {
        const Bits = @typeInfo(T).@"struct".backing_integer.?;
        var options: T = @bitCast(gen.int(d.s, Bits)); // safe: every bit pattern is a value of a mask of bools and an integer
        if (!d.odd()) options._padding = 0;
        return options;
    }

    fn bytes(d: *Draw, n: usize) []u8 {
        const slice = d.take(u8, 1, n);
        for (slice, 0..) |*byte, i| byte.* = if (i < 64) gen.int(d.s, u8) else @truncate(i *% 37);
        return slice;
    }

    fn streams(d: *Draw, storage: *[3]zmeshopt.Stream, count: usize) []const zmeshopt.Stream {
        const used = storage[0 .. d.integer(usize, 1, 3) % 4];
        for (used) |*stream| {
            const size = d.integer(usize, 1, 12);
            const stride = if (d.odd()) size -| 1 else size +| gen.oneOf(d.s, usize, &.{ 0, 4 });
            stream.* = .{ .bytes = d.bytes(d.near(@min(stride, 16) * (count -| 1) + @min(size, 16))), .size = size, .stride = stride };
        }
        return used;
    }

    fn locks(d: *Draw) ?[]const zmeshopt.SimplifyVertexFlags {
        if (gen.boolean(d.s)) return null;
        const slice = d.take(zmeshopt.SimplifyVertexFlags, 1, d.near(d.vertex_count));
        for (slice) |*flags| flags.* = .{ .lock = gen.boolean(d.s), .protect = gen.boolean(d.s), .priority = gen.boolean(d.s) };
        return slice;
    }

    /// What a call gave: an answer and no frame, or an error and one, and
    /// no byte outside its slices changed.
    fn ends(d: *Draw, result: anytype) !void {
        const Result = @TypeOf(result);
        if (@typeInfo(Result) == .error_union) {
            const frames: usize = if (result) |_| 0 else |_| 1;
            try std.testing.expectEqual(frames, d.failure.frames().len);
        }
        for (d.slices[0..d.used], 0..) |slice, i| {
            // One region for a slice and what lies over it.
            if (slice.region != i) continue;
            var from = slice.from;
            var to = slice.to;
            for (d.slices[i..d.used]) |over| if (over.region == i) {
                from = @min(from, over.from);
                to = @max(to, over.to);
            };
            const region = d.regions.all[i];
            for (region.pages[from - guard_bytes .. from]) |byte| try std.testing.expectEqual(guard_byte, byte);
            for (region.pages[to..region_bytes]) |byte| try std.testing.expectEqual(guard_byte, byte);
        }
        const answered = if (@typeInfo(Result) == .error_union) if (result) |_| true else |_| false else true;
        if (answered) try d.wroteApart();
    }

    /// No slice the call wrote shares bytes with another, but for its first
    /// output at the address of its first input where the call works in place.
    /// Such a call draws its first input before the rest, and its first output
    /// before its other ones.
    fn wroteApart(d: *Draw) !void {
        const slices = d.slices[0..d.used];
        const first_output = for (slices, 0..) |slice, i| {
            if (slice.writes) break i;
        } else 0;
        for (slices, 0..) |a, i| for (slices[i + 1 ..], i + 1..) |b, j| {
            const meet = a.region == b.region and a.from < b.to and b.from < a.to and a.from < a.to and b.from < b.to;
            if (!meet or !(a.writes or b.writes)) continue;
            if (d.in_place and i == 0 and j == first_output and a.from == b.from) continue;
            return error.AnsweredOverItsInput;
        };
    }

    /// `result`, held to its contract, or null when the call refused.
    fn answer(d: *Draw, result: anytype) !?@typeInfo(@TypeOf(result)).error_union.payload {
        try d.ends(result);
        return result catch null;
    }
};

/// Whether two vertices are one: any two, as a caller's callback may say.
fn sameParity(_: ?*anyopaque, a: u32, b: u32) callconv(.c) c_int {
    return @intFromBool(a % 2 == b % 2);
}

/// One function each, under its public name.
const calls = struct {
    pub fn generateVertexRemap(d: *Draw) !void {
        const vertices = d.vertices();
        try d.ends(zmeshopt.generateVertexRemap(P, d.out(u32, vertices.len), d.maybeIndices(), vertices, &d.failure));
    }

    pub fn generateVertexRemapMulti(d: *Draw) !void {
        var storage: [3]zmeshopt.Stream = undefined;
        const destination = d.take(u32, 4, d.vertex_count);
        try d.ends(zmeshopt.generateVertexRemapMulti(destination, d.maybeIndices(), d.streams(&storage, destination.len), &d.failure));
    }

    pub fn generateVertexRemapCustom(d: *Draw) !void {
        const vertices = d.vertices();
        try d.ends(zmeshopt.generateVertexRemapCustom(P, d.out(u32, vertices.len), d.maybeIndices(), vertices, if (gen.boolean(d.s)) sameParity else null, null, &d.failure));
    }

    pub fn remapVertexBuffer(d: *Draw) !void {
        const vertices = d.vertices();
        const unique = gen.intRange(d.s, usize, 1, 9);
        const remap = d.below(u32, d.near(vertices.len), unique);
        try d.ends(zmeshopt.remapVertexBuffer(P, d.out(P, unique), vertices, remap, &d.failure));
    }

    pub fn remapIndexBuffer(d: *Draw) !void {
        const indices = d.maybeIndices();
        const remap = d.below(u32, d.near(d.vertex_count), d.vertex_count);
        try d.ends(zmeshopt.remapIndexBuffer(d.out(u32, if (indices) |ix| ix.len else remap.len), indices, remap, &d.failure));
    }

    pub fn filterIndexBuffer(d: *Draw) !void {
        const indices = d.indices();
        try d.ends(zmeshopt.filterIndexBuffer(P, d.out(u32, indices.len), indices, d.vertices(), d.integer(usize, 1, 12), &d.failure));
    }

    pub fn filterIndexBufferMulti(d: *Draw) !void {
        var storage: [3]zmeshopt.Stream = undefined;
        const indices = d.indices();
        try d.ends(zmeshopt.filterIndexBufferMulti(d.out(u32, indices.len), indices, d.vertex_count, d.streams(&storage, d.vertex_count), &d.failure));
    }

    pub fn generateShadowIndexBuffer(d: *Draw) !void {
        const indices = d.indices();
        try d.ends(zmeshopt.generateShadowIndexBuffer(P, d.out(u32, indices.len), indices, d.vertices(), d.integer(usize, 1, 12), &d.failure));
    }

    pub fn generateShadowIndexBufferMulti(d: *Draw) !void {
        var storage: [3]zmeshopt.Stream = undefined;
        const indices = d.indices();
        try d.ends(zmeshopt.generateShadowIndexBufferMulti(d.out(u32, indices.len), indices, d.vertex_count, d.streams(&storage, d.vertex_count), &d.failure));
    }

    pub fn generatePositionRemap(d: *Draw) !void {
        const vertices = d.vertices();
        try d.ends(zmeshopt.generatePositionRemap(P, d.out(u32, vertices.len), vertices, &d.failure));
    }

    pub fn generateAdjacencyIndexBuffer(d: *Draw) !void {
        const indices = d.indices();
        try d.ends(zmeshopt.generateAdjacencyIndexBuffer(P, d.out(u32, indices.len * 2), indices, d.vertices(), &d.failure));
    }

    pub fn generateTessellationIndexBuffer(d: *Draw) !void {
        const indices = d.indices();
        try d.ends(zmeshopt.generateTessellationIndexBuffer(P, d.out(u32, indices.len * 4), indices, d.vertices(), &d.failure));
    }

    pub fn generateProvokingIndexBuffer(d: *Draw) !void {
        const indices = d.indices();
        const vertex_count = d.near(d.vertex_count);
        try d.ends(zmeshopt.generateProvokingIndexBuffer(d.out(u32, indices.len), d.out(u32, vertex_count + indices.len / 3), indices, vertex_count, &d.failure));
    }

    pub fn optimizeVertexCache(d: *Draw) !void {
        const indices = d.indices();
        try d.ends(zmeshopt.optimizeVertexCache(if (gen.boolean(d.s)) d.written(indices) else d.out(u32, indices.len), indices, d.near(d.vertex_count), &d.failure));
    }

    pub fn optimizeVertexCacheStrip(d: *Draw) !void {
        const indices = d.indices();
        try d.ends(zmeshopt.optimizeVertexCacheStrip(if (gen.boolean(d.s)) d.written(indices) else d.out(u32, indices.len), indices, d.near(d.vertex_count), &d.failure));
    }

    pub fn optimizeVertexCacheFifo(d: *Draw) !void {
        const indices = d.indices();
        try d.ends(zmeshopt.optimizeVertexCacheFifo(if (gen.boolean(d.s)) d.written(indices) else d.out(u32, indices.len), indices, d.near(d.vertex_count), d.integer(u32, 3, 32), &d.failure));
    }

    pub fn optimizeOverdraw(d: *Draw) !void {
        const indices = d.indices();
        try d.ends(zmeshopt.optimizeOverdraw(P, if (gen.boolean(d.s)) d.written(indices) else d.out(u32, indices.len), indices, d.vertices(), 1 + d.unit(), &d.failure));
    }

    pub fn optimizeVertexFetch(d: *Draw) !void {
        const vertices = d.vertices();
        try d.ends(zmeshopt.optimizeVertexFetch(P, if (gen.boolean(d.s)) d.written(vertices) else d.out(P, vertices.len), d.written(d.indices()), vertices, &d.failure));
    }

    pub fn optimizeVertexFetchRemap(d: *Draw) !void {
        try d.ends(zmeshopt.optimizeVertexFetchRemap(d.out(u32, d.vertex_count), d.indices(), &d.failure));
    }

    pub fn encodeIndexVersion(d: *Draw) !void {
        zmeshopt.encodeIndexVersion(gen.enumValue(d.s, zmeshopt.IndexCodecVersion));
        zmeshopt.encodeIndexVersion(.v1);
    }

    pub fn encodeIndexBufferBound(d: *Draw) !void {
        try d.ends(zmeshopt.encodeIndexBufferBound(d.near(d.index_count), d.vertex_count, &d.failure));
    }

    pub fn encodeIndexBuffer(d: *Draw) !void {
        const indices = d.indices();
        const bound = zmeshopt.c.index_codec.meshopt_encodeIndexBufferBound(indices.len / 3 * 3, d.vertex_count + 1);
        try d.ends(zmeshopt.encodeIndexBuffer(d.out(u8, bound), indices, &d.failure));
    }

    pub fn encodeIndexSequenceBound(d: *Draw) !void {
        try d.ends(zmeshopt.encodeIndexSequenceBound(d.near(d.index_count), d.vertex_count, &d.failure));
    }

    pub fn encodeIndexSequence(d: *Draw) !void {
        const indices = d.indices();
        try d.ends(zmeshopt.encodeIndexSequence(d.out(u8, try zmeshopt.encodeIndexSequenceBound(indices.len, d.vertex_count + 1, &d.failure)), indices, &d.failure));
    }

    pub fn encodeMeshletBound(d: *Draw) !void {
        try d.ends(zmeshopt.encodeMeshletBound(d.near(256), d.near(256), &d.failure));
    }

    pub fn encodeMeshlet(d: *Draw) !void {
        const vertices = d.below(u32, d.near(d.vertex_count), 1000);
        const triangles = d.below(u8, d.near(d.index_count), d.vertex_count);
        try d.ends(zmeshopt.encodeMeshlet(d.out(u8, try zmeshopt.encodeMeshletBound(256, 256, &d.failure)), vertices, triangles, &d.failure));
    }

    pub fn encodeVertexVersion(d: *Draw) !void {
        zmeshopt.encodeVertexVersion(gen.enumValue(d.s, zmeshopt.VertexCodecVersion));
        zmeshopt.encodeVertexVersion(.v1);
    }

    pub fn encodeVertexBufferBound(d: *Draw) !void {
        try d.ends(zmeshopt.encodeVertexBufferBound(P, d.near(d.vertex_count), &d.failure));
    }

    pub fn encodeVertexBuffer(d: *Draw) !void {
        const vertices = d.vertices();
        try d.ends(zmeshopt.encodeVertexBuffer(P, d.out(u8, try zmeshopt.encodeVertexBufferBound(P, vertices.len, &d.failure)), vertices, &d.failure));
    }

    pub fn encodeVertexBufferLevel(d: *Draw) !void {
        const vertices = d.vertices();
        try d.ends(zmeshopt.encodeVertexBufferLevel(P, d.out(u8, try zmeshopt.encodeVertexBufferBound(P, vertices.len, &d.failure)), vertices, gen.int(d.s, u2), if (gen.boolean(d.s)) gen.enumValue(d.s, zmeshopt.VertexCodecVersion) else null, &d.failure));
    }

    pub fn decodeFilterOct(d: *Draw) !void {
        try d.ends(zmeshopt.decodeFilterOct([4]i8, @ptrCast(d.bytes(d.vertex_count * 4)), &d.failure)); // safe: four bytes an element
    }

    pub fn decodeFilterQuat(d: *Draw) !void {
        const elements = d.take([4]i16, 2, d.vertex_count);
        for (std.mem.sliceAsBytes(elements)) |*byte| byte.* = gen.int(d.s, u8);
        zmeshopt.decodeFilterQuat([4]i16, elements);
        try d.ends({});
    }

    pub fn decodeFilterExp(d: *Draw) !void {
        const elements = d.take([3]u32, 4, d.vertex_count);
        for (std.mem.sliceAsBytes(elements)) |*byte| byte.* = gen.int(d.s, u8);
        zmeshopt.decodeFilterExp([3]u32, elements);
        try d.ends({});
    }

    pub fn decodeFilterColor(d: *Draw) !void {
        try d.ends(zmeshopt.decodeFilterColor([4]u8, @ptrCast(d.bytes(d.vertex_count * 4)), &d.failure)); // safe: four bytes an element
    }

    pub fn encodeFilterOct(d: *Draw) !void {
        const data = d.points([4]f32, d.vertex_count);
        try d.ends(zmeshopt.encodeFilterOct([4]i8, d.out([4]i8, data.len), d.integer(u5, 2, 8), data, &d.failure));
    }

    pub fn encodeFilterQuat(d: *Draw) !void {
        const data = d.points([4]f32, d.vertex_count);
        try d.ends(zmeshopt.encodeFilterQuat([4]i16, d.out([4]i16, data.len), d.integer(u5, 4, 16), data, &d.failure));
    }

    pub fn encodeFilterExp(d: *Draw) !void {
        const data = d.points(f32, d.vertex_count * 3);
        try d.ends(zmeshopt.encodeFilterExp([3]u32, d.out([3]u32, d.vertex_count), d.integer(u5, 1, 24), data, gen.enumValue(d.s, zmeshopt.EncodeExpMode), &d.failure));
    }

    pub fn encodeFilterColor(d: *Draw) !void {
        const data = d.points([4]f32, d.vertex_count);
        try d.ends(zmeshopt.encodeFilterColor([4]u8, d.out([4]u8, data.len), d.integer(u5, 2, 8), data, &d.failure));
    }

    pub fn simplify(d: *Draw) !void {
        const indices = d.indices();
        try d.ends(zmeshopt.simplify(P, d.out(u32, indices.len), indices, d.vertices(), d.near(d.index_count / 2), d.unit(), d.mask(zmeshopt.SimplifyOptions), &d.failure));
    }

    fn attributes(d: *Draw, comptime T: type) ?T {
        if (gen.boolean(d.s)) return null;
        const weights = d.points(f32, d.integer(usize, 1, 32) % 34);
        const stride = (weights.len + gen.oneOf(d.s, usize, &.{ 0, 2 })) * 4;
        const values = d.points(f32, d.near(if (weights.len == 0) 0 else stride / 4 * (d.vertex_count - 1) + weights.len));
        return .{ .values = values, .stride = d.near(stride), .weights = weights };
    }

    pub fn simplifyWithAttributes(d: *Draw) !void {
        const indices = d.indices();
        try d.ends(zmeshopt.simplifyWithAttributes(P, d.out(u32, indices.len), indices, d.vertices(), attributes(d, zmeshopt.SimplifyAttributes), d.locks(), d.near(d.index_count / 2), d.unit(), d.mask(zmeshopt.SimplifyOptions), &d.failure));
    }

    pub fn simplifyWithUpdate(d: *Draw) !void {
        const indices = d.written(d.indices());
        const vertices = d.written(d.vertices());
        const given = attributes(d, zmeshopt.SimplifyMutableAttributes);
        if (given) |attr| _ = d.written(attr.values);
        try d.ends(zmeshopt.simplifyWithUpdate(P, indices, vertices, given, d.locks(), d.near(d.index_count / 2), d.unit(), d.mask(zmeshopt.SimplifyOptions), &d.failure));
    }

    pub fn simplifySloppy(d: *Draw) !void {
        const indices = d.indices();
        try d.ends(zmeshopt.simplifySloppy(P, d.out(u32, indices.len), indices, d.vertices(), d.locks(), d.near(d.index_count / 2), d.unit(), &d.failure));
    }

    pub fn simplifyPrune(d: *Draw) !void {
        const indices = d.indices();
        try d.ends(zmeshopt.simplifyPrune(P, d.out(u32, indices.len), indices, d.vertices(), d.unit(), &d.failure));
    }

    pub fn simplifyPoints(d: *Draw) !void {
        const vertices = d.vertices();
        const colors: ?zmeshopt.SimplifyColors = if (gen.boolean(d.s)) .{ .values = d.points(f32, d.near(vertices.len * 3)), .stride = d.near(12) } else null;
        try d.ends(zmeshopt.simplifyPoints(P, d.out(u32, vertices.len / 2), vertices, colors, d.unit(), &d.failure));
    }

    pub fn simplifyScale(d: *Draw) !void {
        _ = zmeshopt.simplifyScale(P, d.vertices());
        try d.ends({});
    }

    pub fn stripifyBound(d: *Draw) !void {
        try d.ends(zmeshopt.stripifyBound(d.near(d.index_count), &d.failure));
    }

    pub fn stripify(d: *Draw) !void {
        const indices = d.indices();
        const room = indices.len / 3 * 5;
        try d.ends(zmeshopt.stripify(if (d.odd()) indices else d.out(u32, room), indices, d.near(d.vertex_count), gen.oneOf(d.s, u32, &.{ 0, 0xffff, 0xffffffff }), &d.failure));
    }

    pub fn unstripifyBound(d: *Draw) !void {
        try d.ends(zmeshopt.unstripifyBound(d.near(d.index_count), &d.failure));
    }

    pub fn unstripify(d: *Draw) !void {
        const indices = d.indices();
        try d.ends(zmeshopt.unstripify(if (d.odd()) indices else d.out(u32, (indices.len -| 2) * 3), indices, gen.oneOf(d.s, u32, &.{ 0, 2, 0xffffffff }), &d.failure));
    }

    pub fn analyzeVertexCache(d: *Draw) !void {
        try d.ends(zmeshopt.analyzeVertexCache(d.indices(), d.near(d.vertex_count), d.integer(u32, 3, 32), @intCast(d.near(0) % 40), d.integer(u32, 0, 8), &d.failure));
    }

    pub fn analyzeVertexFetch(d: *Draw) !void {
        try d.ends(zmeshopt.analyzeVertexFetch(P, d.indices(), d.near(d.vertex_count), &d.failure));
    }

    pub fn analyzeOverdraw(d: *Draw) !void {
        try d.ends(zmeshopt.analyzeOverdraw(P, d.indices(), d.vertices(), &d.failure));
    }

    pub fn analyzeCoverage(d: *Draw) !void {
        try d.ends(zmeshopt.analyzeCoverage(P, d.indices(), d.vertices(), &d.failure));
    }

    /// The buffers a builder fills, sized for the smallest meshlets it may
    /// make.
    const Built = struct { meshlets: []zmeshopt.Meshlet, vertices: []u32, triangles: []u8 };

    fn built(d: *Draw, index_count: usize, max_vertices: usize, min_triangles: usize) Built {
        const by_vertices = if (max_vertices < 3) index_count else index_count / (max_vertices - 2) + 1;
        const by_triangles = index_count / 3 / @max(min_triangles, 1) + 1;
        return .{ .meshlets = d.out(zmeshopt.Meshlet, @max(by_vertices, by_triangles)), .vertices = d.out(u32, index_count), .triangles = d.out(u8, index_count) };
    }

    pub fn buildMeshletsBound(d: *Draw) !void {
        try d.ends(zmeshopt.buildMeshletsBound(d.near(d.index_count), d.integer(usize, 3, 256), d.integer(usize, 1, 512), &d.failure));
    }

    pub fn buildMeshlets(d: *Draw) !void {
        const indices = d.indices();
        const max_vertices = d.integer(usize, 3, 256);
        const max_triangles = d.integer(usize, 1, 512);
        const to = built(d, indices.len, max_vertices, max_triangles);
        try d.ends(zmeshopt.buildMeshlets(P, to.meshlets, to.vertices, to.triangles, indices, d.vertices(), max_vertices, max_triangles, d.unit(), &d.failure));
    }

    pub fn buildMeshletsScan(d: *Draw) !void {
        const indices = d.indices();
        const max_vertices = d.integer(usize, 3, 256);
        const max_triangles = d.integer(usize, 1, 512);
        const to = built(d, indices.len, max_vertices, max_triangles);
        try d.ends(zmeshopt.buildMeshletsScan(to.meshlets, to.vertices, to.triangles, indices, d.near(d.vertex_count), max_vertices, max_triangles, &d.failure));
    }

    pub fn buildMeshletsFlex(d: *Draw) !void {
        const indices = d.indices();
        const max_vertices = d.integer(usize, 3, 256);
        const max_triangles = d.integer(usize, 1, 512);
        const min_triangles = d.integer(usize, 1, std.math.clamp(max_triangles, 1, 512));
        const to = built(d, indices.len, max_vertices, min_triangles);
        try d.ends(zmeshopt.buildMeshletsFlex(P, to.meshlets, to.vertices, to.triangles, indices, d.vertices(), max_vertices, min_triangles, max_triangles, d.unit(), d.unit() * 2, &d.failure));
    }

    pub fn buildMeshletsSpatial(d: *Draw) !void {
        const indices = d.indices();
        const max_vertices = d.integer(usize, 3, 256);
        const max_triangles = d.integer(usize, 1, 512);
        const min_triangles = d.integer(usize, 1, std.math.clamp(max_triangles, 1, 512));
        const to = built(d, indices.len, max_vertices, min_triangles);
        try d.ends(zmeshopt.buildMeshletsSpatial(P, to.meshlets, to.vertices, to.triangles, indices, d.vertices(), max_vertices, min_triangles, max_triangles, d.unit(), &d.failure));
    }

    pub fn optimizeMeshlet(d: *Draw) !void {
        const vertices = d.below(u32, d.near(d.vertex_count), 1000);
        try d.ends(zmeshopt.optimizeMeshlet(d.written(vertices), d.written(d.below(u8, d.near(d.index_count), vertices.len)), &d.failure));
    }

    pub fn optimizeMeshletLevel(d: *Draw) !void {
        const vertices = d.below(u32, d.near(d.vertex_count), 1000);
        try d.ends(zmeshopt.optimizeMeshletLevel(d.written(vertices), d.written(d.below(u8, d.near(d.index_count), vertices.len)), d.integer(u4, 0, 9), &d.failure));
    }

    pub fn computeClusterBounds(d: *Draw) !void {
        try d.ends(zmeshopt.computeClusterBounds(P, d.indices(), d.vertices(), &d.failure));
    }

    pub fn computeMeshletBounds(d: *Draw) !void {
        const vertices = d.vertices();
        const references = d.below(u32, d.near(d.vertex_count), vertices.len);
        try d.ends(zmeshopt.computeMeshletBounds(P, references, d.below(u8, d.near(d.index_count), references.len), vertices, &d.failure));
    }

    pub fn computeSphereBounds(d: *Draw) !void {
        const positions = d.vertices();
        try d.ends(zmeshopt.computeSphereBounds(P, positions, if (gen.boolean(d.s)) d.points(f32, d.near(positions.len)) else null, &d.failure));
    }

    pub fn extractMeshletIndices(d: *Draw) !void {
        // Indices into a whole mesh, which holds more vertices than a meshlet.
        const indices = d.below(u32, d.near(d.index_count), gen.oneOf(d.s, usize, &.{ 9, 256, 2000 }));
        try d.ends(zmeshopt.extractMeshletIndices(d.out(u32, @min(indices.len, 256)), d.out(u8, indices.len), indices, &d.failure));
    }

    pub fn meshletVertexSlice(d: *Draw) !void {
        const vertices = d.out(u32, 9);
        const slice = zmeshopt.meshletVertexSlice(.{ .vertex_offset = 0, .triangle_offset = 0, .vertex_count = @intCast(vertices.len), .triangle_count = 0 }, vertices);
        try std.testing.expectEqual(vertices.len, slice.len);
    }

    pub fn meshletTriangleSlice(d: *Draw) !void {
        const triangles = d.take(u8, 1, 9);
        const slice = zmeshopt.meshletTriangleSlice(.{ .vertex_offset = 0, .triangle_offset = 0, .vertex_count = 0, .triangle_count = 3 }, triangles);
        try std.testing.expectEqual(triangles.len, slice.len);
    }

    /// Lengths of clusters that share out `total` indices.
    fn shares(d: *Draw, total: usize) []u32 {
        var lengths: [40]u32 = undefined;
        var count: usize = 0;
        var left = total;
        while (left > 0 and count < lengths.len) : (count += 1) {
            const length = if (count == lengths.len - 1) left else gen.intRange(d.s, usize, 0, left);
            lengths[count] = @intCast(length);
            left -= length;
        }
        const slice = d.take(u32, 4, count);
        @memcpy(slice, lengths[0..count]);
        if (count > 0 and d.odd()) slice[count - 1] = gen.oneOf(d.s, u32, &.{ 0, slice[count - 1] +% 1, std.math.maxInt(u32) });
        return slice;
    }

    pub fn partitionClusters(d: *Draw) !void {
        const indices = d.indices();
        const counts = shares(d, indices.len);
        try d.ends(zmeshopt.partitionClusters(P, d.out(u32, counts.len), indices, counts, d.vertices(), d.near(4), &d.failure));
    }

    pub fn partitionClustersBySharing(d: *Draw) !void {
        const indices = d.indices();
        const counts = shares(d, indices.len);
        try d.ends(zmeshopt.partitionClustersBySharing(d.out(u32, counts.len), indices, counts, d.near(d.vertex_count), d.near(4), &d.failure));
    }

    pub fn spatialSortRemap(d: *Draw) !void {
        const vertices = d.vertices();
        try d.ends(zmeshopt.spatialSortRemap(P, d.out(u32, vertices.len), vertices, &d.failure));
    }

    pub fn spatialSortTriangles(d: *Draw) !void {
        const indices = d.indices();
        try d.ends(zmeshopt.spatialSortTriangles(P, d.out(u32, indices.len), indices, d.vertices(), &d.failure));
    }

    pub fn spatialClusterPoints(d: *Draw) !void {
        const vertices = d.vertices();
        try d.ends(zmeshopt.spatialClusterPoints(P, d.out(u32, vertices.len), vertices, d.integer(usize, 1, 64), &d.failure));
    }

    pub fn opacityMapMeasure(d: *Draw) !void {
        const indices = d.indices();
        const n = indices.len / 3;
        try d.ends(zmeshopt.opacityMapMeasure(Uv, d.out(u8, n), d.out(u32, n), d.out(c_int, n), indices, d.points(Uv, d.near(d.vertex_count)), d.integer(u32, 1, 16384), d.integer(u32, 1, 16384), d.integer(u4, 0, 12), d.unit() * 8, &d.failure));
    }

    pub fn opacityMapRasterize(d: *Draw) !void {
        const width = d.integer(u32, 1, 24);
        const height = d.integer(u32, 1, 24);
        const stride = d.integer(usize, 1, 4);
        const pitch = d.near(@as(usize, @min(stride, 4)) * @min(width, 24) + gen.oneOf(d.s, usize, &.{ 0, 3 }));
        const data = d.bytes(d.near(pitch * (@min(height, 24) -| 1) + @as(usize, @min(stride, 4)) * (@min(width, 24) -| 1) + 1));
        const level = d.integer(u4, 0, 5);
        const states = gen.enumValue(d.s, zmeshopt.OpacityStates);
        const uvs = d.points(Uv, 3);
        const size = ((@as(usize, 1) << (2 * @as(u6, @min(level, 5)))) * @as(usize, if (states == .two) 1 else 2) + 7) / 8;
        try d.ends(zmeshopt.opacityMapRasterize(d.out(u8, size), level, states, &uvs[0], &uvs[1], &uvs[2], .{ .data = data, .stride = stride, .pitch = pitch, .width = width, .height = height }, &d.failure));
    }

    pub fn opacityMapEntrySize(d: *Draw) !void {
        try d.ends(zmeshopt.opacityMapEntrySize(d.integer(u4, 0, 12), gen.enumValue(d.s, zmeshopt.OpacityStates), &d.failure));
    }

    pub fn opacityMapCompact(d: *Draw) !void {
        const states = gen.enumValue(d.s, zmeshopt.OpacityStates);
        const n = gen.intRange(d.s, usize, 0, 9);
        const levels = d.take(u8, 1, n);
        const offsets = d.take(u32, 4, d.near(n));
        var end: usize = 0;
        for (levels, 0..) |*level, i| {
            level.* = gen.intRange(d.s, u8, 0, 3);
            if (i < offsets.len) offsets[i] = @intCast(end);
            end += ((@as(usize, 1) << @intCast(2 * level.*)) * @as(usize, if (states == .two) 1 else 2) + 7) / 8;
        }
        const data = d.take(u8, 1, d.near(end));
        // Half of the entries all one state, which compaction folds away.
        for (data) |*byte| byte.* = gen.oneOf(d.s, u8, &.{ 0, 0xff, 0x1b });
        const omm_indices = d.take(c_int, 4, d.index_count / 3);
        for (omm_indices) |*index| index.* = if (n == 0) -1 else gen.intRange(d.s, c_int, -4, @intCast(n - 1));
        if (n > 0 and d.odd()) levels[gen.intRange(d.s, usize, 0, n - 1)] = gen.oneOf(d.s, u8, &.{ 4, 12, 13, 255 });
        if (offsets.len > 0 and d.odd()) offsets[gen.intRange(d.s, usize, 0, offsets.len - 1)] = gen.oneOf(d.s, u32, &.{ 0, @intCast(data.len), std.math.maxInt(u32) });
        if (omm_indices.len > 0 and d.odd()) omm_indices[gen.intRange(d.s, usize, 0, omm_indices.len - 1)] = gen.oneOf(d.s, c_int, &.{ @intCast(n), -5, std.math.maxInt(c_int), std.math.minInt(c_int) });
        try d.ends(zmeshopt.opacityMapCompact(d.written(data), d.written(levels), d.written(offsets), d.written(omm_indices), states, &d.failure));
    }

    pub fn generateTangents(d: *Draw) !void {
        const positions = d.vertices();
        const indices = d.maybeIndices();
        const corners = if (indices) |ix| ix.len else positions.len;
        try d.ends(zmeshopt.generateTangents(P, P, Uv, d.out([4]f32, corners), indices, positions, d.points(P, d.near(positions.len)), d.points(Uv, d.near(positions.len)), d.mask(zmeshopt.TangentOptions), &d.failure));
    }

    pub fn generateNormals(d: *Draw) !void {
        const positions = d.vertices();
        const indices = d.maybeIndices();
        const corners = if (indices) |ix| ix.len else positions.len;
        try d.ends(zmeshopt.generateNormals(P, d.out([3]f32, corners), indices, positions, .{ .crease_angle = d.unit() * 3, .smoothing = d.unit() * 5 }, &d.failure));
    }

    pub fn remeshBound(d: *Draw) !void {
        try d.ends(zmeshopt.remeshBound(P, d.indices(), d.vertices(), zmeshopt.RemeshResolution.init(gen.intRange(d.s, c_int, 4, 12)) catch unreachable, d.mask(zmeshopt.RemeshOptions), &d.failure));
    }

    pub fn remesh(d: *Draw) !void {
        try d.ends(zmeshopt.remesh(P, d.out(zmeshopt.RemeshTriangle, gen.oneOf(d.s, usize, &.{ 0, 40, 3000 })), d.indices(), d.vertices(), zmeshopt.RemeshResolution.init(gen.intRange(d.s, c_int, 4, 12)) catch unreachable, d.mask(zmeshopt.RemeshOptions), &d.failure));
    }

    pub fn quantizeHalf(d: *Draw) !void {
        _ = zmeshopt.quantizeHalf(gen.float(d.s, f32));
    }

    pub fn quantizeFloat(d: *Draw) !void {
        _ = zmeshopt.quantizeFloat(gen.float(d.s, f32), 1);
        _ = zmeshopt.quantizeFloat(gen.float(d.s, f32), 23);
    }

    pub fn dequantizeHalf(d: *Draw) !void {
        _ = zmeshopt.dequantizeHalf(gen.int(d.s, u16));
    }

    pub fn quantizeUnorm(d: *Draw) !void {
        try std.testing.expect(zmeshopt.quantizeUnorm(gen.float(d.s, f32), 8) <= 255);
        _ = zmeshopt.quantizeUnorm(gen.float(d.s, f32), 23);
    }

    pub fn quantizeSnorm(d: *Draw) !void {
        try std.testing.expect(@abs(zmeshopt.quantizeSnorm(gen.float(d.s, f32), 8)) <= 127);
        _ = zmeshopt.quantizeSnorm(gen.float(d.s, f32), 23);
    }

    pub fn computePositionExponent(d: *Draw) !void {
        const corners = d.points(P, 2);
        try d.ends(zmeshopt.computePositionExponent(corners[0], corners[1], d.integer(i32, -126, 10), d.integer(i32, 2, 24), &d.failure));
    }
};

/// Public functions no call here makes, each with where it is tested.
const elsewhere = [_][]const u8{
    // src/testing/fuzz.zig: any bytes, with guard words.
    "decodeIndexBuffer",   "decodeIndexSequence", "decodeIndexVersion",
    "decodeMeshlet",       "decodeMeshletRaw",    "decodeVertexBuffer",
    "decodeVertexVersion",
    // src/memory.zig and src/zmeshopt.zig: neither takes a mesh.
    "setAllocator",        "version",
};

comptime {
    @setEvalBranchQuota(20_000);
    for (@typeInfo(zmeshopt).@"struct".decl_names) |name| {
        if (@typeInfo(@TypeOf(@field(zmeshopt, name))) != .@"fn") continue;
        const named = for (elsewhere) |other| {
            if (std.mem.eql(u8, other, name)) break true;
        } else false;
        if (named == @hasDecl(calls, name)) @compileError("`" ++ name ++ "` is called with arbitrary arguments, or named with where it is tested, and not both");
    }
}

/// The `Call` a refusal of the function `name` names, or null for one that
/// refuses nothing.
fn callOf(comptime name: []const u8) ?failure_.Call {
    @setEvalBranchQuota(100_000);
    var spelled: []const u8 = "";
    for (name) |ch| spelled = spelled ++ if (std.ascii.isUpper(ch)) &[_]u8{ '_', std.ascii.toLower(ch) } else &[_]u8{ch};
    for (@typeInfo(failure_.Call).@"enum".field_names) |field| {
        if (std.mem.eql(u8, field, spelled)) return @field(failure_.Call, field);
    }
    return null;
}

/// One case: one of `names`, called once, and with `sharing` with two of its
/// slices over one another.
fn holds(comptime names: []const []const u8, comptime sharing: bool) fn (*const Regions, *shakedown.Case) anyerror!void {
    return struct {
        fn property(regions: *const Regions, case: *shakedown.Case) !void {
            var d: Draw = .init(case.source, regions);
            if (sharing) d.sharing = true;
            const which = gen.intRange(case.source, usize, 0, names.len - 1);
            inline for (names, 0..) |name, i| if (i == which) {
                case.note("{s}: {d} indices, {d} vertices", .{ name, d.index_count, d.vertex_count });
                if (comptime callOf(name)) |call| d.in_place = failure_.inPlace(call);
                return @field(calls, name)(&d);
            };
        }
    }.property;
}

/// Every call here that takes a slice to write and another slice.
const writers = [_][]const u8{
    "generateVertexRemap",             "generateVertexRemapMulti",  "generateVertexRemapCustom",      "remapVertexBuffer",
    "remapIndexBuffer",                "generatePositionRemap",     "generateProvokingIndexBuffer",   "filterIndexBuffer",
    "filterIndexBufferMulti",          "generateShadowIndexBuffer", "generateShadowIndexBufferMulti", "generateAdjacencyIndexBuffer",
    "generateTessellationIndexBuffer", "optimizeVertexCache",       "optimizeVertexCacheStrip",       "optimizeVertexCacheFifo",
    "optimizeOverdraw",                "optimizeVertexFetch",       "optimizeVertexFetchRemap",       "encodeIndexBuffer",
    "encodeIndexSequence",             "encodeMeshlet",             "encodeVertexBuffer",             "encodeVertexBufferLevel",
    "encodeFilterOct",                 "encodeFilterQuat",          "encodeFilterExp",                "encodeFilterColor",
    "simplify",                        "simplifyWithAttributes",    "simplifyWithUpdate",             "simplifySloppy",
    "simplifyPrune",                   "simplifyPoints",            "stripify",                       "unstripify",
    "buildMeshlets",                   "buildMeshletsScan",         "buildMeshletsFlex",              "buildMeshletsSpatial",
    "optimizeMeshlet",                 "optimizeMeshletLevel",      "extractMeshletIndices",          "partitionClusters",
    "partitionClustersBySharing",      "spatialSortRemap",          "spatialSortTriangles",           "spatialClusterPoints",
    "opacityMapMeasure",               "opacityMapRasterize",       "opacityMapCompact",              "generateTangents",
    "generateNormals",                 "remesh",
};

test "no call answers with an output over an input it does not take in place" {
    const regions: Regions = try .init();
    defer regions.deinit();
    try shakedown.check(std.testing.allocator, &regions, holds(&writers, true), .{ .cases = 6000 });
}

/// A mesh and its streams, with room for what one call makes of it, once from
/// the input as it is and once over a copy of it.
const Twice = struct {
    indices: []u32,
    vertices: []P,
    attributes: []f32,
    locks: []zmeshopt.SimplifyVertexFlags,
    remap: []u32,
    unique: usize,
    /// The indices, or the vertices, that the call in place is given for both.
    shared_indices: []u32,
    shared_vertices: []P,
    apart_indices: []u32,
    apart_vertices: []P,
    second: [2][]u32,

    const weights = [2]f32{ 0.5, 1 };

    fn draw(gpa: std.mem.Allocator, s: *shakedown.Source) !Twice {
        // Up to 1000 triangles, over a strip of a grid and at random.
        const triangles = gen.intRange(s, usize, 0, if (gen.boolean(s)) 12 else 1000);
        const vertex_count = gen.intRange(s, usize, 1, if (triangles < 13) 16 else 700);
        var prng = std.Random.DefaultPrng.init(gen.int(s, u64));
        const random = prng.random();
        const t: Twice = .{
            .indices = try gpa.alloc(u32, triangles * 3),
            .vertices = try gpa.alloc(P, vertex_count),
            .attributes = try gpa.alloc(f32, vertex_count * weights.len),
            .locks = try gpa.alloc(zmeshopt.SimplifyVertexFlags, vertex_count),
            .remap = try gpa.alloc(u32, vertex_count),
            .unique = gen.intRange(s, usize, 1, vertex_count),
            .shared_indices = try gpa.alloc(u32, triangles * 3),
            .shared_vertices = try gpa.alloc(P, vertex_count),
            .apart_indices = try gpa.alloc(u32, triangles * 3),
            .apart_vertices = try gpa.alloc(P, vertex_count),
            .second = .{ try gpa.alloc(u32, vertex_count + triangles * 3), try gpa.alloc(u32, vertex_count + triangles * 3) },
        };
        const grid = gen.boolean(s);
        const wide: usize = 1 + std.math.sqrt(vertex_count);
        for (t.indices, 0..) |*index, i| {
            const quad = i / 6;
            const corners = [6]usize{ 0, 1, wide, wide, 1, wide + 1 };
            index.* = @intCast(if (grid) (quad + quad / (wide - @min(1, wide - 1)) + corners[i % 6]) % vertex_count else random.uintLessThan(usize, vertex_count));
        }
        for (t.vertices, 0..) |*vertex, i| vertex.* = .{ @floatFromInt(i % wide), @floatFromInt(i / wide), @floatFromInt(random.uintLessThan(u8, 3)) };
        for (t.attributes) |*value| value.* = random.float(f32);
        for (t.locks) |*flags| flags.* = .{ .lock = random.uintLessThan(u8, 8) == 0 };
        // Every vertex the table keeps is given one place, as the table a
        // remap call makes does.
        for (t.remap, 0..) |*to, i| to.* = if (i < t.unique) @intCast(i) else @intCast(random.uintLessThan(usize, t.unique));
        random.shuffle(u32, t.remap[0..t.unique]);
        @memcpy(t.shared_indices, t.indices);
        @memcpy(t.shared_vertices, t.vertices);
        return t;
    }

    fn same(comptime T: type, apart: []const T, in_place: []const T) !void {
        try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(apart), std.mem.sliceAsBytes(in_place));
    }

    fn sameResult(apart: zmeshopt.SimplifyResult, in_place: zmeshopt.SimplifyResult) !void {
        try same(u32, apart.indices, in_place.indices);
        try same(f32, &.{apart.err}, &.{in_place.err});
    }

    /// Makes `call` both ways and compares what it answers with.
    fn both(t: Twice, call: failure_.Call, s: *shakedown.Source) !void {
        var failure: zmeshopt.Failure = .{};
        const f = &failure;
        const apart = t.apart_indices;
        const over = t.shared_indices;
        const count = t.vertices.len;
        const target = gen.intRange(s, usize, 0, t.indices.len / 3) * 3;
        const limit = gen.oneOf(s, f32, &.{ 0, 0.01, 0.2, 1 });
        const streams = [_]zmeshopt.Stream{ .of(P, t.vertices), .of([2]f32, std.mem.bytesAsSlice([2]f32, std.mem.sliceAsBytes(t.attributes))) };
        const given: zmeshopt.SimplifyAttributes = .{ .values = t.attributes, .stride = 8, .weights = &weights };
        switch (call) {
            .optimize_vertex_cache => {
                try zmeshopt.optimizeVertexCache(apart, t.indices, count, f);
                try zmeshopt.optimizeVertexCache(over, over, count, f);
            },
            .optimize_vertex_cache_strip => {
                try zmeshopt.optimizeVertexCacheStrip(apart, t.indices, count, f);
                try zmeshopt.optimizeVertexCacheStrip(over, over, count, f);
            },
            .optimize_vertex_cache_fifo => {
                try zmeshopt.optimizeVertexCacheFifo(apart, t.indices, count, 16, f);
                try zmeshopt.optimizeVertexCacheFifo(over, over, count, 16, f);
            },
            .optimize_overdraw => {
                try zmeshopt.optimizeOverdraw(P, apart, t.indices, t.vertices, 1.05, f);
                try zmeshopt.optimizeOverdraw(P, over, over, t.vertices, 1.05, f);
            },
            .optimize_vertex_fetch => {
                @memcpy(apart, t.indices);
                const first = try zmeshopt.optimizeVertexFetch(P, t.apart_vertices, apart, t.vertices, f);
                const again = try zmeshopt.optimizeVertexFetch(P, t.shared_vertices, over, t.shared_vertices, f);
                try std.testing.expectEqual(first, again);
                try same(P, t.apart_vertices[0..first], t.shared_vertices[0..again]);
            },
            .remap_vertex_buffer => {
                try zmeshopt.remapVertexBuffer(P, t.apart_vertices[0..t.unique], t.vertices, t.remap, f);
                try zmeshopt.remapVertexBuffer(P, t.shared_vertices[0..t.unique], t.shared_vertices, t.remap, f);
                try same(P, t.apart_vertices[0..t.unique], t.shared_vertices[0..t.unique]);
                return;
            },
            .remap_index_buffer => {
                try zmeshopt.remapIndexBuffer(apart, t.indices, t.remap, f);
                try zmeshopt.remapIndexBuffer(over, over, t.remap, f);
            },
            .spatial_sort_triangles => {
                try zmeshopt.spatialSortTriangles(P, apart, t.indices, t.vertices, f);
                try zmeshopt.spatialSortTriangles(P, over, over, t.vertices, f);
            },
            .filter_index_buffer => {
                const first = try zmeshopt.filterIndexBuffer(P, apart, t.indices, t.vertices, 8, f);
                const again = try zmeshopt.filterIndexBuffer(P, over, over, t.vertices, 8, f);
                return same(u32, apart[0..first], over[0..again]);
            },
            .filter_index_buffer_multi => {
                const first = try zmeshopt.filterIndexBufferMulti(apart, t.indices, count, &streams, f);
                const again = try zmeshopt.filterIndexBufferMulti(over, over, count, &streams, f);
                return same(u32, apart[0..first], over[0..again]);
            },
            .generate_shadow_index_buffer => {
                try zmeshopt.generateShadowIndexBuffer(P, apart, t.indices, t.vertices, 8, f);
                try zmeshopt.generateShadowIndexBuffer(P, over, over, t.vertices, 8, f);
            },
            .generate_shadow_index_buffer_multi => {
                try zmeshopt.generateShadowIndexBufferMulti(apart, t.indices, count, &streams, f);
                try zmeshopt.generateShadowIndexBufferMulti(over, over, count, &streams, f);
            },
            .generate_provoking_index_buffer => {
                const first = try zmeshopt.generateProvokingIndexBuffer(apart, t.second[0], t.indices, count, f);
                const again = try zmeshopt.generateProvokingIndexBuffer(over, t.second[1], over, count, f);
                try same(u32, first, again);
            },
            .simplify => return sameResult(
                try zmeshopt.simplify(P, apart, t.indices, t.vertices, target, limit, .{}, f),
                try zmeshopt.simplify(P, over, over, t.vertices, target, limit, .{}, f),
            ),
            .simplify_with_attributes => return sameResult(
                try zmeshopt.simplifyWithAttributes(P, apart, t.indices, t.vertices, given, t.locks, target, limit, .{}, f),
                try zmeshopt.simplifyWithAttributes(P, over, over, t.vertices, given, t.locks, target, limit, .{}, f),
            ),
            .simplify_sloppy => return sameResult(
                try zmeshopt.simplifySloppy(P, apart, t.indices, t.vertices, t.locks, target, limit, f),
                try zmeshopt.simplifySloppy(P, over, over, t.vertices, t.locks, target, limit, f),
            ),
            .simplify_prune => return same(
                u32,
                try zmeshopt.simplifyPrune(P, apart, t.indices, t.vertices, limit, f),
                try zmeshopt.simplifyPrune(P, over, over, t.vertices, limit, f),
            ),
            else => return error.NotMadeBothWays,
        }
        try same(u32, apart, over);
    }
};

test "a call that works in place answers there as it does apart" {
    // Every call `inPlace` lists, on each case's mesh.
    try shakedown.check(std.testing.allocator, {}, struct {
        fn property(_: void, case: *shakedown.Case) !void {
            var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
            defer arena.deinit();
            const drawn: Twice = try .draw(arena.allocator(), case.source);
            var made: usize = 0;
            for (std.enums.values(failure_.Call)) |call| {
                if (!failure_.inPlace(call)) continue;
                case.note("{t}: {d} indices, {d} vertices", .{ call, drawn.indices.len, drawn.vertices.len });
                @memcpy(drawn.shared_indices, drawn.indices);
                @memcpy(drawn.shared_vertices, drawn.vertices);
                try drawn.both(call, case.source);
                made += 1;
            }
            try std.testing.expect(made > 0);
        }
    }.property, .{ .cases = 400 });
}

test "any arguments to the remapping calls are answered or refused, and stay in their slices" {
    const regions: Regions = try .init();
    defer regions.deinit();
    try shakedown.check(std.testing.allocator, &regions, holds(&.{ "generateVertexRemap", "generateVertexRemapMulti", "generateVertexRemapCustom", "remapVertexBuffer", "remapIndexBuffer", "generatePositionRemap", "generateProvokingIndexBuffer" }, false), .{});
}

test "any arguments to the index generators are answered or refused, and stay in their slices" {
    const regions: Regions = try .init();
    defer regions.deinit();
    try shakedown.check(std.testing.allocator, &regions, holds(&.{ "filterIndexBuffer", "filterIndexBufferMulti", "generateShadowIndexBuffer", "generateShadowIndexBufferMulti", "generateAdjacencyIndexBuffer", "generateTessellationIndexBuffer" }, false), .{});
}

test "any arguments to the vertex cache and fetch calls are answered or refused, and stay in their slices" {
    const regions: Regions = try .init();
    defer regions.deinit();
    try shakedown.check(std.testing.allocator, &regions, holds(&.{ "optimizeVertexCache", "optimizeVertexCacheStrip", "optimizeVertexCacheFifo", "optimizeOverdraw", "optimizeVertexFetch", "optimizeVertexFetchRemap" }, false), .{});
}

test "any arguments to the encoders are answered or refused, and stay in their slices" {
    const regions: Regions = try .init();
    defer regions.deinit();
    try shakedown.check(std.testing.allocator, &regions, holds(&.{ "encodeIndexVersion", "encodeIndexBufferBound", "encodeIndexBuffer", "encodeIndexSequenceBound", "encodeIndexSequence", "encodeMeshletBound", "encodeMeshlet", "encodeVertexVersion", "encodeVertexBufferBound", "encodeVertexBuffer", "encodeVertexBufferLevel" }, false), .{});
}

test "any arguments to the filters and quantizers are answered or refused, and stay in their slices" {
    const regions: Regions = try .init();
    defer regions.deinit();
    try shakedown.check(std.testing.allocator, &regions, holds(&.{ "decodeFilterOct", "decodeFilterQuat", "decodeFilterExp", "decodeFilterColor", "encodeFilterOct", "encodeFilterQuat", "encodeFilterExp", "encodeFilterColor", "quantizeHalf", "quantizeFloat", "dequantizeHalf", "quantizeUnorm", "quantizeSnorm", "computePositionExponent" }, false), .{});
}

test "any arguments to the simplifiers are answered or refused, and stay in their slices" {
    const regions: Regions = try .init();
    defer regions.deinit();
    try shakedown.check(std.testing.allocator, &regions, holds(&.{ "simplify", "simplifyWithAttributes", "simplifyWithUpdate", "simplifySloppy", "simplifyPrune", "simplifyPoints", "simplifyScale" }, false), .{});
}

test "any arguments to the strip and analysis calls are answered or refused, and stay in their slices" {
    const regions: Regions = try .init();
    defer regions.deinit();
    try shakedown.check(std.testing.allocator, &regions, holds(&.{ "stripifyBound", "stripify", "unstripifyBound", "unstripify", "analyzeVertexCache", "analyzeVertexFetch", "analyzeOverdraw", "analyzeCoverage" }, false), .{});
}

test "any arguments to the meshlet builders are answered or refused, and stay in their slices" {
    const regions: Regions = try .init();
    defer regions.deinit();
    try shakedown.check(std.testing.allocator, &regions, holds(&.{ "buildMeshletsBound", "buildMeshlets", "buildMeshletsScan", "buildMeshletsFlex", "buildMeshletsSpatial" }, false), .{});
}

test "any arguments to the meshlet and cluster calls are answered or refused, and stay in their slices" {
    const regions: Regions = try .init();
    defer regions.deinit();
    try shakedown.check(std.testing.allocator, &regions, holds(&.{ "optimizeMeshlet", "optimizeMeshletLevel", "computeClusterBounds", "computeMeshletBounds", "computeSphereBounds", "extractMeshletIndices", "meshletVertexSlice", "meshletTriangleSlice", "partitionClusters", "partitionClustersBySharing" }, false), .{});
}

test "any arguments to the spatial and opacity calls are answered or refused, and stay in their slices" {
    const regions: Regions = try .init();
    defer regions.deinit();
    try shakedown.check(std.testing.allocator, &regions, holds(&.{ "spatialSortRemap", "spatialSortTriangles", "spatialClusterPoints", "opacityMapMeasure", "opacityMapRasterize", "opacityMapEntrySize", "opacityMapCompact" }, false), .{});
}

test "any arguments to the surface calls are answered or refused, and stay in their slices" {
    const regions: Regions = try .init();
    defer regions.deinit();
    try shakedown.check(std.testing.allocator, &regions, holds(&.{ "generateTangents", "generateNormals", "remeshBound", "remesh" }, false), .{});
}

comptime {
    // Every call is in one test's list.
    const source = @embedFile("arguments.zig");
    // Each name is looked for in the whole file, by way of a table of bytes.
    @setEvalBranchQuota((source.len + 256) * @typeInfo(zmeshopt).@"struct".decl_names.len);
    const lists = source[std.mem.find(u8, source, "\ntest \"").?..];
    for (@typeInfo(zmeshopt).@"struct".decl_names) |name| {
        if (!@hasDecl(calls, name)) continue;
        if (std.mem.find(u8, lists, "\"" ++ name ++ "\"") == null) @compileError("no test makes the call `" ++ name ++ "`");
    }
}
