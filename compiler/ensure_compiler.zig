//! Stock-Zig bootstrap executable. Uses Zig's own dependency cache and locks.
const std = @import("std");
const Cache = std.Build.Cache;

pub fn main(init: std.process.Init) !void {
    const alloc = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(alloc);
    if (args.len != 3) return error.ExpectedCompilerDirectoryAndBootstrap;
    const root = args[1];
    const bootstrap = args[2];
    const binary = try std.fs.path.join(alloc, &.{ root, "out/bin/zig" });
    const library = try std.fs.path.join(alloc, &.{ root, "out/lib/zig/std/zig.zig" });
    const cache_path = try std.fs.path.join(alloc, &.{ root, "build/zig-app-native-cache" });
    var cache: Cache = .{
        .gpa = alloc,
        .io = io,
        .manifest_dir = try std.Io.Dir.cwd().createDirPathOpen(io, cache_path, .{}),
        .cwd = try std.process.currentPathAlloc(io, alloc),
    };
    defer cache.manifest_dir.close(io);
    cache.addPrefix(.cwd());
    const lock = try cache.manifest_dir.createFile(io, "compiler.lock", .{ .read = true, .truncate = false });
    defer lock.close(io);
    try lock.lock(io, .exclusive);
    defer lock.unlock(io);

    var manifest = cache.obtain();
    defer manifest.deinit();
    manifest.hash.addBytes(@embedFile("ensure_compiler.zig"));
    for ([_][]const u8{ "LLVM_PREFIX", "LLD_PREFIX", "ZSTD_PREFIX", "CC", "CXX", "CFLAGS", "CXXFLAGS", "LDFLAGS" }) |key| {
        manifest.hash.addOptionalBytes(init.environ_map.get(key));
    }
    var files: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{
        "build_fork.sh",          "patches",        "zig-fork/src",            "zig-fork/lib/std",
        "zig-fork/stage1",        "zig-fork/cmake", "zig-fork/CMakeLists.txt", "zig-fork/build.zig",
        "zig-fork/build.zig.zon",
    }) |relative| {
        try collect(alloc, io, try std.fs.path.join(alloc, &.{ root, relative }), &files);
    }
    try files.append(alloc, bootstrap);
    std.mem.sort([]const u8, files.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.less);
    for (files.items) |path| _ = try manifest.addInputPath(.initCwd(path), .{});
    var diagnostic: Cache.Manifest.CheckDiagnostic = undefined;
    const hit = (try manifest.checkProgressless(&diagnostic)) == .hit;
    if (hit and usable(init, binary, library)) {
        try std.Io.File.stdout().writeStreamingAll(io, "zig-high compiler is up to date\n");
        return;
    }

    // Delegate compiler construction to its existing incremental CMake/Zig build.
    const path_env = try std.fmt.allocPrint(alloc, "PATH={s}:{s}", .{
        std.fs.path.dirname(bootstrap) orelse ".", init.environ_map.get("PATH") orelse "",
    });
    const script = try std.fs.path.join(alloc, &.{ root, "build_fork.sh" });
    var child = try std.process.spawn(io, .{ .argv = &.{ "env", path_env, "bash", script } });
    if (!(try child.wait(io)).success()) return error.CompilerBuildFailed;
    if (!usable(init, binary, library)) return error.InvalidCompilerOutput;
    // A hit with an unusable executable is rebuilt, but the old cache entry is
    // left alone; the following invocation validates its repaired output again.
    if (hit) return;
    try manifest.addDiscoveredPath(.{ .discovered_path = .{ .unresolved = .initCwd(binary) } });
    try manifest.addDiscoveredPath(.{ .discovered_path = .{ .unresolved = .initCwd(library) } });
    _ = manifest.missDigest();
    try manifest.finalize();
}

fn usable(init: std.process.Init, binary: []const u8, library: []const u8) bool {
    std.Io.Dir.cwd().access(init.io, library, .{}) catch return false;
    const result = std.process.run(init.arena.allocator(), init.io, .{ .argv = &.{ binary, "version" } }) catch return false;
    return result.term.success() and std.mem.startsWith(u8, result.stdout, "0.17.0+zhigh");
}

fn collect(alloc: std.mem.Allocator, io: std.Io, path: []const u8, files: *std.ArrayList([]const u8)) !void {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return, // The provider can clone missing compiler sources.
        error.NotDir => {
            try files.append(alloc, path);
            return;
        },
        else => return err,
    };
    defer dir.close(io);
    var walker = try dir.walk(alloc);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.kind == .file or entry.kind == .sym_link)
            try files.append(alloc, try std.fs.path.join(alloc, &.{ path, entry.path }));
    }
}
