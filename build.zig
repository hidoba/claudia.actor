// Copyright (C) 2026 David Dalcu. Part of super-real, AGPL-3.0 with a credit clause, see NOTICE.
const std = @import("std");

pub fn build(b: *std.Build) void {
    // zig build: a folder ready to serve in zig-out/web. It is staged in the cache, and web/publish.sh replaces the site in one step.
    const hair = b.option(bool, "hair", "Build Claudia with the studio cut and hair clip") orelse false;
    const performance = b.option(bool, "performance", "Include the studio performance and voice") orelse false;
    // The projected room uses the hair build's lens and motion passes.
    const room = hair and performance;
    const claudia = (b.option(bool, "claudia", "Build the Claudia portrait") orelse false) or hair or performance;
    const wasm = b.addExecutable(.{ .name = "avatar", .root_module = core(b, claudia, .{
        .cpu_arch = .wasm32,
        .os_tag = .freestanding,
        .cpu_features_add = std.Target.wasm.featureSet(&.{.simd128}),
    }) });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    if (claudia) {
        const options = b.addOptions();
        options.addOption(bool, "performance", performance);
        wasm.root_module.addOptions("studio_options", options);
    }
    const site = b.addWriteFiles();
    const swing = if (room) armTracks(b, wasm.getEmittedBin()) else null;
    _ = site.addCopyFile(wasm.getEmittedBin(), "avatar.wasm");
    _ = site.addCopyFile(b.path("studio/settings.js"), "settings.js");
    if (claudia) {
        // The studio player has no camera, microphone, speech or chat modules.
        for ([_][]const u8{ "index.html", "avatar.js", "worker.js", "compile.js", "panel.js" }) |file| {
            _ = site.addCopyFile(b.path(b.fmt("web/{s}", .{file})), file);
        }
    } else {
        _ = site.addCopyDirectory(b.path("web"), "", .{
            .include_extensions = &.{ ".html", ".js", ".avif", ".bin", ".wasm", ".wgsl", "LICENSE", "LICENSE-APACHE-2.0", "NOTICE" },
        });
    }
    if (claudia) {
        _ = site.addCopyDirectory(b.path("studio/textures"), "textures", .{ .include_extensions = &.{".avif"} });
        _ = site.addCopyFile(b.path("studio/idle.js"), "idle.js");
        _ = site.addCopyFile(b.path("studio/packets.js"), "packets.js");
        if (performance) {
            _ = site.addCopyFile(packet(b, "expressions.bin"), "idle.bin");
        } else {
            _ = site.addCopyFile(b.path("studio/idle.bin"), "idle.bin");
        }
    }
    if (performance) {
        _ = site.addCopyFile(b.path("studio/performance.wav"), "performance.wav");
        _ = site.addCopyFile(b.path("studio/performance.js"), "performance.js");
        _ = site.addCopyFile(b.path("studio/stream.js"), "stream.js");
    }
    if (room) {
        _ = site.addCopyFile(swing.?, "swing.bin");
        _ = site.addCopyFile(b.path("studio/shaders/body.wgsl"), "shaders/body.wgsl");
        for ([_][]const u8{ "arms.js", "body.js", "body.bin", "warning-room.png", "warning-light.bin", "warning.wav", "cold-window.jpg", "cold.wav", "warning.js", "warning-track.js", "cold.js", "cold-track.js" }) |file| {
            _ = site.addCopyFile(b.path(b.fmt("studio/{s}", .{file})), file);
        }
    }
    if (hair) {
        _ = site.addCopyFile(packet(b, "groom.bin"), "groom.bin");
        _ = site.addCopyFile(packet(b, "groom-mobile.bin"), "groom-mobile.bin");
        _ = site.addCopyFile(b.path("studio/motion.js"), "motion.js");
        _ = site.addCopyFile(b.path("studio/lens.js"), "lens.js");
        _ = site.addCopyFile(b.path("studio/shaders/lens.wgsl"), "shaders/lens.wgsl");
        _ = site.addCopyFile(b.path("studio/shaders/velocity.wgsl"), "shaders/velocity.wgsl");
        _ = site.addCopyFile(b.path("studio/shaders/shutter.wgsl"), "shaders/shutter.wgsl");
        _ = site.addCopyFile(b.path("studio/portrait.js"), "portrait.js");
        _ = site.addCopyFile(b.path("studio/hair-dynamics.js"), "hair-dynamics.js");
        _ = site.addCopyFile(b.path("studio/groom.js"), "groom.js");
        _ = site.addCopyFile(b.path("studio/shaders/fibres.wgsl"), "shaders/fibres.wgsl");
        _ = site.addCopyFile(b.path("studio/shaders/groom_light.wgsl"), "shaders/groom_light.wgsl");
        _ = site.addCopyFile(b.path("studio/shaders/groom.wgsl"), "shaders/groom.wgsl");
        _ = site.addCopyFile(b.path("studio/shaders/groom_depth.wgsl"), "shaders/groom_depth.wgsl");
    }
    for (list(b, "shaders", ".wgsl")) |name| {
        const custom = claudia and (std.mem.eql(u8, name, "background.wgsl") or std.mem.eql(u8, name, "clothes.wgsl") or std.mem.eql(u8, name, "mouth.wgsl"));
        const path = b.fmt("shaders/{s}", .{name});
        _ = site.addCopyFile(b.path(if (custom) b.fmt("studio/{s}", .{path}) else path), path);
    }
    const publish = b.addSystemCommand(&.{ "/bin/sh", "web/publish.sh" });
    publish.addDirectoryArg(site.getDirectory());
    publish.addDirectoryArg(b.graph.path(.install_prefix, if (hair) "claudia-hair" else if (claudia) "claudia" else "web"));
    publish.addArg(if (claudia) "claudia" else "original");
    if (room) {
        publish.addArg("data-groom data-performance data-room");
    } else if (performance) {
        publish.addArg("data-performance");
    } else if (hair) publish.addArg("data-groom");
    publish.has_side_effects = true;
    b.getInstallStep().dependOn(&publish.step);

    // zig build test: every file in core/ is its own test root.
    const test_step = b.step("test", "Test every file in core/");
    if (room) {
        const standing = b.addSystemCommand(&.{ "node", "studio/check_body.mjs" });
        standing.addFileArg(wasm.getEmittedBin());
        standing.addFileArg(swing.?);
        test_step.dependOn(&standing.step);
    }
    if (claudia) {
        const check = b.addSystemCommand(&.{ "node", "studio/check.mjs" });
        check.addFileArg(wasm.getEmittedBin());
        if (hair) {
            check.addFileArg(b.path("studio/groom.bin"));
            check.addFileArg(b.path("studio/groom-mobile.bin"));
        }
        test_step.dependOn(&check.step);
    }
    if (performance) {
        const playback = b.addSystemCommand(&.{ "node", "studio/check_performance.mjs" });
        playback.addFileArg(wasm.getEmittedBin());
        test_step.dependOn(&playback.step);
        const webcam = b.addSystemCommand(&.{ "node", "studio/check_webcam.mjs" });
        test_step.dependOn(&webcam.step);
        const settings = b.addSystemCommand(&.{ "node", "studio/check_settings.mjs" });
        test_step.dependOn(&settings.step);
    }
    for (list(b, "core", ".zig")) |name| {
        const tests = b.addTest(.{ .name = name, .root_module = b.createModule(.{
            .root_source_file = b.path(b.fmt("core/{s}", .{name})),
            .target = b.graph.host,
        }) });
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }
}

fn armTracks(b: *std.Build, wasm: std.Build.LazyPath) std.Build.LazyPath {
    const bake = b.addSystemCommand(&.{"node"});
    bake.addFileArg(b.path("studio/pack-arms.mjs"));
    bake.addFileArg(wasm);
    for ([_][]const u8{ "arms.js", "expressions.bin", "idle.js", "warning.js", "warning-track.js", "cold.js", "cold-track.js", "lens.js" }) |file| {
        bake.addFileInput(b.path(b.fmt("studio/{s}", .{file})));
    }
    return bake.addOutputFileArg("swing.bin");
}

fn packet(b: *std.Build, name: []const u8) std.Build.LazyPath {
    const pack = b.addSystemCommand(&.{"node"});
    pack.addFileArg(b.path("studio/pack-runtime.mjs"));
    pack.addFileArg(b.path(b.fmt("studio/{s}", .{name})));
    pack.addFileInput(b.path("studio/packets.js"));
    return pack.addOutputFileArg(name);
}

fn core(b: *std.Build, claudia: bool, target: std.Target.Query) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path(if (claudia) "core/claudia.zig" else "core/main.zig"),
        .target = b.resolveTargetQuery(target),
        .optimize = .fast,
        .strip = true,
    });
}

/// Names of the files in a folder. The build is configured again when that list changes.
fn list(b: *std.Build, folder: []const u8, extension: []const u8) []const []const u8 {
    const io = b.graph.io;
    b.dependOnDirectoryContents(b.path(folder));
    var dir = b.root.openDir(io, folder, .{ .iterate = true }) catch |err| std.process.fatal("{s}: {t}", .{ folder, err });
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var files = dir.iterate();
    while (files.next(io) catch |err| std.process.fatal("{s}: {t}", .{ folder, err })) |file| {
        if (file.name[0] != '.' and std.mem.endsWith(u8, file.name, extension)) names.append(b.allocator, b.dupe(file.name)) catch @panic("OOM");
    }
    return names.items;
}
