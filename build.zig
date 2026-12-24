const std = @import("std");

// Although this function looks imperative, it does not perform the build
// directly and instead it mutates the build graph (`b`) that will be then
// executed by an external runner. The functions in `std.Build` implement a DSL
// for defining build steps and express dependencies between them, allowing the
// build runner to parallelize the build automatically (and the cache system to
// know when a step doesn't need to be re-run).
pub fn build(b: *std.Build) void {
    // Standard target options allow the person running `zig build` to choose
    // what target to build for. Here we do not override the defaults, which
    // means any target is allowed, and the default is native. Other options
    // for restricting supported target set are available.
    const target = b.standardTargetOptions(.{});
    // Standard optimization options allow the person running `zig build` to select
    // between Debug, ReleaseSafe, ReleaseFast, and ReleaseSmall. Here we do not
    // set a preferred release mode, allowing the user to decide how to optimize.
    const optimize = b.standardOptimizeOption(.{});
    // It's also possible to define more custom flags to toggle optional features
    // of this build script using `b.option()`. All defined flags (including
    // target and optimize options) will be listed when running `zig build --help`
    // in this directory.
    const version = b.option([]const u8, "version", "Application version") orelse "development";
    const test_audio = b.option(bool, "test-audio", "Run heavy audio transcoding tests (decodes full MKV videos)") orelse false;
    const test_video = b.option(bool, "test-video", "Run Pure Zig video I-frame pixel-correlation tests vs FFmpeg") orelse false;
    const options = b.addOptions();
    options.addOption([]const u8, "version", version);
    options.addOption(bool, "test_audio", test_audio);
    options.addOption(bool, "test_video", test_video);


    // Here we define an executable. An executable needs to have a root module
    // which needs to expose a `main` function. While we could add a main function
    // to the module defined above, it's sometimes preferable to split business
    // logic and the CLI into two separate modules.
    //
    // If your goal is to create a Zig library for others to use, consider if
    // it might benefit from also exposing a CLI tool. A parser library for a
    // data serialization format could also bundle a CLI syntax checker, for example.
    //
    // If instead your goal is to create an executable, consider if users might
    // be interested in also being able to embed the core functionality of your
    // program in their own executable in order to avoid the overhead involved in
    // subprocessing your CLI tool.
    //
    // If neither case applies to you, feel free to delete the declaration you
    // don't need and to put everything under a single module.
    const exe = b.addExecutable(.{
        .name = "sratim",
        .root_module = b.createModule(.{
            // b.createModule defines a new module just like b.addModule but,
            // unlike b.addModule, it does not expose the module to consumers of
            // this package, which is why in this case we don't have to give it a name.
            .root_source_file = b.path("src/main.zig"),
            // Target and optimization levels must be explicitly wired in when
            // defining an executable or library (in the root module), and you
            // can also hardcode a specific target for an executable or library
            // definition if desireable (e.g. firmware for embedded devices).
            .target = target,
            .optimize = optimize,

        }),
    });

    const httpx_dep = b.dependency("httpx", .{
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("httpx", httpx_dep.module("httpx"));

    const zembed_dep = b.dependency("zembed", .{
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("zembed", zembed_dep.module("zembed"));

    exe.root_module.addOptions("build_options", options);

    if (optimize != .debug) {
        exe.root_module.strip = true;
    }

    // This declares intent for the executable to be installed into the
    // install prefix when running `zig build` (i.e. when executing the default
    // step). By default the install prefix is `zig-out/` but can be overridden
    // by passing `--prefix` or `-p`.
    b.installArtifact(exe);

    // This creates a top level step. Top level steps have a name and can be
    // invoked by name when running `zig build` (e.g. `zig build run`).
    // This will evaluate the `run` step rather than the default step.
    // For a top level step to actually do something, it must depend on other
    // steps (e.g. a Run step, as we will see in a moment).
    const run_step = b.step("run", "Run the app");

    // This creates a RunArtifact step in the build graph. A RunArtifact step
    // invokes an executable compiled by Zig. Steps will only be executed by the
    // runner if invoked directly by the user (in the case of top level steps)
    // or if another step depends on it, so it's up to you to define when and
    // how this Run step will be executed. In our case we want to run it when
    // the user runs `zig build run`, so we create a dependency link.
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);

    // By making the run step depend on the default step, it will be run from the
    // installation directory rather than directly from within the cache directory.
    run_cmd.step.dependOn(b.getInstallStep());

    // This allows the user to pass arguments to the application in the build
    // command itself, like this: `zig build run -- arg1 arg2 etc`
    run_cmd.addPassthruArgs();


    const test_filter = b.option([]const u8, "test-filter", "Filter tests to run");

    // Creates an executable that will run `test` blocks from the executable's
    // root module. Note that test executables only test one module at a time,
    // hence why we have to create two separate ones.
    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
        .filters = if (test_filter) |f| &.{f} else &.{},
    });

    // A run step that will run the second test executable.
    const run_exe_tests = b.addRunArtifact(exe_tests);

    // A top level step for running all tests. dependOn can be called multiple
    // times and since the two run steps do not depend on one another, this will
    // make the two of them run in parallel.
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_exe_tests.step);

    // Dedicated module with test_audio = true for dedicated audio test steps
    const audio_options = b.addOptions();
    audio_options.addOption([]const u8, "version", version);
    audio_options.addOption(bool, "test_audio", true);
    audio_options.addOption(bool, "test_video", false);

    const audio_test_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    audio_test_mod.addImport("httpx", httpx_dep.module("httpx"));
    audio_test_mod.addImport("zembed", zembed_dep.module("zembed"));
    audio_test_mod.addOptions("build_options", audio_options);

    // Standard test step for storage and embedded database engine tests
    const storage_test_mod = b.createModule(.{
        .root_source_file = b.path("src/storage/storage_test.zig"),
        .target = target,
        .optimize = optimize,
    });
    storage_test_mod.addImport("zembed", zembed_dep.module("zembed"));
    const storage_tests = b.addTest(.{
        .root_module = storage_test_mod,
    });
    const run_storage_tests = b.addRunArtifact(storage_tests);
    test_step.dependOn(&run_storage_tests.step);

    const test_storage_step = b.step("test-storage", "Run storage and database tests");
    test_storage_step.dependOn(&run_storage_tests.step);

    // Dedicated test step for standalone AC-3 decoding validation with visual reporting
    const ac3_tests = b.addTest(.{
        .root_module = audio_test_mod,
        .filters = &.{"Ac3Decoder test_video_ac3"},
    });
    const run_ac3_tests = b.addRunArtifact(ac3_tests);
    const test_ac3_step = b.step("test-ac3", "Run standalone AC-3 decoding test with visual reporting");
    test_ac3_step.dependOn(&run_ac3_tests.step);

    // Dedicated test step for standalone EAC-3 decoding validation with visual reporting
    const eac3_tests = b.addTest(.{
        .root_module = audio_test_mod,
        .filters = &.{"Eac3Decoder test_video_eac3"},
    });
    const run_eac3_tests = b.addRunArtifact(eac3_tests);
    const test_eac3_step = b.step("test-eac3", "Run standalone EAC-3 decoding test with visual reporting");
    test_eac3_step.dependOn(&run_eac3_tests.step);

    // Dedicated test step for standalone AAC decoding validation with visual reporting
    const aac_tests = b.addTest(.{
        .root_module = audio_test_mod,
        .filters = &.{"AacDecoder test_video_aac"},
    });
    const run_aac_tests = b.addRunArtifact(aac_tests);
    const test_aac_step = b.step("test-aac", "Run standalone AAC decoding test with visual reporting");
    test_aac_step.dependOn(&run_aac_tests.step);

    // Dedicated test step for standalone MP3 decoding validation
    const mp3_tests = b.addTest(.{
        .root_module = audio_test_mod,
        .filters = &.{"Mp3Decoder test_video_mp3"},
    });
    const run_mp3_tests = b.addRunArtifact(mp3_tests);
    const test_mp3_step = b.step("test-mp3", "Run standalone MP3 decoding tests");
    test_mp3_step.dependOn(&run_mp3_tests.step);

    // Dedicated test step for standalone DTS decoding validation
    const dts_tests = b.addTest(.{
        .root_module = audio_test_mod,
        .filters = &.{"DtsDecoder"},
    });
    const run_dts_tests = b.addRunArtifact(dts_tests);
    const test_dts_step = b.step("test-dts", "Run standalone DTS decoding tests");
    test_dts_step.dependOn(&run_dts_tests.step);

    // Dedicated test step for running all heavy audio transcoding tests
    const all_audio_tests = b.addTest(.{
        .root_module = audio_test_mod,
        .filters = &.{ "Ac3Decoder", "Eac3Decoder", "AacDecoder", "Mp3Decoder", "DtsDecoder", "StreamAudioTranscoder", "Inspect native AAC" },
    });
    const run_all_audio_tests = b.addRunArtifact(all_audio_tests);
    const test_audio_step = b.step("test-audio", "Run all heavy audio transcoding tests");
    test_audio_step.dependOn(&run_all_audio_tests.step);

    // Dedicated test step for Pure Zig video I-frame decoder pixel-accuracy verification against FFmpeg
    const video_options = b.addOptions();
    video_options.addOption([]const u8, "version", version);
    video_options.addOption(bool, "test_audio", false);
    video_options.addOption(bool, "test_video", true);

    const video_test_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    video_test_mod.addImport("httpx", httpx_dep.module("httpx"));
    video_test_mod.addImport("zembed", zembed_dep.module("zembed"));
    video_test_mod.addOptions("build_options", video_options);

    const video_tests = b.addTest(.{
        .root_module = video_test_mod,
        .filters = if (test_filter) |f| &.{f} else &.{"Video "},
    });
    const run_video_tests = b.addRunArtifact(video_tests);
    const test_video_step = b.step("test-video", "Run Pure Zig video I-frame decoder pixel-correlation tests vs FFmpeg");
    test_video_step.dependOn(&run_video_tests.step);

    // Just like flags, top level steps are also listed in the `--help` menu.
    //
    // The Zig build system is entirely implemented in userland, which means
    // that it cannot hook into private compiler APIs. All compilation work
    // orchestrated by the build system will result in other Zig compiler
    // subcommands being invoked with the right flags defined. You can observe
    // these invocations when one fails (or you pass a flag to increase
    // verbosity) to validate assumptions and diagnose problems.
    //
    // Lastly, the Zig build system is relatively simple and self-contained,
    // and reading its source code will allow you to master it.
}
