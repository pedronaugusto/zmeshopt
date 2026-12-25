# zmeshopt design

zmeshopt binds meshoptimizer, a C++ mesh optimization library with a pure C
interface, for Zig. Its facts are here: how it is built, what upstream does
that it cannot change, and how each claim is checked.

## Layers

Thinnest first, each importing only the ones before it (`ci/layers.zig` is
the map the gate holds):

1. **The externs**, `src/c/*.zig`: one module per region of
   `meshoptimizer.h`, in header order, mirroring every type and function the
   header declares. `src/c.zig` lists them as `modules`, the list the ABI
   check walks.
2. **The forwarders**, `src/shim.zig` over `src/abi_shim.c`: the caller-shape
   seam described under [The ABI shim](#the-abi-shim). `extern fn` appears in
   these two layers and in the test-only `src/testing/` alone.
3. **The contracts**: `src/check.zig`, the boundary's checks;
   `src/failure.zig`, what a refusal leaves for the caller; and
   `src/contract.zig`, the compile-time vertex rules.
4. **The idiomatic layer**, one file per area (`src/remap.zig`,
   `src/simplify.zig`, ...): slices, checked preconditions and refusals,
   plus the allocator adapter (`src/memory.zig`) and the C++-only quantize
   helpers reimplemented in Zig (`src/quantize.zig`).
5. **The bindings**, `src/zmeshopt.zig`: everything above re-exported flat
   under upstream's name minus `meshopt_`, and `zmeshopt.c` for the raw
   surface.

The library is upstream's translation units, listed in `build.zig` rather
than globbed, plus `src/abi_shim.c`, linked statically. The Zig module
compiles no C, and depends on aegis for its refusal frames and its mark for
untrusted input. There are no build options: what a consumer gets is one
library, and the development build compiles the variants the tests need (the
C++ under Zig's undefined-behaviour sanitizer, whose runtime only a sanitized
compilation links, and upstream's scalar kernels, `MESHOPTIMIZER_NO_SIMD`,
which change code generation and no type's layout).

`MESHOPTIMIZER_NO_WRAPPERS` is always defined: it drops the header's C++
template wrappers, which re-spell functions the C interface already exports.
No configuration macro changes a type's layout, so there is no configuration
a caller and the library could disagree about.

## The upstream

| | |
|---|---|
| Source | <https://github.com/zeux/meshoptimizer> |
| Version | 1.3 (`MESHOPTIMIZER_VERSION 1030`) |
| Tag | `v1.3` |
| Commit | `9e1f07b159d3cb777f1c67ed31fc11fd117986f4` |
| Commit date | 2026-09-25 |
| License | MIT, Arseny Kapoulkine; `THIRD-PARTY-NOTICES.txt` has the notice |

meshoptimizer is a dependency in `build.zig.zon`, pinned by commit and by the
hash of its contents, so what compiles is upstream at that commit and nothing
else. Nothing is patched. `build.zig` compiles every translation unit of
upstream's `src/` and installs its one public header.

### Moving to a new release

1. Re-pin the dependency at the new tag's commit (`bay add --name meshoptimizer
   "git+https://github.com/zeux/meshoptimizer#<commit>"`) and update
   the table above.
2. Bring `meshopt_sources` in `build.zig` in line with upstream's `src/`. A
   unit left out leaves the functions it defines undefined, and the tests that
   call them do not link.
3. `bay test`. The ABI check fails over any signature, layout or flag that
   changed, and over a header function no extern binds.
4. Re-read [What upstream does](#what-upstream-does-and-what-zmeshopt-does-about-it)
   and update what changed with the binding.

## What upstream does, and what zmeshopt does about it

**Exported functions that are not in the header are not bound.**
`meshopt_simplifyEdge` (`src/simplifier.cpp`) and
`meshopt_optimizeVertexCacheTable` (`src/vcacheoptimizer.cpp`) have
external linkage and no declaration in `meshoptimizer.h`; the second takes a
`meshopt::VertexScoreTable*`, a C++ type, so it is not C-callable. They are
upstream's internal seams under the public functions. The header is the
contract, and the binding stops at it.

**Two helpers exist only as C++ inline functions.** `meshopt_quantizeUnorm`
and `meshopt_quantizeSnorm` sit behind `#ifdef __cplusplus`
(`meshoptimizer.h`), so there is no symbol to bind and a C host
never had them. `src/quantize.zig` reimplements both operation for
operation; `ci/coverage.zig` reads the header's inline helpers and requires
each to have a Zig declaration and a test on record.

**The experimental surface is marked, not separated.**
`MESHOPTIMIZER_EXPERIMENTAL` expands to `MESHOPTIMIZER_API`
(`meshoptimizer.h`), and upstream reserves the right to change those
functions between minor versions. They are bound, and each carries the
marker in its doc comment.

**Upstream asserts its preconditions, and its asserts compile out.** A
short destination or a count that is not whole triangles is an `assert` in
upstream's C++. The library is built in the mode the consumer asks for, and
the asserts are in it in Debug and ReleaseSafe and gone in ReleaseFast and
ReleaseSmall, where the call then writes past the buffer. A test in
`src/testing/canary.zig` measures that in the mode the C++ is built in, by
calling upstream with a count its first assert refuses. zmeshopt checks each
precondition before the call, in every build; see [Refusals](#refusals).

**Three settings are process-wide.** Upstream holds them in globals, so
setting one changes every later call in every thread, and none may be set
while another thread calls in:

- the allocator hook, `meshopt_setAllocator` (`meshoptimizer.h`), with
  no way to read the previous hooks back; see
  [The caller's resources](#the-callers-resources). Its calling convention
  is a macro, `MESHOPTIMIZER_ALLOC_CALLCONV`: `__cdecl` under MSVC, empty
  elsewhere (`meshoptimizer.h`), which on x86-64 is the one convention
  either way;
- the index codec version every encode writes, `gEncodeIndexVersion`
  (`indexcodec.cpp`), which `encodeIndexVersion` sets;
- the vertex codec version every encode that names none writes,
  `gEncodeVertexVersion` (`vertexcodec.cpp`), which
  `encodeVertexVersion` sets; `encodeVertexBufferLevel` takes a version per
  call instead.

**A decoder reads bytes from anywhere, and says why it refused.** The index,
vertex and meshlet decoders return `-1` for a header that is not theirs or a
version newer than they read, `-2` for bytes that end before the encoding
does, and `-3` for an encoding that does not end where the bytes do
(`indexcodec.cpp`, `vertexcodec.cpp`,
`meshletcodec.cpp`). The frame a refusal pushes names which.

## Refusals

Every call that can refuse takes a `*zmeshopt.Failure` as its last argument
and returns `zmeshopt.Error`, one set for the whole layer: `NotTriangles`,
`BufferTooSmall`, `LengthMismatch`, `OutOfRange` and `Overlap` from the
boundary's checks, and `Malformed` for encoded bytes upstream would not decode. A
refusal pushes one `zmeshopt.Frame`, the call (`Call`, upstream's entry point
in snake case) and the reason (`Reason`), so the caller learns which call
refused and why. `Failure` is aegis's `err.Context`, which keeps four frames
and marks a fifth as truncated.

Every call that takes indices with a count of what they index refuses an
index at or past it with `OutOfRange`, the frame's reason
`index_out_of_range` and its `at` the first such index's position. Upstream
reads or writes at each index and only asserts the bound, and index buffers
come from meshes the program did not make. The check finds the largest index
in one pass and looks for the position only when it refuses; the bench's
`vertex_cache_zig` and `vertex_cache_raw` rows are the same call with and
without it. A remap table's unused entries (`~0`) map nowhere and are
skipped.

Upstream reads and writes as if every array were memory of its own, and asserts
nothing where two meet: an output over the indices has it read an index it has
just written, and go where that says. Every call that writes passes all its
slices to `failure_.apart`, which refuses an output that shares a byte with an
input or another output. The one exception is an output at the very address of
the first input, for the calls `failure_.inPlace` lists as working in place, by
a copy upstream makes or by reading each element before it is written. That
switch names every call, so a new one does not compile until it has been read
for this, and a test reads the sources for a slice `apart` was not told of.

**Every assert upstream makes has an answer on record.** `ci/asserts.zig`
reads the asserts of upstream's public functions from the pinned source and
holds each to a row: the test that sees the call refused, or the check or the
type that keeps it from happening. An assert with no row fails the gate, so an
upgrade that brings one is met before it ships; so does a row whose assert is
gone, a row whose test or declaration does not exist, and a line or a function
the reading cannot place. It reads public functions alone. What a private one
asserts follows from them, and is run rather than read: the property below
calls every public function with upstream's asserts compiled in.

**Some refusals are wider than upstream's asserts.** An options mask is
refused with any bit set that no option names, since upstream reads one of
them as leave to write to the vertices and another to mark the indices it
returns, and asserts against the first alone. `opacityMapCompact` asks that
`data` hold the sum of its entries' sizes: upstream writes each entry behind
those it kept before it knows whether to keep it, so entries that share bytes
run past the end with every assert satisfied. And an output that shares any
byte with the indices of a strip is refused, where upstream asserts that they
do not start at one place.

**A position is refused where upstream's arithmetic would overflow.** Upstream
scales a mesh into a grid and converts the result to an integer, which C++
leaves undefined for a float no integer holds: a coordinate that is not
finite, or one so far out that a difference squared is not. Upstream clamps
what comes out, so nothing is read out of bounds, and nothing is right either.
Each call that computes with positions refuses a coordinate past `1e18`, naming
the vertex, and each that divides by an extent refuses one below `1e-30` that
is not 0. Where upstream
reads only the vertices the indices name, so does the check, one read for each
index: the three meshlet builders, the simplifiers with `sparse`,
`partitionClusters`, `spatialSortTriangles` and the bounds of one cluster. A
program that makes such a call for each cluster of a mesh does not read the
mesh once for each, and a vertex no index names, whatever is in it, refuses
nothing. The other calls compute with every vertex, named or not.

The simplifiers with `sparse` divide by the extent of the vertices the indices
name (`simplifier.cpp:565`), and are held to that. The meshlet builders,
`partitionClusters`, the bounds of a cluster or a sphere, `optimizeOverdraw`,
`generateNormals` and `generateTangents` divide by none and convert no position
to an integer, so they take points as near to each other as floats can be.

`spatialSortTriangles` is held to the extent of the triangles' centroids and
not of their vertices, since upstream sorts the centroids and divides by that
(`spatialorder.cpp:52`): the six orders of one triangle have centroids that
differ by their rounding alone. The check computes each centroid as upstream
does. The sanitized tests compile the C++ with `float-cast-overflow` besides,
which Clang leaves out of its undefined-behaviour checks, so a conversion of a
float that no integer holds stops them.

The limit is this package's, not upstream's, which states none. The largest
sum upstream makes of coordinates and then relies on is the squared distance of
two points (`clusterizer.cpp:345`): at `1e18` it is at most
`3 * (2 * 1e18)^2 = 1.2e37`, and a float ends at `3.4e38`. That holds to
`5.3e18`, and the limit is the power of ten below. A coordinate of exactly
`1e18` or `-1e18` is taken, and a test makes every such call with one; the next
float past it is refused. A triangle's area (`clusterizer.cpp:226`) takes the
fourth power of an edge and overflows from an edge of about `4e9` on. Upstream
then takes the triangle to face no way (`:227`), so on a mesh that large the
calls that weigh by area give a valid order or cluster and a poor one: scale
the mesh down first.

The octahedral and the color filter divide by what an element holds, and an
element of zeros from a hostile stream makes that infinite. The vector kernels
have an answer for it and the scalar ones, which a target without them runs,
have none in C++. `decodeFilterOct` and `decodeFilterColor` refuse the element
on every target, so that all of them take the same streams.

A stream of the multi-stream calls is a slice with a key size and a stride, so
each can be held to the vertices it must have; upstream takes a pointer.

The decoders take their bytes as `zmeshopt.Encoded`, aegis's mark for input
from outside the program, so a parser of untrusted bytes is visible in its
signature. The meshlet decoders take their counts apart from their output
slices, which must have the room upstream writes: it writes whole groups of
four bytes, so each output is its count's bytes rounded up to four.

Two tests in `src/failure.zig` read every module as it is compiled: every
frame pushed inside a public function names that function, and no module
returns one of the set's errors without pushing a frame, nor makes a
`Failure` of its own outside a test.

## Security

An untrusted mesh is refused or computed with inside its own memory, as above.
**Its time is not bounded by its length.** That is upstream's, and nothing here
changes it: a mesh made for it costs its length squared. Measured 2026-12-23 on
upstream's C++ alone, from 2,048 to 16,384 triangles, where time in step with
the length grows 8 times:

- **Keys that collide in a hash table.** The tables probe one entry after
  another, and their hashes are known. `generateVertexRemap` took 97 times as
  long, `simplify` 68 and `simplifyPrune` 92; `generatePositionRemap`,
  `generateShadowIndexBuffer`, `generateAdjacencyIndexBuffer` and
  `generateTessellationIndexBuffer` 69 to 83. No two of the positions were
  equal.
- **A fan, every triangle round one vertex.** `optimizeVertexCache` took 56
  times as long, `simplify` 35 and `buildMeshlets` 94.
- **Triangles that share no vertex and lie on one point.** `generateTangents`
  took 65 times as long, 7 seconds at 16,384, and `buildMeshlets` and
  `buildMeshletsFlex` 57 and 55. For these two it is enough that the triangles
  have one centre.

A program that takes meshes from outside bounds the triangles of one call, or
runs it where it can be stopped: no call here can be cancelled.

## The caller's resources

zmeshopt holds no state of its own. Upstream allocates temporaries through
one process-wide hook, by default `operator new` and `delete`.
`setAllocator` routes them through a `std.mem.Allocator`. It is process-wide
because the hook is, and permanent because upstream cannot report the
previous hooks, so a restore could only pretend; set it once at startup,
before other threads call in. The raw hook stays under `zmeshopt.c` for a
host managing the hooks itself.

Upstream frees with `deallocate(ptr)` and no size, and a Zig allocator
needs the size back, so `src/memory.zig` stores a 16-byte header ahead of
each block holding its total size. The header keeps the block 16-aligned, so
no alignment upstream assumes is lowered. It is correct whatever order
upstream frees in (its own `meshopt_Allocator` frees last-in first-out, and
the adapter does not rely on it). Upstream uses every allocation unchecked
(`meshoptimizer.h`), so an allocator that refuses ends the program
with a panic naming the size rather than handing upstream a null. To refuse
instead would take a patch: every function that allocates would check each
allocation and need a way to say so, which most return types have no room for.
The suite drives the seam through a counting allocator and requires every
allocation to be freed.

## The ABI check

The externs are hand-written, so nothing in either compiler checks that they
still agree with the header, and a `size_t` narrowed to `c_int` links
cleanly and corrupts. `src/testing/abi.zig` checks it at compile time. The
development build translates `src/abi_shim.h`, which includes the installed
header (`meshoptimizer_h`, on the test module only), and the check walks
`src/c/` against it by reflection:

- every struct field paired by name with its offset, so two same-sized
  fields swapped are caught though every offset holds;
- every scalar's size, alignment, signedness and kind, an enum or mask by
  its backing integer;
- every function's arity and signature, callbacks signature-deep, and each
  pointer by what it points to and whether that may be written;
- every enumerator and every mask bit rebuilt from the type's
  `upstream_prefix` and the PascalCased field name, and compared by value;
- `src/shim.zig` against the forwarders' prototypes, both ways.

The sweep runs both ways: a function the header declares that no extern
binds fails the build, and so does an enumerator no type names, so binding
every function and every option is a build property. Floors
on the counts keep a sweep that matched nothing from passing. Every
comparison returns what drifted rather than stopping the build, so the
check's own vigilance is proved by tests that hand it one drift each (fields
swapped, a callback parameter widened, a parameter dropped or widened, a
pointer to another type or to what the other side does not write, an
enumerator renumbered or gained, an enum narrowed, mask bits exchanged or renamed, a
header field added, retyped signed or retyped int, a header function no
extern binds or one deleted, a helper named like an export, a shim extern
widened, a forwarder no extern binds) and require it to name the drift. They
are comptime tests, so they hold on every target the gate compiles for, each
with the header laid out for that target. The check and its drift proofs
are a near-copy of zcgltf's.

## The ABI shim

Two caller shapes upstream's interface requires were measured miscompiled by
Zig 0.16.0 in this package's hosted CI (2026-09-02): an `f32` argument after
more than six integer-class parameters arrived as 0 on x86_64-linux under
the self-hosted backend, and the all-float 16-byte
`meshopt_CoverageStatistics` returned by value arrived garbled on
x86_64-linux under both backends and on aarch64-macos under LLVM. Windows
measured exact throughout: its interface returns that struct through a
hidden pointer.

So the functions with those shapes (`meshopt_analyzeCoverage`, and every one
with a late float) cross through `src/abi_shim.c`: forwarders
compiled by clang that take the floats first and return the struct through
an out-parameter, then call upstream. The idiomatic layer calls them on every
backend, so there is one path, tested everywhere. The raw externs stay under
`zmeshopt.c` for a caller who wants the C contract verbatim, and calling
one of these through it reproduces the miscompile where it exists;
`ci/coverage.zig` names each as rerouted.

`src/testing/canary.zig` holds the seam. Its shim canaries pass known values
through C mirrors of the forwarders' shapes and require each to arrive
exactly, on every backend. Its toolchain watch passes them through mirrors of
the raw shapes, against a verdict table per backend and operating system:
where a pair was measured exact it requires exact, where it was measured
broken it requires the miscompile still to be there, so a Zig release that
fixes a backend fails the watch and the shim is retired rather than kept.
The ABI check pins the counts of both shapes, so a release that brings a
new one is refused until the shim covers it.

**On Zig 0.17 the late float is fixed and the struct return is broken on
aarch64 alone.** Measured by the watch in this package's hosted CI and its
Windows gate:

| | late float | struct return |
|---|---|---|
| x86_64-linux, self-hosted backend | exact (0.17.1, 2026-12-22) | exact (0.17.1, 2026-12-22) |
| x86_64-linux, LLVM | exact | exact |
| x86_64-windows, both backends | exact | exact |
| aarch64-linux, aarch64-macos, aarch64-windows, LLVM | exact | broken |

One defect accounts for the broken cell: the C ABI classifier does not look
through array fields. `{ [3]f32, f32 }` is a homogeneous aggregate of four
floats; four scalar `f32` fields classify correctly on every backend and
version measured here. Zig's own `test/c_abi/main.zig` opens
`test "struct [3]f32"` by skipping aarch64 among others (read 2026-09-03).

The shapes the shim itself uses (a leading float, an out-parameter) give the
classifier nothing to get wrong. The aarch64 struct return keeps
`analyzeCoverage` rerouted until the classifier handles array fields there.
The late-float forwarders have no measured pair left to work around, so
they can be retired, in a change of their own.

## Binding conventions

The check pairs the two sides by name, so a name off convention fails the
build:

| Zig | C |
|---|---|
| extern `meshopt_simplify` | `meshopt_simplify` |
| type `Meshlet` | `meshopt_Meshlet` |
| `EncodeExpMode.separate` | `meshopt_EncodeExpSeparate` |
| `SimplifyOptions.lock_border` | `meshopt_SimplifyLockBorder` |

Upstream's option enums are anonymous, so a mask is a `packed struct` of
bools whose `upstream_prefix` plus each PascalCased field name rebuilds the
enumerator it is checked against.

The idiomatic layer's rules:

- **Counts come from slices.** Where the C contract fixes a buffer's length
  (a remap generator's `destination` has one entry per vertex), the wrapper
  takes the slice and derives the count. Where it cannot (a scratch buffer
  sized by a `Bound` function), the wrapper checks the slice against the
  bound and the doc comment gives the formula.
- **Vertex streams are `comptime V`.** A wrapper over per-vertex data takes
  `comptime V: type` and `[]const V`; the stride is `@sizeOf(V)`.
  `src/contract.zig` refuses at compile time a `V` that cannot carry the
  leading floats upstream reads, or whose size exceeds the stride ceiling
  every entry point asserts.
- **A precondition is carried over whole.** Where upstream asserts a range,
  the wrapper checks both ends; where it asserts whole triangles, so does
  every wrapper that takes an index buffer. A parameter whose range is known
  at compile time, such as the quantize helpers' bit counts, is a
  compile-time parameter and the range a compile error.
- **Answers stay values.** A refusal is an error with a frame; a count, a
  bound or a statistic is returned. Codec versions are enums.
- **In-place aliasing is documented where upstream allows it** (the cache,
  overdraw and fetch optimizers), with the upstream line that shows it.

A new function is an extern in its region module, a wrapper in its area, a
flat re-export, and a test that pins a value; `ci/coverage.zig` fails an
extern no wrapper calls and no excuse names.

`build.zig.zon`'s version is the version's one home; `version()` reports it
through the build's options module.

## EXT_meshopt_compression

zmeshopt handles no file format. A glTF document carrying
`EXT_meshopt_compression` needs a parser for its buffer views, and the host
decodes each compressed view by its mode and filter with this package's
decoders. `tests/interop.zig` runs that against zcgltf, a dev
dependency: zmeshopt encodes a mesh through every mode the extension
defines and the exponential filter, zcgltf parses an asset whose buffer
views carry the streams, zmeshopt decodes what cgltf's metadata points at
into each view's data, and cgltf's accessors read back the exact values
encoded.

## The bench

`bay dev bench` times simplification, meshlets, coverage, vertex cache order
and both decoders through the idiomatic layer (`bench/binding.zig`), against
the same upstream work looped in C (`bench/baseline.c`), through shakedown in
ReleaseFast. The three calls the idiomatic layer routes through the shim get
a third row looping the forwarder from C, so the hop alone is the difference
of two rows that differ in nothing else; `vertex_cache_raw` calls the extern
`optimizeVertexCache` wraps, so the index range check is the difference of
two Zig rows. The C twin takes floats first, as
the shim spells them, so no row crosses a shape the shim exists for. The
gate runs every row once; timings are evidence, never a correctness gate.

## Testing

`bay test` runs preflight's gate: formatting, the layer map, glint with the
gated rules, the documentation regions, test imports, package paths, the
version and the changelog, a fuzz target for every parser of untrusted
input, the checks in `ci/`, a consumer build with fetching off, then the
suite four times, against the C++ under Zig's undefined-behaviour
sanitizer, without it, with the scalar kernels under the sanitizer, and in
ReleaseFast, where upstream's asserts are gone:

- the ABI check and its drift proofs, and the canaries;
- behavioural tests per area that pin values (cache statistics,
  simplification error bounds, codec round trips) rather than that a call
  returned; index codec round trips compare triangles rotation-normalized,
  since the codec may rotate a triangle's corners;
- refusal tests that pin the error, and for the codecs the frame;
- the property in `src/testing/arguments.zig`: every public function, called
  with arguments of which any may be wrong, answers with no frame or refuses
  with one. Each slice it is given ends at a page no access may touch and
  begins after guard bytes, so a read or a write past either end is seen in
  ReleaseFast as much as in Debug, where upstream's asserts see the rest. A
  public function it does not call fails the build;
- the fuzz properties in `src/testing/fuzz.zig`, one per decoder and codec
  version reader: whatever bytes arrive and whatever counts are asked for, a
  decoder decodes with no frame or refuses with one, and guard words after
  every destination survive. Under `bay fuzz` Zig's fuzzer drives the same
  properties;
- the C smoke test, which includes `<meshoptimizer.h>` through the
  artifact's installed header with no Zig in the picture, the examples, built and run, the interop test with zcgltf, and
  the bench, each row once.

The development build reaches zmeshopt as a dependency, so the artifact,
header and module tested are the ones a consumer gets. README.md's counts
are generated by `ci/measurements.zig` (`bay dev measurements`), and
`ci/numbers.zig` refuses a number written by hand in a document unless it
says why it cannot go stale. A count proves presence, not correctness: the
ABI check and the behavioural tests hold correctness, and `ci/coverage.zig`
the idiomatic layer's reach, one extern at a time.

## Contributing

- Upstream is compiled verbatim. Behaviour zmeshopt needs that upstream lacks lives in `src/`, and a
  fix to upstream belongs upstream.
- New source files are added to the explicit lists in `build.zig`; there
  are no globs, so nothing starts compiling by accident.
- Comments state contracts, not narrative; `ci/comments.zig` holds the
  register and the block caps.
- `bay test` is the bar, and the gate is the same in CI.
