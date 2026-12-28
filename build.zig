const std = @import("std");

/// All of upstream's translation units, listed so an upgrade cannot silently
/// change what compiles: a unit missing here leaves a bound function undefined.
const meshopt_sources = [_][]const u8{
    "allocator.cpp",
    "clusterizer.cpp",
    "indexanalyzer.cpp",
    "indexcodec.cpp",
    "indexgenerator.cpp",
    "meshletcodec.cpp",
    "meshletutils.cpp",
    "opacitymap.cpp",
    "overdrawoptimizer.cpp",
    "partition.cpp",
    "quantization.cpp",
    "rasterizer.cpp",
    "remesher.cpp",
    "simplifier.cpp",
    "spatialorder.cpp",
    "stripifier.cpp",
    "tangentspace.cpp",
    "vcacheoptimizer.cpp",
    "vertexcodec.cpp",
    "vertexfilter.cpp",
    "vfetchoptimizer.cpp",
};

/// What a project that depends on zmeshopt builds: the static `zmeshopt`
/// library, upstream at the pinned commit plus src/abi_shim.c, and the
/// `zmeshopt` module over it.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const lib = library(b, target, optimize, .{});
    // Registered unconditionally: `std.Build.Dependency.artifact` scans the
    // dependency's install step, so an artifact not installed here is one
    // `dep.artifact("zmeshopt")` cannot find. A dependency's install step runs
    // only when something depends on it, so a consumer's prefix stays clean.
    b.installArtifact(lib);

    // The Zig module. No include path: the wrapper hand-writes its externs
    // rather than translating the header, so nothing Zig-side compiles C.
    const module = b.addModule("zmeshopt", .{
        .root_source_file = b.path("src/zmeshopt.zig"),
        .target = target,
        .optimize = optimize,
        .imports = moduleImports(b, target, optimize),
    });
    module.linkLibrary(lib);
}

/// How the tests build the C++. What ships has the defaults: Zig's C sanitizer
/// calls into a runtime linked only into a compilation that is itself
/// sanitized, and the SIMD kernels are codegen only.
const Variant = struct {
    sanitize: std.zig.SanitizeC = .off,
    simd: bool = true,
};

/// The C library: upstream's translation units, plus src/abi_shim.c, the
/// caller-shape forwarders this package owns (see abi_shim.h).
fn library(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize, variant: Variant) *std.Build.Step.Compile {
    const upstream = b.dependency("meshoptimizer", .{});
    const lib = b.addLibrary(.{
        .name = "zmeshopt",
        .linkage = .static,
        .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true, .sanitize_c = variant.sanitize }),
    });
    if (target.result.abi != .msvc) lib.root_module.link_libcpp = true;
    // The C++-only template wrappers in the header are dead weight in a
    // library whose whole surface is the extern "C" functions; upstream's
    // macro exists to drop them.
    lib.root_module.addCMacro("MESHOPTIMIZER_NO_WRAPPERS", "");
    if (!variant.simd) lib.root_module.addCMacro("MESHOPTIMIZER_NO_SIMD", "");
    lib.root_module.addCSourceFiles(.{ .root = upstream.path("src"), .files = &meshopt_sources, .flags = cxxFlags(b, target, variant) });
    // For the forwarders; upstream's own units include the header relatively.
    lib.root_module.addIncludePath(upstream.path("src"));
    lib.root_module.addCSourceFile(.{ .file = b.path("src/abi_shim.c"), .flags = &.{"-std=c99"} });
    // C consumers get upstream's header without reaching into any source
    // tree: linking the artifact puts it on the include path.
    lib.installHeader(upstream.path("src/meshoptimizer.h"), "meshoptimizer.h");
    return lib;
}

/// meshoptimizer throws nothing and uses no RTTI, so both are off where that
/// is reliable; under the MSVC ABI the Microsoft standard library headers
/// assume exceptions, so that ABI keeps the defaults. C++20 is the first
/// standard that defines a left shift of a negative number, which the
/// quaternion filter's SSE decoder makes of the bytes it is given.
fn cxxFlags(b: *std.Build, target: std.Build.ResolvedTarget, variant: Variant) []const []const u8 {
    const base: []const []const u8 = if (target.result.abi == .msvc) &.{"-std=c++20"} else &.{ "-std=c++20", "-fno-exceptions", "-fno-rtti" };
    // A float converted to an integer that does not hold it is undefined, and
    // Clang's `undefined` group leaves that check out.
    const sanitized: []const []const u8 = if (variant.sanitize == .full) &.{"-fsanitize=float-cast-overflow"} else &.{};
    return std.mem.concat(b.allocator, []const u8, &.{ base, sanitized }) catch @panic("OOM");
}

/// What `src/` imports: aegis, and `zmeshopt_options`, which carries
/// build.zig.zon's version so `version()` holds no literal. Zig names the file
/// by its bytes, so the option is named after the package: another package's
/// at the same version would be the same file, in two modules.
fn moduleImports(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) []const std.Build.Module.Import {
    const options = b.addOptions();
    options.addOption([]const u8, "zmeshopt_version", @import("build.zig.zon").version);
    return b.allocator.dupe(std.Build.Module.Import, &.{
        .{ .name = "zmeshopt_options", .module = options.createModule() },
        .{ .name = "aegis", .module = b.dependency("aegis", .{ .target = target, .optimize = optimize }).module("aegis") },
    }) catch @panic("OOM");
}

/// zmeshopt's development: its tests, examples and checks, under preflight's
/// gate. Run through bay. The package is reached as a dependency here, the way
/// a consumer reaches it, so the artifact, its installed header and the
/// module are the ones a consumer gets.
pub fn dev(b: *std.Build, tools: type) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const preflight = tools.preflight;
    const package = b.dependency("zmeshopt", .{ .target = target, .optimize = optimize });
    const p = package.builder;

    const test_step = b.step("test", "Run the zmeshopt tests");
    const check_step = b.step("check", "Compile the zmeshopt tests and examples without running them");
    const filters: []const []const u8 = if (b.option([]const u8, "test-filter", "Select tests by name")) |filter| b.allocator.dupe([]const u8, &.{filter}) catch @panic("OOM") else &.{};

    //=====================================================================
    // Tests: against the C++ under Zig's undefined-behaviour sanitizer, as a
    // consumer builds it by default, with the scalar kernels in place of the
    // SIMD ones, and in ReleaseFast, where upstream's asserts are gone. The
    // suite's C++ is the dependency's artifact, so the C++ a consumer links
    // is the C++ tested.
    //=====================================================================

    const arms = [_]struct { name: []const u8, variant: Variant, fuzzed: bool = false, optimize: ?std.lang.Optimize = null }{
        .{ .name = "zmeshopt-tests-ubsan", .variant = .{ .sanitize = .full }, .fuzzed = true },
        .{ .name = "zmeshopt-tests", .variant = .{} },
        .{ .name = "zmeshopt-tests-scalar", .variant = .{ .sanitize = .full, .simd = false } },
        .{ .name = "zmeshopt-tests-release", .variant = .{}, .optimize = .fast },
    };
    // The sanitized SIMD arm alone: the one binary the hardened tier fuzzes. Zig keeps a fuzz
    // test's corpus by its name, so the same properties fuzzed in every arm would contend for
    // one corpus, which preflight's campaign refuses by name.
    const ubsan_step = b.step("test-ubsan", "Run the zmeshopt tests against the C++ under the undefined-behaviour sanitizer, SIMD kernels, alone");
    for (arms) |arm| {
        const tests = suite(b, p, target, arm.optimize orelse optimize, arm.name, arm.variant, filters);
        const run = b.addRunArtifact(tests);
        test_step.dependOn(&run.step);
        if (arm.fuzzed) ubsan_step.dependOn(&run.step);
        check_step.dependOn(&tests.step);
    }

    // The C boundary on its own, with no Zig in the picture: plain C that
    // includes <meshoptimizer.h> through the artifact's installed header.
    const c_smoke = b.addExecutable(.{
        .name = "zmeshopt-c-smoke",
        .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }),
    });
    c_smoke.root_module.addCSourceFile(.{ .file = p.path("tests/c_smoke.c"), .flags = &.{"-std=c99"} });
    c_smoke.root_module.linkLibrary(package.artifact("zmeshopt"));
    test_step.dependOn(&b.addRunArtifact(c_smoke).step);
    check_step.dependOn(&c_smoke.step);

    // EXT_meshopt_compression end to end against zcgltf: zmeshopt
    // encodes, zcgltf parses the asset around the streams, zmeshopt decodes
    // what cgltf's metadata points at.
    const interop = b.addTest(.{ .name = "zmeshopt-interop", .root_module = b.createModule(.{
        .root_source_file = p.path("tests/interop.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zmeshopt", .module = package.module("zmeshopt") },
            .{ .name = "zcgltf", .module = b.dependency("zcgltf", .{ .target = target, .optimize = optimize }).module("zcgltf") },
        },
    }) });
    test_step.dependOn(&b.addRunArtifact(interop).step);
    check_step.dependOn(&interop.step);

    //=====================================================================
    // Examples, built AND run against the module a consumer gets.
    // examples/usage.zig is also where README.md's Usage block comes from
    // (`bay docs -- usage`), so the snippet a reader copies is code the
    // tests execute.
    //=====================================================================

    const examples_step = b.step("examples", "Build and run the examples");
    for (example_sources) |source| {
        const example = b.addExecutable(.{
            .name = std.Io.Dir.path.stem(source),
            .root_module = b.createModule(.{
                .root_source_file = p.path(source),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "zmeshopt", .module = package.module("zmeshopt") }},
            }),
        });
        const run = b.addRunArtifact(example);
        if (std.mem.eql(u8, source, example_sources[0])) run.expectStdOutEqual("6144 corners, 1089 vertices; 2048 triangles, 2 from afar\n");
        examples_step.dependOn(&run.step);
        check_step.dependOn(&example.step);
    }
    test_step.dependOn(examples_step);

    //=====================================================================
    // CI wiring
    //=====================================================================

    for (checks) |c| {
        const exe = preflight.addCheck(b, p, c.name, c.source);
        exe.root_module.addImport("aegis", hostAegis(p));
        if (c.header) embedHeader(p, exe.root_module);
        if (c.sources) embedSources(p, exe.root_module);
    }
    // README.md's numbers block, which the docs check regenerates through
    // this step (ci/preflight.json).
    const measurements = b.addExecutable(.{
        .name = "zmeshopt-measurements",
        .root_module = b.createModule(.{ .root_source_file = p.path("ci/measurements.zig"), .target = b.graph.host, .optimize = .debug }),
    });
    embedHeader(p, measurements.root_module);
    measurements.root_module.addImport("aegis", hostAegis(p));
    const measure = b.addRunArtifact(measurements);
    measure.setCwd(p.path("."));
    b.step("measurements", "Print README.md's numbers block, recomputed from the tree").dependOn(&measure.step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = measurements.root_module })).step);

    // The build a consumer gets, fetching nothing.
    preflight.addConsumerCheck(b, p, .{
        .package = "zmeshopt",
        .program = p.path("ci/consumer.zig"),
    });

    // The hardened tier runs the suite's properties with runtime safety on and
    // fuzzes them in the sanitized SIMD arm alone (`test-ubsan`); zmeshopt runs
    // no threads of its own.
    preflight.addCi(b, p, .{
        .tests = test_step,
        .hardened = .{ .fuzz_step = "test-ubsan" },
        // Each binding against the same upstream work called directly from C.
        .bench = .{
            .programs = &.{.{ .name = "zmeshopt-bench", .source = "bench/binding.zig" }},
            .imports = preflight.Bench.importsFrom(benchImports),
            .target = target,
            .optimize = optimize,
        },
    });
}

/// What the bench imports, in the mode it builds in: an imported module keeps
/// its own mode, so a ReleaseFast bench over a Debug zmeshopt would time the
/// Debug one. `baseline` is the bench's C twin, bench/baseline.c, compiled
/// against the installed header and linked to the same library.
fn benchImports(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) []const std.Build.Module.Import {
    const package = b.dependency("zmeshopt", .{ .target = target, .optimize = optimize });
    const p = package.builder;
    const baseline = b.createModule(.{
        .root_source_file = p.path("bench/baseline.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "zmeshopt", .module = package.module("zmeshopt") }},
    });
    baseline.addCMacro("MESHOPTIMIZER_NO_WRAPPERS", "");
    baseline.addIncludePath(package.artifact("zmeshopt").getEmittedIncludeTree());
    baseline.addCSourceFile(.{ .file = p.path("bench/baseline.c"), .flags = &.{"-std=c99"} });
    baseline.linkLibrary(package.artifact("zmeshopt"));
    return b.allocator.dupe(std.Build.Module.Import, &.{
        .{ .name = "zmeshopt", .module = package.module("zmeshopt") },
        .{ .name = "baseline", .module = baseline },
    }) catch @panic("OOM");
}

/// The suite, against the package's library built as `variant`.
fn suite(b: *std.Build, p: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize, name: []const u8, variant: Variant, filters: []const []const u8) *std.Build.Step.Compile {
    const lib = library(p, target, optimize, variant);
    const tests = b.addTest(.{
        .name = name,
        .filters = filters,
        .root_module = b.createModule(.{
            .root_source_file = p.path("src/zmeshopt.zig"),
            .target = target,
            .optimize = optimize,
            // The C++ and the canaries' C mirrors use it.
            .link_libc = true,
            .imports = moduleImports(p, target, optimize),
        }),
    });
    tests.root_module.addImport("shakedown", b.dependency("shakedown", .{ .target = target, .optimize = optimize }).module("shakedown"));
    tests.root_module.linkLibrary(lib);
    // The canaries' C mirrors are compiled as the library is, so an arm
    // without the sanitizer has no call into its runtime. The sanitized C
    // calls into that runtime, which Zig bundles by itself only into a Debug
    // compilation.
    tests.root_module.sanitize_c = variant.sanitize;
    tests.bundle_ubsan_rt = variant.sanitize == .full;
    // The ABI cross-check reads the installed header translated as
    // `meshoptimizer_h`, through src/abi_shim.h, which includes it, so the
    // forwarders' prototypes come with it. On the test module alone, never
    // on the shipped one. No macro goes with it: MESHOPTIMIZER_NO_SIMD is
    // codegen-only and MESHOPTIMIZER_NO_WRAPPERS removes only C++ templates.
    const header = b.addTranslateC(.{ .root_source_file = p.path("src/abi_shim.h"), .target = target, .optimize = optimize });
    // Upstream's header includes <assert.h> for its C++ half, which no
    // translation reads. An empty one stands in for the libc's on every target,
    // so the translation takes no libc header: msvc's come with the Windows
    // SDK, which only a Windows host has.
    header.addIncludePath(b.addWriteFiles().add("assert.h", "").dirname());
    header.addIncludePath(lib.getEmittedIncludeTree());
    tests.root_module.addImport("meshoptimizer_h", header.createModule());
    // Its text, whose notice THIRD-PARTY-NOTICES.txt repeats.
    embedHeader(p, tests.root_module);
    // The ABI canaries' C mirrors (src/testing/canary.zig), test-only. In a
    // library of their own: C in the module `--fuzz` rebuilds is compiled to
    // call comparison hooks Zig's fuzzer does not define.
    const canary = b.addLibrary(.{
        .name = "abi-canary",
        .linkage = .static,
        .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true, .sanitize_c = variant.sanitize }),
    });
    canary.root_module.addIncludePath(lib.getEmittedIncludeTree());
    canary.root_module.addCSourceFile(.{ .file = p.path("tests/abi_canary.c"), .flags = &.{"-std=c99"} });
    tests.root_module.linkLibrary(canary);
    // The mode the C++ is built in. The hardened run raises a test's own mode
    // to ReleaseSafe and leaves the libraries it links.
    const library_options = b.addOptions();
    library_options.addOption(std.lang.Optimize, "optimize", optimize);
    tests.root_module.addOptions("library_options", library_options);
    return tests;
}

/// Every example, listed rather than globbed: a build graph that scans a
/// directory is not reproducible from the manifest alone.
const example_sources = [_][]const u8{
    "examples/usage.zig",
    "examples/pipeline.zig",
};

/// The repository checks: each is built, its tests run, then it runs over the
/// tree from the repository root. ci/preflight.json names each under `checks`.
const checks = [_]struct { name: []const u8, source: []const u8, header: bool = false, sources: bool = false }{
    .{ .name = "check-asserts", .source = "ci/asserts.zig", .header = true, .sources = true },
    .{ .name = "check-comments", .source = "ci/comments.zig" },
    .{ .name = "check-coverage", .source = "ci/coverage.zig", .header = true },
    .{ .name = "check-ignored", .source = "ci/ignored.zig" },
    .{ .name = "check-numbers", .source = "ci/numbers.zig" },
};

/// Gives a check upstream's header as the embedded file `meshoptimizer.h`.
fn embedHeader(p: *std.Build, module: *std.Build.Module) void {
    module.addAnonymousImport("meshoptimizer.h", .{ .root_source_file = p.dependency("meshoptimizer", .{}).path("src/meshoptimizer.h") });
}

/// Gives a check upstream's translation units as embedded files of their own
/// names, which `upstream.files` lists.
fn embedSources(p: *std.Build, module: *std.Build.Module) void {
    const list = p.addOptions();
    list.addOption([]const []const u8, "files", &meshopt_sources);
    module.addOptions("upstream", list);
    for (meshopt_sources) |name| module.addAnonymousImport(name, .{ .root_source_file = p.dependency("meshoptimizer", .{}).path(p.fmt("src/{s}", .{name})) });
}

/// aegis for a program the build runs, whose `own.readFile` reads a file
/// whole with a limit.
fn hostAegis(p: *std.Build) *std.Build.Module {
    return p.dependency("aegis", .{ .target = p.graph.host, .optimize = .debug }).module("aegis");
}
