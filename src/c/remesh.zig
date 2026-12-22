//! meshoptimizer C declarations: the voxel remesher.
//!
//! Mirrors the remesher region of `meshoptimizer.h` exactly; listed in
//! `src/c.zig` for the ABI cross-check. Upstream declares the option bits as
//! an anonymous enum taken as `unsigned int`; here they are a packed struct
//! over u32, each field proved to sit on its upstream bit.

/// EXPERIMENTAL upstream: remesher options (`meshopt_Remesh*`, a bitmask).
pub const RemeshOptions = packed struct(u32) {
    /// `src/testing/abi.zig` pairs each bit against this prefix plus the
    /// PascalCased field name.
    pub const upstream_prefix = "meshopt_Remesh";

    /// A two-sided shell around the original surfaces instead of a solid
    /// mesh (`meshopt_RemeshShell`).
    shell: bool = false,
    /// Solve for the positions that approximate the original surface most
    /// closely (`meshopt_RemeshSolve`).
    solve: bool = false,
    _padding: u30 = 0,
};

/// EXPERIMENTAL upstream: a new mesh approximating the original at a voxel
/// resolution (4 to 256 per side), its topology not preserved. Writes at
/// most `max_triangle_count` triangles of three float3 corners and returns
/// the number of triangles; with `destination` null, or too small, that is
/// an upper bound on it.
pub extern fn meshopt_remesh(destination: ?[*]f32, max_triangle_count: usize, indices: [*]const u32, index_count: usize, vertex_positions: [*]const f32, vertex_count: usize, vertex_positions_stride: usize, resolution: c_int, options: RemeshOptions) usize;
