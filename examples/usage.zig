//! zmeshopt usage: a floor of loose triangles becomes an indexed mesh in an
//! order a GPU likes, and a lighter one to show from afar. The block below is
//! README.md's, whole; the tests build it, run it and compare what it prints.

// --- README:usage ---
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
// --- README:usage ---
