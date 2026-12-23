//! Every precondition upstream asserts is one the wrappers hold. The asserts
//! of upstream's public functions are read from its pinned source, and each
//! has a row here: the test that sees it refused, or the check or the type
//! that keeps it from happening. An assert with no row fails, and a row whose
//! assert is gone. Upstream's source is read by the line; a line or a
//! function this cannot place is a finding.
const std = @import("std");
const aegis = @import("aegis");
const upstream = @import("upstream");
const Io = std.Io;

const Held = union(enum) {
    /// The name of the test that sees it refused.
    refused: []const u8,
    /// Why no call reaches it: a declaration, as its file and its name, and
    /// what it does.
    never: struct { by: []const u8, why: []const u8 },
};

const Row = struct {
    /// The condition, as upstream writes it.
    assert: []const u8,
    /// Upstream's functions that assert it, less `meshopt_`.
    in: []const []const u8,
    held: Held,
};

const rows = [_]Row{
    .{ .assert = "allocate && deallocate", .in = &.{"setAllocator"}, .held = .{ .never = .{ .by = "src/memory.zig setAllocator", .why = "passes two functions" } } },
    .{ .assert = "index_count % 3 == 0", .in = &.{ "buildMeshletsBound", "buildMeshletsFlex", "buildMeshletsScan", "buildMeshletsSpatial", "analyzeVertexCache", "encodeIndexBuffer", "encodeIndexBufferBound", "decodeIndexBuffer", "filterIndexBuffer", "filterIndexBufferMulti", "generateShadowIndexBuffer", "generateShadowIndexBufferMulti", "generateAdjacencyIndexBuffer", "generateTessellationIndexBuffer", "generateProvokingIndexBuffer", "computeClusterBounds", "extractMeshletIndices", "opacityMapMeasure", "optimizeOverdraw", "analyzeOverdraw", "analyzeCoverage", "remesh", "simplifyEdge", "simplifySloppy", "simplifyPrune", "spatialSortTriangles", "stripify", "stripifyBound", "generateTangents", "generateNormals", "optimizeVertexCacheTable", "optimizeVertexCacheFifo" }, .held = .{ .refused = "an index count that is not whole triangles is refused by every call upstream asserts it in" } },
    .{ .assert = "max_vertices >= 3 && max_vertices <= 256", .in = &.{ "buildMeshletsBound", "buildMeshletsFlex", "buildMeshletsScan", "buildMeshletsSpatial" }, .held = .{ .refused = "a builder limit upstream does not take is refused" } },
    .{ .assert = "max_triangles >= 1 && max_triangles <= 512", .in = &.{ "buildMeshletsBound", "buildMeshletsScan" }, .held = .{ .refused = "a builder limit upstream does not take is refused" } },
    .{ .assert = "min_triangles >= 1 && min_triangles <= max_triangles && max_triangles <= 512", .in = &.{ "buildMeshletsFlex", "buildMeshletsSpatial" }, .held = .{ .refused = "a builder limit upstream does not take is refused" } },
    .{ .assert = "vertex_positions_stride >= 12 && vertex_positions_stride <= 256", .in = &.{ "buildMeshletsFlex", "buildMeshletsSpatial", "generateVertexRemapCustom", "generatePositionRemap", "generateAdjacencyIndexBuffer", "generateTessellationIndexBuffer", "computeClusterBounds", "computeMeshletBounds", "optimizeOverdraw", "analyzeOverdraw", "analyzeCoverage", "remesh", "simplifyEdge", "simplifySloppy", "simplifyPrune", "simplifyPoints", "simplifyScale", "spatialSortRemap", "spatialSortTriangles", "spatialClusterPoints", "generateTangents", "generateNormals" }, .held = .{ .never = .{ .by = "src/contract.zig checkVertex", .why = "a compile error for a vertex type of any other size" } } },
    .{ .assert = "vertex_positions_stride % sizeof(float) == 0", .in = &.{ "buildMeshletsFlex", "buildMeshletsSpatial", "generateVertexRemapCustom", "generatePositionRemap", "generateAdjacencyIndexBuffer", "generateTessellationIndexBuffer", "computeClusterBounds", "computeMeshletBounds", "optimizeOverdraw", "partitionClusters", "analyzeOverdraw", "analyzeCoverage", "remesh", "simplifyEdge", "simplifySloppy", "simplifyPrune", "simplifyPoints", "simplifyScale", "spatialSortRemap", "spatialSortTriangles", "spatialClusterPoints", "generateNormals" }, .held = .{ .never = .{ .by = "src/contract.zig checkVertex", .why = "a compile error for a vertex type of any other size" } } },
    .{ .assert = "(vertex_positions == NULL || vertex_positions_stride >= 12) && vertex_positions_stride <= 256", .in = &.{"partitionClusters"}, .held = .{ .never = .{ .by = "src/contract.zig checkVertex", .why = "a compile error for a vertex type of any other size; without positions the stride is 0" } } },
    .{ .assert = "positions_stride >= 12 && positions_stride <= 256", .in = &.{"computeSphereBounds"}, .held = .{ .never = .{ .by = "src/contract.zig checkVertex", .why = "a compile error for a vertex type of any other size" } } },
    .{ .assert = "positions_stride % sizeof(float) == 0", .in = &.{"computeSphereBounds"}, .held = .{ .never = .{ .by = "src/contract.zig checkVertex", .why = "a compile error for a vertex type of any other size" } } },
    .{ .assert = "vertex_uvs_stride >= 8 && vertex_uvs_stride <= 256", .in = &.{ "opacityMapMeasure", "generateTangents" }, .held = .{ .never = .{ .by = "src/contract.zig checkVertex", .why = "a compile error for a vertex type of any other size" } } },
    .{ .assert = "vertex_uvs_stride % sizeof(float) == 0", .in = &.{"opacityMapMeasure"}, .held = .{ .never = .{ .by = "src/contract.zig checkVertex", .why = "a compile error for a vertex type of any other size" } } },
    .{ .assert = "vertex_normals_stride >= 12 && vertex_normals_stride <= 256", .in = &.{"generateTangents"}, .held = .{ .never = .{ .by = "src/contract.zig checkVertex", .why = "a compile error for a vertex type of any other size" } } },
    .{ .assert = "vertex_positions_stride % sizeof(float) == 0 && vertex_normals_stride % sizeof(float) == 0 && vertex_uvs_stride % sizeof(float) == 0", .in = &.{"generateTangents"}, .held = .{ .never = .{ .by = "src/contract.zig checkVertex", .why = "a compile error for a vertex type of any other size" } } },
    .{ .assert = "(radii_stride >= 4 && radii_stride <= 256) || radii == NULL", .in = &.{"computeSphereBounds"}, .held = .{ .never = .{ .by = "src/clusterize.zig computeSphereBounds", .why = "passes the size of an f32" } } },
    .{ .assert = "radii_stride % sizeof(float) == 0", .in = &.{"computeSphereBounds"}, .held = .{ .never = .{ .by = "src/clusterize.zig computeSphereBounds", .why = "passes the size of an f32" } } },
    .{ .assert = "cone_weight >= 0 && cone_weight <= 1", .in = &.{"buildMeshletsFlex"}, .held = .{ .refused = "a builder's weight outside its range is refused, NaN among them" } },
    .{ .assert = "split_factor >= 0", .in = &.{"buildMeshletsFlex"}, .held = .{ .refused = "a builder's weight outside its range is refused, NaN among them" } },
    .{ .assert = "fill_weight >= 0", .in = &.{"buildMeshletsSpatial"}, .held = .{ .refused = "a builder's weight outside its range is refused, NaN among them" } },
    .{ .assert = "a < vertex_count && b < vertex_count && c < vertex_count", .in = &.{ "buildMeshletsFlex", "buildMeshletsScan", "analyzeVertexCache", "generateProvokingIndexBuffer", "opacityMapMeasure", "spatialSortTriangles" }, .held = .{ .refused = "an index past the vertices is refused by every call upstream asserts it in" } },
    .{ .assert = "a < vertex_count && b < vertex_count && c < vertex_count", .in = &.{"optimizeMeshletLevel"}, .held = .{ .refused = "a meshlet triangle past the meshlet's vertices is refused, naming its position" } },
    .{ .assert = "i0 < vertex_count && i1 < vertex_count && i2 < vertex_count", .in = &.{"generateAdjacencyIndexBuffer"}, .held = .{ .refused = "an index past the vertices is refused by every call upstream asserts it in" } },
    .{ .assert = "i0 < vertex_count && i1 < vertex_count", .in = &.{ "generateAdjacencyIndexBuffer", "generateTessellationIndexBuffer" }, .held = .{ .refused = "an index past the vertices is refused by every call upstream asserts it in" } },
    .{ .assert = "index < vertex_count", .in = &.{ "analyzeVertexFetch", "generateProvokingIndexBuffer", "computeMeshletBounds", "stripify", "optimizeVertexFetchRemap", "optimizeVertexFetch" }, .held = .{ .refused = "an index past the vertices is refused by every call upstream asserts it in" } },
    .{ .assert = "v < vertex_count", .in = &.{"computeClusterBounds"}, .held = .{ .refused = "an index past the vertices is refused by every call upstream asserts it in" } },
    .{ .assert = "!emitted_flags[best_triangle]", .in = &.{"buildMeshletsFlex"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the triangles left itself, over indices refused past the vertices" } } },
    .{ .assert = "!emitted_flags[tri]", .in = &.{"optimizeVertexCacheTable"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the triangles left itself, over indices refused past the vertices" } } },
    .{ .assert = "meshlet_offset <= meshopt_buildMeshletsBound(index_count, max_vertices, min_triangles)", .in = &.{"buildMeshletsFlex"}, .held = .{ .never = .{ .by = "src/clusterize.zig checkBuildBuffers", .why = "holds the limits the bound is worked out from" } } },
    .{ .assert = "meshlet_offset <= meshopt_buildMeshletsBound(index_count, max_vertices, max_triangles)", .in = &.{"buildMeshletsScan"}, .held = .{ .never = .{ .by = "src/clusterize.zig checkBuildBuffers", .why = "holds the limits the bound is worked out from" } } },
    .{ .assert = "meshlet_offset <= meshlet_bound", .in = &.{"buildMeshletsSpatial"}, .held = .{ .never = .{ .by = "src/clusterize.zig checkBuildBuffers", .why = "holds the limits the bound is worked out from" } } },
    .{ .assert = "meshlet.triangle_offset + meshlet.triangle_count * 3 <= index_count && meshlet.vertex_offset + meshlet.vertex_count <= index_count", .in = &.{ "buildMeshletsFlex", "buildMeshletsScan", "buildMeshletsSpatial" }, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the corners itself, over indices refused past the vertices" } } },
    .{ .assert = "boundary[i] <= 1", .in = &.{"buildMeshletsSpatial"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the splits itself, over indices refused past the vertices" } } },
    .{ .assert = "index < face_count", .in = &.{"buildMeshletsSpatial"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the triangles itself, over indices refused past the vertices" } } },
    .{ .assert = "cache_size >= 3", .in = &.{"analyzeVertexCache"}, .held = .{ .refused = "a cache or a warp too small for a triangle is refused" } },
    .{ .assert = "cache_size >= 3", .in = &.{"optimizeVertexCacheFifo"}, .held = .{ .refused = "optimizeVertexCacheFifo" } },
    .{ .assert = "warp_size == 0 || warp_size >= 3", .in = &.{"analyzeVertexCache"}, .held = .{ .refused = "a cache or a warp too small for a triangle is refused" } },
    .{ .assert = "cache_size <= kCacheSizeMax", .in = &.{"optimizeVertexCacheTable"}, .held = .{ .never = .{ .by = "src/cache.zig optimizeVertexCache", .why = "calls no entry point that takes a size; upstream passes its own" } } },
    .{ .assert = "vertex_size > 0 && vertex_size <= 256", .in = &.{ "analyzeVertexFetch", "generateVertexRemap", "remapVertexBuffer", "optimizeVertexFetch" }, .held = .{ .never = .{ .by = "src/contract.zig checkVertexSize", .why = "a compile error for a vertex type of any other size" } } },
    .{ .assert = "vertex_size > 0 && vertex_size <= 256", .in = &.{ "filterIndexBuffer", "generateShadowIndexBuffer" }, .held = .{ .refused = "a key wider than its vertex is refused" } },
    .{ .assert = "vertex_size > 0 && vertex_size <= 256", .in = &.{ "encodeVertexBufferLevel", "encodeVertexBufferBound", "decodeVertexBuffer" }, .held = .{ .never = .{ .by = "src/vertex_codec.zig checkCodecVertex", .why = "a compile error for a vertex type of any other size" } } },
    .{ .assert = "vertex_size <= vertex_stride", .in = &.{ "filterIndexBuffer", "generateShadowIndexBuffer" }, .held = .{ .refused = "a key wider than its vertex is refused" } },
    .{ .assert = "start_tag < end_tag", .in = &.{"analyzeVertexFetch"}, .held = .{ .never = .{ .by = "src/contract.zig checkVertexSize", .why = "a vertex of a byte or more spans a cache line or more" } } },
    .{ .assert = "(codeaux_table[i] & 0xf) != 0xf && (codeaux_table[i] >> 4) != 0xf", .in = &.{"encodeIndexBuffer"}, .held = .{ .never = .{ .by = "src/index_codec.zig encodeIndexBuffer", .why = "the table is constant" } } },
    .{ .assert = "codeaux_table[0] == 0", .in = &.{"encodeIndexBuffer"}, .held = .{ .never = .{ .by = "src/index_codec.zig encodeIndexBuffer", .why = "the table is constant" } } },
    .{ .assert = "data >= buffer + index_count / 3 + 16", .in = &.{"encodeIndexBuffer"}, .held = .{ .never = .{ .by = "src/check.zig triangles", .why = "upstream returns 0 first where the buffer is shorter" } } },
    .{ .assert = "data <= buffer + buffer_size", .in = &.{ "encodeIndexBuffer", "encodeVertexBufferLevel" }, .held = .{ .never = .{ .by = "src/check.zig triangles", .why = "upstream returns 0 first where the buffer is shorter" } } },
    .{ .assert = "data >= buffer + tail_size", .in = &.{"encodeVertexBufferLevel"}, .held = .{ .never = .{ .by = "src/vertex_codec.zig checkCodecVertex", .why = "upstream returns 0 first where the buffer is shorter" } } },
    .{ .assert = "unsigned(version) <= unsigned(meshopt::kDecodeIndexVersion)", .in = &.{"encodeIndexVersion"}, .held = .{ .never = .{ .by = "src/index_codec.zig IndexCodecVersion", .why = "an enum of the versions there are" } } },
    .{ .assert = "unsigned(version) <= unsigned(meshopt::kDecodeVertexVersion)", .in = &.{"encodeVertexVersion"}, .held = .{ .never = .{ .by = "src/vertex_codec.zig VertexCodecVersion", .why = "an enum of the versions there are" } } },
    .{ .assert = "version < 0 || unsigned(version) <= kDecodeVertexVersion", .in = &.{"encodeVertexBufferLevel"}, .held = .{ .never = .{ .by = "src/vertex_codec.zig VertexCodecVersion", .why = "an enum of the versions there are; null passes -1" } } },
    .{ .assert = "index_size == 2 || index_size == 4", .in = &.{"decodeIndexBuffer"}, .held = .{ .never = .{ .by = "src/index_codec.zig decodeIndexBuffer", .why = "a compile error for any other element" } } },
    .{ .assert = "indices || index_count == vertex_count", .in = &.{ "generateVertexRemap", "generateVertexRemapMulti", "generateVertexRemapCustom", "generateTangents", "generateNormals" }, .held = .{ .never = .{ .by = "src/remap.zig generateVertexRemap", .why = "counts the vertices where there are no indices, as every call that takes an optional index buffer does" } } },
    .{ .assert = "stream_count > 0 && stream_count <= 16", .in = &.{ "generateVertexRemapMulti", "filterIndexBufferMulti", "generateShadowIndexBufferMulti" }, .held = .{ .refused = "checkStreams" } },
    .{ .assert = "streams[i].size > 0 && streams[i].size <= 256", .in = &.{ "generateVertexRemapMulti", "filterIndexBufferMulti", "generateShadowIndexBufferMulti" }, .held = .{ .refused = "checkStreams" } },
    .{ .assert = "streams[i].size <= streams[i].stride", .in = &.{ "generateVertexRemapMulti", "filterIndexBufferMulti", "generateShadowIndexBufferMulti" }, .held = .{ .refused = "checkStreams" } },
    .{ .assert = "remap[index] != ~0u", .in = &.{"remapIndexBuffer"}, .held = .{ .refused = "an index whose vertex the remap table leaves out is refused, naming its position" } },
    .{ .assert = "reorder_offset <= vertex_count + index_count / 3", .in = &.{"generateProvokingIndexBuffer"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the vertices it adds itself, over indices refused past the vertices" } } },
    .{ .assert = "triangle_count <= 256 && vertex_count <= 256", .in = &.{ "encodeMeshlet", "decodeMeshlet", "decodeMeshletRaw" }, .held = .{ .refused = "a meshlet the codec has no room for is refused" } },
    .{ .assert = "extra_size <= sizeof(extra)", .in = &.{"encodeMeshlet"}, .held = .{ .never = .{ .by = "src/meshlet_codec.zig encodeMeshlet", .why = "at most 256 triangles, which the arrays are sized for" } } },
    .{ .assert = "data_size <= sizeof(data)", .in = &.{"encodeMeshlet"}, .held = .{ .never = .{ .by = "src/meshlet_codec.zig encodeMeshlet", .why = "at most 256 triangles, which the arrays are sized for" } } },
    .{ .assert = "vertex_size == 4 || vertex_size == 2", .in = &.{"decodeMeshlet"}, .held = .{ .never = .{ .by = "src/meshlet_codec.zig decodeMeshlet", .why = "a compile error for any other element" } } },
    .{ .assert = "triangle_size == 4 || triangle_size == 3", .in = &.{"decodeMeshlet"}, .held = .{ .never = .{ .by = "src/meshlet_codec.zig decodeMeshlet", .why = "a compile error for any other element" } } },
    .{ .assert = "bound >= buffer && bound + 16 <= buffer + buffer_size", .in = &.{ "decodeMeshlet", "decodeMeshletRaw" }, .held = .{ .never = .{ .by = "src/meshlet_codec.zig decodeMeshlet", .why = "upstream returns -2 first where the bytes are fewer" } } },
    .{ .assert = "index_count / 3 <= kMeshletMaxTriangles", .in = &.{ "computeClusterBounds", "extractMeshletIndices" }, .held = .{ .refused = "a cluster of more than 256 vertices or 512 triangles is refused" } },
    .{ .assert = "triangle_count <= kMeshletMaxTriangles", .in = &.{ "computeMeshletBounds", "optimizeMeshletLevel" }, .held = .{ .refused = "a meshlet past upstream's limits is refused, and one at them is not" } },
    .{ .assert = "vertex_count <= kMeshletMaxVertices", .in = &.{"optimizeMeshletLevel"}, .held = .{ .refused = "a meshlet past upstream's limits is refused, and one at them is not" } },
    .{ .assert = "unique < kMeshletMaxVertices", .in = &.{"extractMeshletIndices"}, .held = .{ .refused = "a cluster of more than 256 vertices or 512 triangles is refused" } },
    .{ .assert = "unique <= kMeshletMaxVertices", .in = &.{"extractMeshletIndices"}, .held = .{ .refused = "a cluster of more than 256 vertices or 512 triangles is refused" } },
    .{ .assert = "level >= 0 && level <= 9", .in = &.{"optimizeMeshletLevel"}, .held = .{ .refused = "a meshlet optimization level past upstream's range is refused" } },
    .{ .assert = "level >= 0 && level <= 9", .in = &.{"encodeVertexBufferLevel"}, .held = .{ .never = .{ .by = "src/vertex_codec.zig encodeVertexBufferLevel", .why = "takes a u2" } } },
    .{ .assert = "next >= 0", .in = &.{"optimizeMeshletLevel"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the triangles left itself, over indices refused past the vertices" } } },
    .{ .assert = "vertex_offset <= vertex_count", .in = &.{"optimizeMeshletLevel"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the vertices itself, over indices refused past the vertices" } } },
    .{ .assert = "unsigned(texture_width - 1) < 16384 && unsigned(texture_height - 1) < 16384", .in = &.{"opacityMapMeasure"}, .held = .{ .refused = "a measured texture's size and target edge are held to their ranges" } },
    .{ .assert = "unsigned(texture_width - 1) < 16384 && unsigned(texture_height - 1) < 16384", .in = &.{"opacityMapRasterize"}, .held = .{ .refused = "a texture whose bytes do not hold what its sizes say is refused" } },
    .{ .assert = "max_level >= 0 && max_level <= 12", .in = &.{"opacityMapMeasure"}, .held = .{ .refused = "a measured texture's size and target edge are held to their ranges" } },
    .{ .assert = "target_edge >= 0", .in = &.{"opacityMapMeasure"}, .held = .{ .refused = "a measured texture's size and target edge are held to their ranges" } },
    .{ .assert = "level >= 0 && level <= 12", .in = &.{ "opacityMapEntrySize", "opacityMapRasterize" }, .held = .{ .refused = "a subdivision level past 12 is refused" } },
    .{ .assert = "level >= 0 && level <= 12", .in = &.{"opacityMapCompact"}, .held = .{ .refused = "compacting entries that are not where they say is refused, naming the entry" } },
    .{ .assert = "states == 2 || states == 4", .in = &.{ "opacityMapEntrySize", "opacityMapRasterize", "opacityMapCompact" }, .held = .{ .never = .{ .by = "src/opacity.zig OpacityStates", .why = "an enum of the two" } } },
    .{ .assert = "texture_stride >= 1 && texture_stride <= 4", .in = &.{"opacityMapRasterize"}, .held = .{ .refused = "a texture whose bytes do not hold what its sizes say is refused" } },
    .{ .assert = "texture_pitch >= texture_stride * texture_width", .in = &.{"opacityMapRasterize"}, .held = .{ .refused = "a texture whose bytes do not hold what its sizes say is refused" } },
    .{ .assert = "offsets[i] + size <= data_size", .in = &.{"opacityMapCompact"}, .held = .{ .refused = "compacting entries that are not where they say is refused, naming the entry" } },
    .{ .assert = "omm_indices[i] < 0 || unsigned(omm_indices[i]) < omm_count", .in = &.{"opacityMapCompact"}, .held = .{ .refused = "compacting entries that are not where they say is refused, naming the entry" } },
    .{ .assert = "cluster < cluster_count", .in = &.{"optimizeOverdraw"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the clusters itself, over indices refused past the vertices" } } },
    .{ .assert = "cluster_begin < cluster_end", .in = &.{"optimizeOverdraw"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the clusters itself, over indices refused past the vertices" } } },
    .{ .assert = "offset == index_count", .in = &.{"optimizeOverdraw"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the corners itself, over indices refused past the vertices" } } },
    .{ .assert = "target_partition_size > 0", .in = &.{"partitionClusters"}, .held = .{ .refused = "partitions of no clusters are refused" } },
    .{ .assert = "groups[i].vertices > 0", .in = &.{"partitionClusters"}, .held = .{ .refused = "a cluster of no indices is refused" } },
    .{ .assert = "groups[i].group == int(top.id)", .in = &.{"partitionClusters"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the groups itself, over indices refused past the vertices" } } },
    .{ .assert = "next_group <= cluster_count", .in = &.{"partitionClusters"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the groups itself, over indices refused past the vertices" } } },
    .{ .assert = "N >= 0 && N <= 23", .in = &.{"quantizeFloat"}, .held = .{ .never = .{ .by = "src/quantize.zig quantizeFloat", .why = "a compile error for any other bit count" } } },
    .{ .assert = "min_exp >= -126", .in = &.{"computePositionExponent"}, .held = .{ .refused = "an exponent floor or a bit count upstream does not take is refused" } },
    .{ .assert = "max_bits >= 2 && max_bits <= 24", .in = &.{"computePositionExponent"}, .held = .{ .refused = "an exponent floor or a bit count upstream does not take is refused" } },
    .{ .assert = "destination || max_triangle_count == 0", .in = &.{"remesh"}, .held = .{ .never = .{ .by = "src/remesh.zig remeshBound", .why = "passes null with a count of 0 alone" } } },
    .{ .assert = "resolution >= 4 && resolution <= 256", .in = &.{"remesh"}, .held = .{ .never = .{ .by = "src/remesh.zig Resolution", .why = "an integer of that range" } } },
    .{ .assert = "target_index_count <= index_count", .in = &.{ "simplifyEdge", "simplifySloppy" }, .held = .{ .refused = "a target or an error bound outside its range is refused" } },
    .{ .assert = "target_error >= 0", .in = &.{ "simplifyEdge", "simplifySloppy", "simplifyPrune" }, .held = .{ .refused = "a target or an error bound outside its range is refused" } },
    .{ .assert = "vertex_attributes_stride >= attribute_count * sizeof(float) && vertex_attributes_stride <= 256", .in = &.{"simplifyEdge"}, .held = .{ .refused = "attributes that do not hold what they say are refused, by both simplifiers" } },
    .{ .assert = "vertex_attributes_stride % sizeof(float) == 0", .in = &.{"simplifyEdge"}, .held = .{ .refused = "attributes that do not hold what they say are refused, by both simplifiers" } },
    .{ .assert = "attribute_count <= kMaxAttributes", .in = &.{"simplifyEdge"}, .held = .{ .refused = "attributes that do not hold what they say are refused, by both simplifiers" } },
    .{ .assert = "attribute_weights[i] >= 0", .in = &.{"simplifyEdge"}, .held = .{ .refused = "attributes that do not hold what they say are refused, by both simplifiers" } },
    .{ .assert = "edge_collapse_count <= collapse_capacity", .in = &.{"simplifyEdge"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the edges itself, over indices refused past the vertices" } } },
    .{ .assert = "Kind_Count <= 8 && vertex_count < (1 << 28)", .in = &.{"simplifyEdge"}, .held = .{ .refused = "an option bit no option names is refused" } },
    .{ .assert = "(options & meshopt_SimplifyInternalSolve) == 0", .in = &.{ "simplify", "simplifyWithAttributes" }, .held = .{ .refused = "an option bit no option names is refused" } },
    .{ .assert = "vertex_colors_stride == 0 || (vertex_colors_stride >= 12 && vertex_colors_stride <= 256)", .in = &.{"simplifyPoints"}, .held = .{ .refused = "colors that do not hold what they say are refused" } },
    .{ .assert = "vertex_colors_stride % sizeof(float) == 0", .in = &.{"simplifyPoints"}, .held = .{ .refused = "colors that do not hold what they say are refused" } },
    .{ .assert = "vertex_colors == NULL || vertex_colors_stride != 0", .in = &.{"simplifyPoints"}, .held = .{ .refused = "colors that do not hold what they say are refused" } },
    .{ .assert = "target_vertex_count <= vertex_count", .in = &.{"simplifyPoints"}, .held = .{ .refused = "colors that do not hold what they say are refused" } },
    .{ .assert = "min_vertices < target_vertex_count", .in = &.{"simplifyPoints"}, .held = .{ .never = .{ .by = "src/simplify.zig simplifyPoints", .why = "at most as many points as vertices, which the search keeps apart" } } },
    .{ .assert = "max_grid - min_grid > 1", .in = &.{"simplifyPoints"}, .held = .{ .never = .{ .by = "src/simplify.zig simplifyPoints", .why = "at most as many points as vertices, which the search keeps apart" } } },
    .{ .assert = "cell_count <= target_vertex_count", .in = &.{"simplifyPoints"}, .held = .{ .never = .{ .by = "src/simplify.zig simplifyPoints", .why = "at most as many points as vertices, which the search keeps apart" } } },
    .{ .assert = "cluster_size > 0", .in = &.{"spatialClusterPoints"}, .held = .{ .refused = "clusters of no points are refused" } },
    .{ .assert = "destination != indices", .in = &.{ "stripify", "unstripify" }, .held = .{ .refused = "a strip written over its own indices is refused" } },
    .{ .assert = "next < 0 || (size_t(next >> 2) < buffer_size && (next & 3) < 3)", .in = &.{"stripify"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts its buffer itself, over indices refused past the vertices" } } },
    .{ .assert = "buffer_size > 0", .in = &.{"stripify"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts its buffer itself, over indices refused past the vertices" } } },
    .{ .assert = "index_count == 0 || index_count >= 3", .in = &.{"unstripifyBound"}, .held = .{ .never = .{ .by = "src/stripify.zig unstripifyBound", .why = "answers 0 itself below 3" } } },
    .{ .assert = "crease_angle >= 0 && crease_angle <= 3.1415927f", .in = &.{"generateNormals"}, .held = .{ .refused = "a crease or smoothing outside upstream's range is refused, NaN included" } },
    .{ .assert = "smoothing >= 0", .in = &.{"generateNormals"}, .held = .{ .refused = "a crease or smoothing outside upstream's range is refused, NaN included" } },
    .{ .assert = "output_triangle < face_count", .in = &.{"optimizeVertexCacheTable"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the triangles itself, over indices refused past the vertices" } } },
    .{ .assert = "tri_score > 0", .in = &.{"optimizeVertexCacheTable"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the scores itself, over indices refused past the vertices" } } },
    .{ .assert = "input_cursor == face_count", .in = &.{"optimizeVertexCacheTable"}, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the triangles itself, over indices refused past the vertices" } } },
    .{ .assert = "output_triangle == face_count", .in = &.{ "optimizeVertexCacheTable", "optimizeVertexCacheFifo" }, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the triangles itself, over indices refused past the vertices" } } },
    .{ .assert = "vertex_size % 4 == 0", .in = &.{ "encodeVertexBufferLevel", "encodeVertexBufferBound", "decodeVertexBuffer" }, .held = .{ .never = .{ .by = "src/vertex_codec.zig checkCodecVertex", .why = "a compile error for a vertex type of any other size" } } },
    .{ .assert = "unsigned(channel) < 2 || ((channel & 3) == 2 && unsigned(channel >> 4) < 8)", .in = &.{"encodeVertexBufferLevel"}, .held = .{ .never = .{ .by = "src/vertex_codec.zig encodeVertexBufferLevel", .why = "upstream chooses the channel from its own list" } } },
    .{ .assert = "tail_size_pad >= kByteGroupDecodeLimit", .in = &.{"encodeVertexBufferBound"}, .held = .{ .never = .{ .by = "src/vertex_codec.zig checkCodecVertex", .why = "a constant below the padding upstream adds" } } },
    .{ .assert = "gDecodeBytesGroupInitialized", .in = &.{"decodeVertexBuffer"}, .held = .{ .never = .{ .by = "src/vertex_codec.zig decodeVertexBuffer", .why = "upstream sets it before main" } } },
    .{ .assert = "stride == 4 || stride == 8", .in = &.{ "decodeFilterOct", "decodeFilterColor" }, .held = .{ .never = .{ .by = "src/decode_filters.zig checkStride", .why = "a compile error for any other element" } } },
    .{ .assert = "stride == 4 || stride == 8", .in = &.{ "encodeFilterOct", "encodeFilterColor" }, .held = .{ .never = .{ .by = "src/contract.zig checkElement", .why = "a compile error for any other element" } } },
    .{ .assert = "stride == 8", .in = &.{"decodeFilterQuat"}, .held = .{ .never = .{ .by = "src/decode_filters.zig checkStride", .why = "a compile error for any other element" } } },
    .{ .assert = "stride == 8", .in = &.{"encodeFilterQuat"}, .held = .{ .never = .{ .by = "src/contract.zig checkElement", .why = "a compile error for any other element" } } },
    .{ .assert = "stride > 0 && stride % 4 == 0", .in = &.{"decodeFilterExp"}, .held = .{ .never = .{ .by = "src/decode_filters.zig decodeFilterExp", .why = "a compile error for any other element" } } },
    .{ .assert = "stride > 0 && stride % 4 == 0 && stride <= 256", .in = &.{"encodeFilterExp"}, .held = .{ .never = .{ .by = "src/encode_filters.zig encodeFilterExp", .why = "a compile error for any other element" } } },
    .{ .assert = "bits >= 2 && bits <= 16", .in = &.{ "encodeFilterOct", "encodeFilterColor" }, .held = .{ .refused = "a bit count a filter does not encode is refused" } },
    .{ .assert = "bits >= 4 && bits <= 16", .in = &.{"encodeFilterQuat"}, .held = .{ .refused = "a bit count a filter does not encode is refused" } },
    .{ .assert = "bits >= 1 && bits <= 24", .in = &.{"encodeFilterExp"}, .held = .{ .refused = "a bit count a filter does not encode is refused" } },
    .{ .assert = "stride == 8 || bits <= 8", .in = &.{ "encodeFilterOct", "encodeFilterColor" }, .held = .{ .refused = "a bit count a filter does not encode is refused" } },
    .{ .assert = "stride_float <= sizeof(component_exp) / sizeof(int)", .in = &.{"encodeFilterExp"}, .held = .{ .never = .{ .by = "src/encode_filters.zig encodeFilterExp", .why = "a compile error for an element past 256 bytes" } } },
    .{ .assert = "mode == meshopt_EncodeExpSharedComponent", .in = &.{"encodeFilterExp"}, .held = .{ .never = .{ .by = "src/c/encode_filters.zig EncodeExpMode", .why = "an enum of the modes there are; upstream has met the others by then" } } },
    .{ .assert = "unsigned((fy + fco - fcg) | (fy + fcg) | (fy - fco - fcg)) < (1u << bits)", .in = &.{"encodeFilterColor"}, .held = .{ .never = .{ .by = "src/encode_filters.zig encodeFilterColor", .why = "upstream clamps each component to its bits" } } },
    .{ .assert = "next_vertex <= vertex_count", .in = &.{ "optimizeVertexFetchRemap", "optimizeVertexFetch" }, .held = .{ .never = .{ .by = "src/failure.zig bounded", .why = "upstream counts the vertices itself, over indices refused past the vertices" } } },
};

/// Functions the header does not declare, under the name of one that calls
/// them.
const internal = [_][2][]const u8{
    .{ "simplifyEdge", "simplifyWithAttributes" },
    .{ "optimizeVertexCacheTable", "optimizeVertexCache" },
};

/// The largest source file read.
const max_file_bytes = 1 << 20;

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var findings: std.ArrayList(u8) = .empty;
    var read: Read = .{};
    inline for (upstream.files) |name| try read.source(a, name, @embedFile(name), &findings);
    try read.header(a, @embedFile("meshoptimizer.h"), &findings);
    try judge(a, read, &rows, &findings);
    var ours: Ours = .empty;
    for ([_][]const u8{ "src", "src/c", "src/testing" }) |path| try collect(a, io, path, &ours);
    try holds(a, &rows, ours, &findings);
    if (findings.items.len == 0) return 0;
    var buffer: [4096]u8 = undefined;
    var stderr = Io.File.stderr().writer(io, &buffer);
    try stderr.interface.writeAll(findings.items);
    try stderr.interface.flush();
    return 1;
}

const Assert = struct { function: []const u8, condition: []const u8 };

/// What upstream's sources hold.
const Read = struct {
    asserts: std.ArrayList(Assert) = .empty,
    /// Every `meshopt_` function defined.
    functions: std.array_hash_map.String(void) = .empty,

    /// Upstream writes a definition from the first column and its closing
    /// brace there too, and an assert on a line of its own.
    fn source(read: *Read, a: std.mem.Allocator, file: []const u8, text: []const u8, findings: *std.ArrayList(u8)) !void {
        var function: ?[]const u8 = null;
        var lines = std.mem.splitScalar(u8, text, '\n');
        var number: usize = 0;
        while (lines.next()) |raw| {
            number += 1;
            const line = std.mem.trimEnd(u8, raw, " \t\r");
            if (function == null) {
                const name = defined(line) orelse continue;
                if ((try read.functions.getOrPut(a, name)).found_existing) try findings.print(a, "{s}:{d}: meshopt_{s} is defined twice\n", .{ file, number, name });
                function = name;
            } else if (std.mem.startsWith(u8, line, "}")) {
                function = null;
            } else {
                const code = std.mem.trimStart(u8, line, " \t");
                if (std.mem.startsWith(u8, code, "//") or std.mem.find(u8, code, "assert(") == null) continue;
                const condition = asserted(code) orelse {
                    try findings.print(a, "{s}:{d}: an assert this check cannot read: {s}\n", .{ file, number, code });
                    continue;
                };
                try read.asserts.append(a, .{ .function = function.?, .condition = condition });
            }
        }
        if (function) |name| try findings.print(a, "{s}: meshopt_{s} has no end this check can find\n", .{ file, name });
    }

    /// Every function the header declares has a body that was read.
    fn header(read: *const Read, a: std.mem.Allocator, text: []const u8, findings: *std.ArrayList(u8)) !void {
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            if (!std.mem.startsWith(u8, line, "MESHOPTIMIZER_API ") and !std.mem.startsWith(u8, line, "MESHOPTIMIZER_EXPERIMENTAL ")) continue;
            const name = functionName(line) orelse {
                try findings.print(a, "meshoptimizer.h: a declaration this check cannot read: {s}\n", .{line});
                continue;
            };
            if (!read.functions.contains(name)) try findings.print(a, "meshopt_{s}: declared, and no definition of it was found\n", .{name});
        }
    }
};

/// The function a definition's first line starts, less `meshopt_`.
fn defined(line: []const u8) ?[]const u8 {
    if (line.len == 0 or !std.ascii.isAlphabetic(line[0]) or std.mem.endsWith(u8, line, ";")) return null;
    for ([_][]const u8{ "static ", "inline ", "template ", "namespace ", "using " }) |other| if (std.mem.startsWith(u8, line, other)) return null;
    return functionName(line);
}

/// The first `meshopt_…(` of `line`, less `meshopt_`.
fn functionName(line: []const u8) ?[]const u8 {
    const prefix = "meshopt_";
    var from: usize = 0;
    while (std.mem.findPos(u8, line, from, prefix)) |at| {
        from = at + prefix.len;
        var end = from;
        while (end < line.len and (std.ascii.isAlphanumeric(line[end]) or line[end] == '_')) end += 1;
        if (end < line.len and line[end] == '(') return line[from..end];
    }
    return null;
}

/// The condition of a line that is one assert and nothing else but a
/// comment.
fn asserted(code: []const u8) ?[]const u8 {
    const start = "assert(";
    if (!std.mem.startsWith(u8, code, start)) return null;
    var depth: usize = 1;
    for (code[start.len..], start.len..) |byte, at| {
        if (byte == '(') depth += 1;
        if (byte == ')') depth -= 1;
        if (depth > 0) continue;
        const rest = code[at + 1 ..];
        if (!std.mem.startsWith(u8, rest, ";")) return null;
        const after = std.mem.trimStart(u8, rest[1..], " \t");
        return if (after.len == 0 or std.mem.startsWith(u8, after, "//")) code[start.len..at] else null;
    }
    return null;
}

/// Appends a line for each assert with no row or two, and for each function
/// of a row that no longer asserts it.
fn judge(a: std.mem.Allocator, read: Read, ledger: []const Row, findings: *std.ArrayList(u8)) !void {
    for (read.asserts.items, 0..) |assert, i| {
        for (read.asserts.items[0..i]) |earlier| {
            if (std.mem.eql(u8, earlier.function, assert.function) and std.mem.eql(u8, earlier.condition, assert.condition)) break;
        } else {
            var count: usize = 0;
            for (ledger) |row| {
                if (std.mem.eql(u8, row.assert, assert.condition) and among(row.in, assert.function)) count += 1;
            }
            if (count != 1) try findings.print(a, "meshopt_{s} asserts `{s}`, which {d} rows of ci/asserts.zig answer for\n", .{ assert.function, assert.condition, count });
        }
    }
    for (ledger) |row| for (row.in) |function| {
        for (read.asserts.items) |assert| {
            if (std.mem.eql(u8, assert.function, function) and std.mem.eql(u8, assert.condition, row.assert)) break;
        } else try findings.print(a, "meshopt_{s} no longer asserts `{s}`, which ci/asserts.zig has a row for\n", .{ function, row.assert });
    };
}

fn among(names: []const []const u8, name: []const u8) bool {
    for (names) |one| if (std.mem.eql(u8, one, name)) return true;
    return false;
}

/// The package's sources, by path.
const Ours = std.array_hash_map.String([]const u8);

fn collect(a: std.mem.Allocator, io: Io, path: []const u8, ours: *Ours) !void {
    var dir = try Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".zig")) continue;
        try ours.put(a, try a.print("{s}/{s}", .{ path, entry.name }), try aegis.own.readFile(io, dir, entry.name, a, .fromRaw(max_file_bytes)));
    }
}

/// Appends a line for each row whose test does not exist or stands in a file
/// that never makes one of the row's calls, and for each whose declaration
/// does not exist.
fn holds(a: std.mem.Allocator, ledger: []const Row, ours: Ours, findings: *std.ArrayList(u8)) !void {
    for (ledger) |row| switch (row.held) {
        .refused => |name| {
            const text = for (ours.values()) |text| {
                if (hasLine(text, try a.print("test \"{s}\" {{", .{name})) or hasLine(text, try a.print("test {s} {{", .{name}))) break text;
            } else {
                try findings.print(a, "`{s}`: no test is named \"{s}\"\n", .{ row.assert, name });
                continue;
            };
            for (row.in) |function| {
                const called = for (internal) |pair| {
                    if (std.mem.eql(u8, pair[0], function)) break pair[1];
                } else function;
                if (std.mem.find(u8, text, try a.print("{s}(", .{called})) == null) try findings.print(a, "`{s}`: the file of the test \"{s}\" never calls {s}\n", .{ row.assert, name, called });
            }
        },
        .never => |never| {
            const space = std.mem.findScalar(u8, never.by, ' ') orelse {
                try findings.print(a, "`{s}`: \"{s}\" is no file and declaration\n", .{ row.assert, never.by });
                continue;
            };
            const name = never.by[space + 1 ..];
            const text = ours.get(never.by[0..space]) orelse "";
            const found = hasLine(text, try a.print("fn {s}(", .{name})) or hasLine(text, try a.print("pub fn {s}(", .{name})) or hasLine(text, try a.print("pub const {s} = ", .{name}));
            if (!found) try findings.print(a, "`{s}`: {s} is not declared\n", .{ row.assert, never.by });
        },
    };
}

fn hasLine(text: []const u8, start: []const u8) bool {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, start)) return true;
    return false;
}

/// A source with one public function and one that is not.
const example =
    \\static void meshopt_helper(int a)
    \\{
    \\    assert(a > 0);
    \\}
    \\
    \\size_t meshopt_thing(const float* v, size_t count)
    \\{
    \\    assert(count % 3 == 0); // whole
    \\    assert((count > 0 || v == NULL));
    \\    // assert(gone);
    \\    return count;
    \\}
    \\
;

test "the asserts of the public functions alone are read" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var findings: std.ArrayList(u8) = .empty;
    var read: Read = .{};
    try read.source(a, "x.cpp", example, &findings);
    try read.header(a, "MESHOPTIMIZER_API size_t meshopt_thing(const float* v, size_t count);\n", &findings);
    try std.testing.expectEqualStrings("", findings.items);
    try std.testing.expectEqual(@as(usize, 2), read.asserts.items.len);
    try std.testing.expectEqualStrings("thing", read.asserts.items[0].function);
    try std.testing.expectEqualStrings("count % 3 == 0", read.asserts.items[0].condition);
    try std.testing.expectEqualStrings("(count > 0 || v == NULL)", read.asserts.items[1].condition);
}

test "an assert with no row and a row with no assert are both findings" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var findings: std.ArrayList(u8) = .empty;
    var read: Read = .{};
    try read.source(a, "x.cpp", example, &findings);
    const held: Held = .{ .refused = "x" };
    try judge(a, read, &.{
        .{ .assert = "count % 3 == 0", .in = &.{"thing"}, .held = held },
        .{ .assert = "count > 0", .in = &.{"thing"}, .held = held },
    }, &findings);
    try std.testing.expectEqualStrings("meshopt_thing asserts `(count > 0 || v == NULL)`, which 0 rows of ci/asserts.zig answer for\n" ++
        "meshopt_thing no longer asserts `count > 0`, which ci/asserts.zig has a row for\n", findings.items);
}

test "what cannot be placed is a finding, not a guess" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{
        "void meshopt_a()\n{\n\tassert(x &&\n\t       y);\n}\n",
        "void meshopt_a()\n{\n\tif (x) assert(y);\n}\n",
        "void meshopt_a()\n{\n\tassert(x); assert(y);\n}\n",
        "void meshopt_a()\n{\n\treturn;\n",
        "void meshopt_a()\n{\n}\nvoid meshopt_a()\n{\n}\n",
    }) |text| {
        var findings: std.ArrayList(u8) = .empty;
        var read: Read = .{};
        try read.source(a, "x.cpp", text, &findings);
        try std.testing.expect(findings.items.len > 0);
    }
    var findings: std.ArrayList(u8) = .empty;
    var read: Read = .{};
    try read.header(a, "MESHOPTIMIZER_API void meshopt_b(void);\nMESHOPTIMIZER_API int odd;\n", &findings);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, findings.items, "\n"));
}

test "a row names a test that makes its calls, or a declaration" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ours: Ours = .empty;
    try ours.put(a, "src/x.zig", "pub fn held(n: usize) void {}\ntest \"it is refused\" {\n    try thing(1);\n}\n");
    var findings: std.ArrayList(u8) = .empty;
    try holds(a, &.{
        .{ .assert = "a", .in = &.{"thing"}, .held = .{ .refused = "it is refused" } },
        .{ .assert = "b", .in = &.{"thing"}, .held = .{ .never = .{ .by = "src/x.zig held", .why = "" } } },
    }, ours, &findings);
    try std.testing.expectEqualStrings("", findings.items);
    try holds(a, &.{
        .{ .assert = "c", .in = &.{"other"}, .held = .{ .refused = "it is refused" } },
        .{ .assert = "d", .in = &.{"thing"}, .held = .{ .refused = "nothing is" } },
        .{ .assert = "e", .in = &.{"thing"}, .held = .{ .never = .{ .by = "src/x.zig gone", .why = "" } } },
        .{ .assert = "f", .in = &.{"thing"}, .held = .{ .never = .{ .by = "nothing", .why = "" } } },
    }, ours, &findings);
    try std.testing.expectEqual(@as(usize, 4), std.mem.count(u8, findings.items, "\n"));
}
