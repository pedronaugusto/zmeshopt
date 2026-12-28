# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html); before
1.0 the minor is the breaking one.

## [Unreleased]

## [0.5.0] - 2026-12-28

### Breaking

- `Failure`, `Encoded` and `Resolution` are aegis 0.6.0's types; their members
  are what they were. A program that hands these to aegis itself pins the same
  version of it.

### Changed

- Pins aegis 0.6.0. Development on preflight 0.27.1, shakedown 0.10.1 and
  zcgltf 0.4.1.
- The README's example is a whole program, and prints what it made. The longer
  one is `examples/pipeline.zig`.

## [0.4.0] - 2026-12-25

### Breaking

- Every precondition upstream's public functions assert is refused before the
  call, in every build. New among them, as `error.OutOfRange`: a target of
  more indices or points than there are, an error bound, a weight, a target
  edge or an attribute weight that is negative or not a number, a cache or a
  warp smaller than a triangle, a partition of nothing, a texture side of 0 or
  past upstream's limit, a subdivision level past the last, an index whose
  vertex a remap table leaves out, and an options mask with a bit set that no
  option names.
- Every call that computes with positions but `simplifyScale`, which cannot
  refuse, refuses one that is not finite or is past `1e18`, naming the vertex
  in `at` by the new `Reason` `value_out_of_range`. One where upstream divides
  by an extent, the simplifiers, the spatial sorts, `spatialClusterPoints`,
  `remesh`, `analyzeOverdraw` and `analyzeCoverage`, refuses an extent below
  `1e-30` that is not 0; `spatialSortTriangles` divides by that of the
  triangles' centroids. A call where upstream reads only the vertices the
  indices name, as the meshlet builders and a `sparse` simplification, asks it
  of those alone. Upstream converted the result to an integer, which C++ leaves
  undefined for a float no integer holds. `opacityMapMeasure` and
  `opacityMapRasterize` refuse a UV past `2^28` texels, `opacityMapMeasure` a
  target edge below `1e-20` that is not 0, and `encodeFilterExp` a value that
  is not finite or that its bit count has no exponent for.
- An output that shares bytes with an input or with another output is
  `error.Overlap` in every call, but for one pair where upstream works in place:
  the output may start where the first input does in `optimizeVertexCache`,
  `optimizeVertexCacheStrip`, `optimizeVertexCacheFifo`, `optimizeOverdraw`,
  `optimizeVertexFetch`, `remapVertexBuffer`, `remapIndexBuffer`,
  `filterIndexBuffer`, `generateShadowIndexBuffer` and their `Multi` forms,
  `generateProvokingIndexBuffer`, `spatialSortTriangles`, `simplify`,
  `simplifyWithAttributes`, `simplifySloppy` and `simplifyPrune`.
- `decodeFilterOct` and `decodeFilterColor` take a `*Failure` and return
  `Error!void`. They refuse an element upstream divides by zero for: three
  components of 0, and an alpha of 0. No encoder writes either, and a target
  without SIMD kernels converted the infinite result to an integer.
- A cluster of no indices is refused by `partitionClusters` and
  `partitionClustersBySharing`, and an entry past `vertices` by
  `remapVertexBuffer`, however long its destination.
- The bounds, `encodeIndexBufferBound`, `encodeIndexSequenceBound`,
  `encodeVertexBufferBound`, `encodeMeshletBound`, `stripifyBound`,
  `unstripifyBound` and `buildMeshletsBound`, refuse a count whose bound a
  `usize` does not hold, as `OutOfRange`: the product wrapped, to a size too
  small. The four that could not refuse take a `*Failure` last and return an
  error union, and `encodeMeshletBound` refuses more than `encodeMeshlet`
  takes. `Call` gains `encode_index_sequence_bound`, `encode_meshlet_bound`,
  `encode_vertex_buffer_bound` and `unstripify_bound`.
- `simplifyPoints`, `opacityMapEntrySize` and `computePositionExponent` can
  refuse: each takes a `*Failure` last and returns an error union.
- `Stream` is a type of the idiomatic layer's own: the pointer `Stream.data`
  is `bytes`, a slice, and `Stream.of` makes one of a slice of anything.
  `c.remap.Stream` is upstream's, as before, and is what
  `c.remap.meshopt_generateVertexRemapMulti`,
  `c.remap.meshopt_generateShadowIndexBufferMulti` and
  `c.remap.meshopt_filterIndexBufferMulti` take.
- `Error` gains `Overlap`, `Reason` gains `overlap`, and `Call` gains
  `simplify_points`, `opacity_map_entry_size`, `compute_position_exponent`,
  `decode_filter_oct` and `decode_filter_color`.
- A `bits` or a `key_bytes` below its range is `error.OutOfRange`, as one
  above it is, and no longer `error.BufferTooSmall`.
- A vertex or an element type of no bytes is a compile error for the vertex
  codec and the exponential filter.
- Requires Zig 0.17.1, and aegis 0.5.1, whose types `zmeshopt.Failure` and
  `zmeshopt.Encoded` are.
- meshoptimizer is a dependency pinned by commit and hash rather than a copy
  in `libs/`. It is fetched with the package.
- The build options are gone, and with them `zmeshopt.options`: `shared`,
  `simd` and `sanitize_c`. The library is static, with upstream's SIMD
  kernels, and no option a consumer's build turns can change it.
- `Call` gains `generate_normals`, `remesh` and `remesh_bound`, which an
  exhaustive switch over it has to name.
- `SimplifyOptions._padding`, and `c.simplify.SimplifyOptions._padding` which
  it is, narrows from `u25` to `u23` for the two new options, and `c.modules`
  lists the two new modules, `c.normals` and `c.remesh`.

### Added

- `generateNormals`, with `NormalOptions`: one normal per triangle corner,
  averaged up to a crease angle and optionally smoothed. New in meshoptimizer
  1.3 and experimental upstream.
- `remesh` and `remeshBound`, with `RemeshOptions`, `RemeshResolution` and
  `RemeshTriangle`: a closed mesh approximating the original on a voxel grid.
  New in meshoptimizer 1.3 and experimental upstream.
- `THIRD-PARTY-NOTICES.txt`, meshoptimizer's notice, for whoever ships a
  binary.
- `SimplifyOptions.preserve_folds` and `SimplifyOptions.error_clamped`,
  experimental upstream.

### Changed

- meshoptimizer 1.3, from 1.2. The index filters, the opacity micromap
  functions, `generateTangents` and `computePositionExponent` are no longer
  experimental upstream.

### Fixed

- The C++ is compiled with `-std=c++20`, the first standard to define the left
  shift of a negative number that upstream's SSE quaternion decoder makes. It
  was `-std=c++11`.
- `unstripifyBound` of fewer indices than a triangle has is 0. It wrapped.

### Security

Each of these is in 0.3.0 and every release before it. Upstream asserts what
it needs, and where its asserts are compiled out, in ReleaseFast and
ReleaseSmall, a call that was not refused reads or writes out of bounds. An
argument from an untrusted mesh reaches them.
- `optimizeMeshlet` and `optimizeMeshletLevel` took more vertices or
  triangles than a meshlet holds, and wrote past tables on the stack.
  `computeMeshletBounds` did for triangles.
- `extractMeshletIndices` took a cluster of more different vertices than a
  meshlet holds, and wrote past `vertices`.
- `opacityMapCompact` checked none of `levels`, `offsets` and `omm_indices`,
  and read or wrote where they said. Entries that shared bytes made it write
  past `data`.
- `opacityMapRasterize` never compared the texture's bytes with its width,
  height, stride and pitch, and read past them.
- `simplifyWithAttributes`, `simplifyWithUpdate` and `simplifyPoints` never
  compared the attributes' or the colors' length with their stride and the
  vertices, and read past them; `simplifyWithUpdate` wrote past them too.
- `simplify` and its two variants passed on an option bit no option names. One
  makes upstream write to the vertices, which `simplify` takes as const, and
  one makes it return indices past them.
- `generateVertexRemapMulti`, `filterIndexBufferMulti` and
  `generateShadowIndexBufferMulti` took streams as bare pointers, which
  nothing could check.
- `remapVertexBuffer` panicked in every build on a mesh with no indices,
  whose remap table maps every vertex nowhere.
- `spatialClusterPoints` with a `cluster_size` of 0 divided by it.
- An output that shared memory with an input was taken by every call.
  `generateVertexRemap` and its two variants, `optimizeVertexFetchRemap` and
  `stripify`, given one buffer for both, and `optimizeVertexCache` and
  `optimizeVertexCacheStrip`, given two that overlap, read or wrote out of
  bounds. `unstripify` gave a wrong list.

## [0.3.0] - 2026-10-25

### Breaking

- Every precondition the idiomatic layer held with `std.debug.assert` is
  checked in every build and refused with a named error from
  `zmeshopt.Error`: `NotTriangles` for an index buffer that is not
  whole triangles, `BufferTooSmall` for a destination shorter than its
  bound, `LengthMismatch` for slices whose lengths the contract ties
  together, `OutOfRange` for a parameter outside upstream's range. An
  assert is undefined behaviour in ReleaseFast and ReleaseSmall, where
  upstream's own asserts are compiled out too, so a short buffer was a heap
  write there. The functions that check return an error union.
- Every call that takes indices with a count of what they index refuses an
  index at or past it with `error.OutOfRange`, and the frame
  (`.index_out_of_range`) carries the first one's position in `at`.
  Upstream reads or writes at each index and only asserts the bound, so in
  ReleaseFast and ReleaseSmall a bad index from an untrusted mesh was an
  out-of-bounds access. This covers the meshlet-local indices
  (`optimizeMeshlet`, `optimizeMeshletLevel`, `computeMeshletBounds`) and
  `remapVertexBuffer`'s table, whose entries must fit `destination` or be
  unused (`~0`): its destination was not checked at all.
  `analyzeVertexFetch` and `optimizeVertexFetchRemap` take a `*Failure` and
  return an error union, and `remapIndexBuffer` without indices checks the
  remap table holds `destination.len` entries.
- `quantizeFloat`, `quantizeUnorm` and `quantizeSnorm` take `bits` at
  compile time, and a count outside the range is a compile error.
- The decoders take their bytes as `zmeshopt.Encoded`, aegis's mark for
  input from outside the program, and a `*zmeshopt.Failure` as their last
  argument: a refusal pushes a `zmeshopt.Frame` naming the call and the
  reason, upstream's three decoder results (`header`, `truncated`,
  `mismatched_end`) told apart. `decodeIndexVersion` and
  `decodeVertexVersion` take `Encoded` too.
- Every call that can refuse takes a `*zmeshopt.Failure` as its last
  argument and returns `zmeshopt.Error`, one set for the whole layer: a
  refusal pushes one frame naming the call and the check, so the caller
  learns which call refused and why without an error set per module. The
  codecs' `EncodeError` and `DecodeError` are gone; `Malformed` is in
  `zmeshopt.Error`.
- `installZigAllocator` is `setAllocator`, taking the `std.mem.Allocator`.
  The raw hook and its `AllocateFn` and `DeallocateFn` are under
  `zmeshopt.c` alone, so the flat namespace has one way to set the
  allocator.
- `decodeMeshlet` and `decodeMeshletRaw` take the vertex and triangle
  counts apart from their output slices, which must have the room the
  decoder writes; see Fixed.

### Added

- An interop test against zcgltf 0.2.0: an `EXT_meshopt_compression` asset
  through every mode and the exponential filter, encoded here, parsed by
  zcgltf, decoded here into its views, and read back through cgltf's
  accessors.
- A bench, `bay dev bench`: simplification, meshlets, coverage, vertex
  cache order and both decoders, each through the idiomatic layer and
  against the same upstream work looped in C (bench/baseline.c). The
  calls the idiomatic layer routes through src/abi_shim.c get a third row
  looping the forwarder from C, so the hop alone is the difference of two
  rows. The gate runs every row once.

### Changed

- The documentation is README.md and docs/design.md, which holds what
  BINDING.md, UPSTREAM.md and the pages under docs/ held, and is the vendor
  record the vendor check reads. It documents the process-wide codec
  versions upstream holds in globals.
- Builds on Zig 0.17.0, which `build.zig.zon` now requires. The ABI
  cross-check reads the vendored header through the build's translate-c
  step, since 0.17 removes `@cImport`, and walks the 0.17 reflection lists.
- The development gate is preflight's, run with `bay test`: formatting,
  structure layers, lint, documentation drift, the tests under the C
  sanitizer, without it and with the scalar kernels, the shared library, the
  C smoke test, the examples and a consumer build. Every check that was a
  shell script is a Zig program or a test.
- The ABI guard (`src/testing/abi.zig`) returns what drifted instead of
  stopping the build at the first comparison, so its drift proofs are
  ordinary comptime tests, one per kind of drift, that run on every target
  the gate compiles for instead of rewriting the tree and rebuilding. The
  canaries move to `src/testing/canary.zig`, with a test that a mirror
  echoing a wrong value is caught.
- The vendored tree is compared byte for byte against upstream fetched by
  URL and hash at the commit the vendor record names, and `build.zig`'s
  translation units are held to it in both directions.

### Removed

- `ci/*.sh`, `tools/` and `tests/consumer`. The consumer build is
  preflight's consumer check over `ci/consumer.zig`; the C consumer is the C
  smoke test, which links the same artifact.
- `docs/` from the package's paths: no consumer's build reads it.

### Fixed

- `decodeMeshlet` passed each output slice's length as its count, and the
  decoder writes whole words (`meshoptimizer.h:340-342`): an exact-size
  slice of 16-bit references or 3-byte triangles with an odd byte count
  was written past its end under the SIMD decoder, measured by the new
  fuzz target's guard words. `decodeMeshletRaw` had the same shape, its
  outputs rounded up to groups of 4 (`meshletcodec.cpp:874-883`). Both
  now refuse outputs without that room.
- An allocation the Zig allocator set for upstream refused
  came back to upstream as null, which upstream stores and uses unchecked
  (`meshoptimizer.h:1183-1185`): undefined behaviour. It now stops the
  program with a panic naming the size refused and why upstream cannot take
  it. The adapter's unreachable branches stop in every build through
  `aegis.assert.never`, and aegis is a dependency.

## [0.2.0] - 2026-09-04

### Fixed

Precondition fixes only. No signature, ABI or behaviour change for a caller
that was already inside the C contract; a caller that was outside it now gets
a named panic in safe builds where it used to get an upstream abort, a wrong
answer, or a heap write.

- `contract.checkVertex` enforced three of upstream's four stride rules and
  had no way to state the fourth: every position-taking entry point asserts a
  stride of at most `256` bytes, so a vertex struct over that compiled clean
  and aborted inside the C library. It is a `@compileError` now, as the
  vertex codec's own ceiling always was.
- The entry points that read a vertex as opaque bytes rather than as leading
  floats — the remap generator and applier, the fetch optimizer, the fetch
  analyzer — never went through a contract at all, though upstream bounds
  their `vertex_size` at both ends too. `contract.checkVertexSize` states
  that rule: no stride clause, because these read whole vertices.
- The equality-key entry points took a `key_bytes` bounded only against the
  vertex, not against upstream's own `1` to `256`, and their multi-stream
  siblings accepted an empty stream list, a zero-byte key and a key wider
  than the stride it is read at. `streamsSupported` now states the whole
  rule for the three of them.
- The meshlet builders' shared gate kept only the upper half of upstream's
  two-sided limits, so a `max_vertices` of `0`, `1` or `2` and a
  `max_triangles` of `0` reached a builder that cannot fit one triangle. The
  limits are a predicate (`withinMeshletLimits`) rather than a run of
  asserts, because the same contract gates five entry points and a partial
  copy of it was the defect.
- `buildMeshletsBound` forwarded its arguments unchecked, which is the one
  place that cannot: upstream divides by `max_vertices - 2`, so `2` is a
  divide by zero and less than that wraps, and a caller sizes an array from
  whatever comes back. It states its own preconditions now.
- The gate never saw the `meshlets` array at all — the one meshlet
  destination whose size is a computed bound rather than a length upstream
  can derive — so an undersized one was a heap write inside the C builder,
  before the wrapper's slice-out could notice. It is asserted against the
  bound, taken with `min_triangles` for the flexible builders as the header
  requires.
- Whole-mesh index buffers are asserted to be whole triangles wherever
  upstream asserts it, instead of only where a wrapper happened to divide by
  3: the builders, simplifiers, cache and overdraw optimizers, stripifier,
  spatial sort, adjacency, tessellation, provoking, shadow and filter index
  generators, tangent generator, analyzers, opacity measurement, cluster
  bounds and the index codec.

## [0.1.1] - 2026-09-03

### Fixed

Documentation and gates only. The library, its ABI and its behaviour are
unchanged from 0.1.0, so an upgrade is a re-pin and nothing else.

- Three claims the tree did not support are corrected: the C smoke test was
  described as running against the counting allocator, which lives in
  `src/memory.zig` and which that test never installs; the struct-return
  miscompile was scoped to the self-hosted backends, while the first
  shim-carrying CI run measured it under LLVM too; and the drift proof's
  four vendored-header mutations were counted as three.
- `ci/measurements.sh` re-derived the generated numbers and compared them,
  but the comparison sat below the `--kv` and `--markdown` exits, so it had
  never run in CI. It runs before the output now. It has never disagreed.
- The C smoke test was compiled with `libs/meshoptimizer` on its include
  path as well as the installed header, so "proves the installed header"
  was not what it proved. The extra path is gone; `linkLibrary` propagates
  what `installHeader` publishes, and `zig build test-c` passes on both.
- Smaller: the retirement gate named as `src/abi_canary_test.zig` rather
  than `src/shim.zig`, `MESHOPTIMIZER_VERSION` cited at its real line, the
  number gate's two blind spots written down, what only the hosted matrix
  covers stated instead of implied, and `.gitignore` covering the `.bak`
  the drift script leaves when interrupted.

## [0.1.0] - 2026-09-02

### Added

First release. Complete bindings for meshoptimizer v1.2 — every function the
header declares, the experimental surface included — with:

- Hand-written externs (`src/c/*.zig`, one module per header region) proved
  against the vendored header by a comptime reflective cross-check
  (`src/abi_check.zig`) whose reverse sweep makes completeness a build
  property, and whose own vigilance is proved by `ci/check-abi-drift.sh`.
- An idiomatic slice-based layer over all of it: counts derived from slice
  lengths, `comptime`-typed vertex streams, error unions for the codec
  conventions, and a Zig-allocator adapter for upstream's process-global
  allocation hook.
- An ABI shim (`src/abi_shim.c`) for the two caller shapes Zig 0.16.0 was
  measured miscompiling — a float after more than 6 integer-class parameters
  (self-hosted x86-64 backend), and the all-float `CoverageStatistics`
  return (the LLVM backend too, on both ABIs measured returning it in
  registers).
  The affected functions cross through clang-compiled forwarders on every
  backend, because a wrong argument must be impossible to ship, not merely
  detected. Canaries (`tests/abi_canary.c` + `src/abi_canary_test.zig`)
  hard-assert the shim path bit-exact everywhere, and a toolchain watch
  asserts the raw shapes stay broken where measured — a fixed backend turns
  the suite red with "retire the shim" as the meaning.
- A consumer package (`tests/consumer/`) driving the module and the C artifact
  the way a downstream `b.dependency` does, examples that are built AND run,
  generated README numbers, and the family CI matrix.

[Unreleased]: https://github.com/pedronaugusto/zmeshopt/compare/v0.4.0...HEAD
[0.4.0]: https://github.com/pedronaugusto/zmeshopt/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/pedronaugusto/zmeshopt/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/pedronaugusto/zmeshopt/compare/v0.1.1...v0.2.0
[0.1.1]: https://github.com/pedronaugusto/zmeshopt/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/pedronaugusto/zmeshopt/releases/tag/v0.1.0
