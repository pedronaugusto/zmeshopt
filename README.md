# zmeshopt

Zig bindings for [meshoptimizer](https://github.com/zeux/meshoptimizer), a
mesh optimization library: indexing and remapping, vertex cache, overdraw and
fetch optimization, simplification, index, vertex and meshlet compression,
meshlet building, and the analyzers that measure the results.

## Usage

The block below is [`examples/usage.zig`](examples/usage.zig), which the tests
build, run and compare the output of; the gate fails if this copy has drifted
from it. [`examples/pipeline.zig`](examples/pipeline.zig) goes on: overdraw and
fetch order, meshlets with their bounds, and both buffers compressed.

<!-- BEGIN GENERATED zig build docs -- usage -->
```zig
const std = @import("std");
const zmeshopt = @import("zmeshopt");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    var failure: zmeshopt.Failure = .{}; // which call was refused, and why
    // 32 by 32 quads as loose triangles: three corners each, mostly shared.
    var corners: [32 * 32 * 6][3]f32 = undefined;
    const quad = [6][2]usize{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
    for (&corners, 0..) |*corner, i| {
        corner.* = .{ @floatFromInt((i / 6) % 32 + quad[i % 6][0]), @floatFromInt(i / 6 / 32 + quad[i % 6][1]), 0 };
    }

    // Each place once, and the triangles as numbers of them.
    const remap = try arena.alloc(u32, corners.len);
    const unique = try zmeshopt.generateVertexRemap([3]f32, remap, null, &corners, &failure);
    const vertices = try arena.alloc([3]f32, unique);
    const indices = try arena.alloc(u32, corners.len);
    try zmeshopt.remapVertexBuffer([3]f32, vertices, &corners, remap, &failure);
    try zmeshopt.remapIndexBuffer(indices, null, remap, &failure);

    // The order a vertex cache likes, and what a flat floor needs of them from afar.
    try zmeshopt.optimizeVertexCache(indices, indices, vertices.len, &failure);
    const far = try zmeshopt.simplify([3]f32, try arena.alloc(u32, indices.len), indices, vertices, 0, 0.01, .{}, &failure);
    var stdout = std.Io.File.stdout().writer(init.io, &.{});
    try stdout.interface.print("{d} corners, {d} vertices; {d} triangles, {d} from afar\n", .{ corners.len, unique, indices.len / 3, far.indices.len / 3 });
}
```
<!-- END GENERATED -->

## Install

Requires Zig 0.17.1:

```sh
zig fetch --save git+https://github.com/pedronaugusto/zmeshopt#v0.4.0
```

Then in `build.zig`:

```zig
const zmeshopt_dep = b.dependency("zmeshopt", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("zmeshopt", zmeshopt_dep.module("zmeshopt"));
```

Forward `optimize` as shown, or a release executable links a Debug library.
A C or C++ host links the library and includes upstream's own header, which
the artifact installs:

```zig
exe.root_module.linkLibrary(zmeshopt_dep.artifact("zmeshopt"));  // then #include <meshoptimizer.h>
```

zmeshopt depends on aegis and on upstream itself, both pinned by hash in its
manifest; the Zig toolchain compiles the C++.

## Features

- Every function `meshoptimizer.h` declares is bound, the experimental ones
  included and marked, and every struct and option enum is mirrored under
  Zig names (`meshopt_Meshlet` is `Meshlet`; option masks are packed structs
  of bools). A compile-time check fails the build if a layout, signature,
  enumerator or flag drifts from the header, or if a header function is not
  bound.
- An idiomatic layer over every extern, re-exported flat under upstream's
  name minus `meshopt_`: counts come from slices, and vertex streams are a
  `comptime` vertex type whose stride the compiler checks.
- Upstream's preconditions, which upstream only asserts, are checked before
  every call in every build, every index below the count of what it
  indexes among them. A check reads upstream's asserts from its source and
  fails for one that nothing here answers for. A call that refuses returns
  `zmeshopt.Error` and pushes a frame onto the caller's `zmeshopt.Failure`
  naming the call and the reason, a decoder's telling apart a foreign header,
  truncated bytes and an encoding that does not end where the bytes do.
- The decoders take their bytes as `zmeshopt.Encoded`, aegis's mark for
  untrusted input, and each has a fuzz target.
- Upstream's temporary allocations can go through any `std.mem.Allocator`
  (`setAllocator`). Upstream's hook is process-wide, so the setting is too,
  as are the codec versions `encodeIndexVersion` and `encodeVertexVersion`
  set.
- The C++-only helpers `quantizeUnorm` and `quantizeSnorm` reimplemented in
  Zig.
- meshoptimizer v1.3, unmodified: a dependency pinned by commit and hash,
  built as a static library.

| | |
|---|---|
| Indexing | vertex remap generation and application, position remap, shadow, adjacency, tessellation and provoking-vertex index buffers |
| Optimizers | vertex cache (direct, strip and FIFO), overdraw, vertex fetch |
| Simplification | attribute-aware, with update, sloppy, points, pruning, scale |
| Compression | index, index sequence, vertex and meshlet codecs, attribute filters both ways |
| Clusters | meshlet builders, cluster and sphere bounds, partitioning, spatial sorting and clustering |
| Analyzers | vertex cache, vertex fetch, overdraw, coverage |
| Generation | normals, tangents, voxel remeshing |
| Other | triangle strips, opacity micromaps, quantization |
| The raw C surface | `zmeshopt.c` |

The functions whose caller shapes Zig 0.16.0 miscompiled on linux and macos
cross through clang-compiled forwarders, which the idiomatic layer uses on
every target; calling one of them through `zmeshopt.c` directly bypasses its
forwarder. On Zig 0.17 one shape is still miscompiled, `analyzeCoverage`'s
struct return on aarch64. zmeshopt handles no file format.
[docs/design.md](docs/design.md) has the forwarders and the tests that hold
them, the refusals, what upstream does that the binding cannot change, and how
to move to a new upstream release.

## Testing

```sh
bay test
```

runs the gate: formatting, structure, lint and documentation, the checks in
`ci/`, a consumer build, and the suite four times, against the C++ under
Zig's undefined-behaviour sanitizer, without it, with the scalar kernels, and
in ReleaseFast.
The suite holds the ABI check with a test for each kind of drift it must
name, the forwarder canaries, behavioural tests per area that pin values,
every public function called with arbitrary arguments, the decoders' fuzz
properties, the C smoke test against the installed
header, the examples, and the bench, each row once.
`bay dev bench` times simplification, meshlets, coverage, vertex cache order
and both decoders against the same upstream work called directly from C.

<!-- BEGIN GENERATED zig build measurements -->
| | |
|---:|---|
| **87** | C entry points (`MESHOPTIMIZER_API` and `MESHOPTIMIZER_EXPERIMENTAL` in the header), each with its Zig extern |
| **2** | of them marked experimental by upstream, bound and labelled |
| **9** | forwarders in `src/abi_shim.c` for the two caller shapes Zig 0.16.0 miscompiled |
| **23** | deliberate drifts the ABI guard must name (`src/testing/abi.zig`) |
| **8** | checks in the standalone C smoke test |
| **21** | meshoptimizer translation units `build.zig` compiles |
<!-- END GENERATED -->

## Licence

MIT, see [LICENSE](LICENSE). meshoptimizer is MIT, copyright Arseny
Kapoulkine. A binary that links zmeshopt contains it: ship
[THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt) with it.
