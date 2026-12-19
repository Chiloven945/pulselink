const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const zig_ble_dep = b.dependency("zig_ble", .{ .target = target, .optimize = optimize });
    const websocket_dep = b.dependency("websocket", .{ .target = target, .optimize = optimize });

    const util = b.addModule("pulselink_util", .{
        .root_source_file = b.path("src/util/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const core = b.addModule("pulselink_core", .{
        .root_source_file = b.path("src/core/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const pattern = b.addModule("pulselink_pattern", .{
        .root_source_file = b.path("src/pattern/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "pulselink_core", .module = core }},
    });

    const protocol = b.addModule("pulselink_protocol", .{
        .root_source_file = b.path("src/protocol/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "pulselink_core", .module = core },
            .{ .name = "pulselink_pattern", .module = pattern },
        },
    });

    const transport = b.addModule("pulselink_transport", .{
        .root_source_file = b.path("src/transport/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "pulselink_core", .module = core }},
    });

    const runtime = b.addModule("pulselink_runtime", .{
        .root_source_file = b.path("src/runtime/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "pulselink_core", .module = core },
            .{ .name = "pulselink_pattern", .module = pattern },
            .{ .name = "pulselink_protocol", .module = protocol },
            .{ .name = "pulselink_transport", .module = transport },
            .{ .name = "pulselink_util", .module = util },
        },
    });

    const ble = b.addModule("pulselink_ble", .{
        .root_source_file = b.path("src/ble/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "pulselink_core", .module = core },
            .{ .name = "pulselink_transport", .module = transport },
            .{ .name = "zig_ble", .module = zig_ble_dep.module("Zig_BLE") },
        },
    });

    const device = b.addModule("pulselink_device", .{
        .root_source_file = b.path("src/device/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "pulselink_core", .module = core },
            .{ .name = "pulselink_protocol", .module = protocol },
            .{ .name = "pulselink_transport", .module = transport },
            .{ .name = "pulselink_runtime", .module = runtime },
        },
    });

    const facade = b.addModule("pulselink", .{
        .root_source_file = b.path("src/pulselink.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "pulselink_core", .module = core },
            .{ .name = "pulselink_pattern", .module = pattern },
            .{ .name = "pulselink_protocol", .module = protocol },
            .{ .name = "pulselink_transport", .module = transport },
            .{ .name = "pulselink_runtime", .module = runtime },
            .{ .name = "pulselink_device", .module = device },
        },
    });

    const ws = b.addModule("pulselink_ws", .{
        .root_source_file = b.path("src/ws/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "pulselink_core", .module = core },
            .{ .name = "pulselink_protocol", .module = protocol },
            .{ .name = "pulselink_util", .module = util },
            .{ .name = "websocket", .module = websocket_dep.module("websocket") },
        },
    });

    const test_step = b.step("test", "Run unit tests");
    const check_step = b.step("check", "Compile all modules for the target");
    inline for (.{ util, core, pattern, protocol, transport, runtime, ble, ws, device, facade }) |module| {
        const tests = b.addTest(.{ .root_module = module });
        check_step.dependOn(&tests.step);
        const run_tests = b.addRunArtifact(tests);
        if (module == device) {
            const path = b.option([]const u8, "scenarios", "Path to the mock GATT scenario file") orelse "../spec/scenarios/gatt.json";
            run_tests.setEnvironmentVariable("PULSELINK_SCENARIOS", path);
            run_tests.has_side_effects = true;
            b.step("test-device", "Run mock GATT scenarios and discovery tests").dependOn(&run_tests.step);
        }
        if (module == protocol) {
            run_tests.has_side_effects = true;
            b.step("test-protocol", "Run protocol tests and shared vectors").dependOn(&run_tests.step);
        }
        if (module == runtime) b.step("test-runtime", "Run Coyote V3 session tests").dependOn(&run_tests.step);
        if (module == ws) b.step("test-ws", "Run WebSocket tests").dependOn(&run_tests.step);
        test_step.dependOn(&run_tests.step);
    }

    const exe = b.addExecutable(.{
        .name = "pulselink_probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "pulselink_core", .module = core },
                .{ .name = "pulselink_pattern", .module = pattern },
                .{ .name = "pulselink_protocol", .module = protocol },
                .{ .name = "pulselink_transport", .module = transport },
                .{ .name = "pulselink_runtime", .module = runtime },
            },
        }),
    });
    b.installArtifact(exe);

    if (target.result.os.tag != .windows) {
        const ws_smoke = b.addExecutable(.{
            .name = "ws_smoke",
            .root_module = b.createModule(.{
                .root_source_file = b.path("examples/ws_smoke.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "pulselink_ws", .module = ws },
                    .{ .name = "pulselink_protocol", .module = protocol },
                    .{ .name = "websocket", .module = websocket_dep.module("websocket") },
                },
            }),
        });
        b.installArtifact(ws_smoke);
        const ws_run = b.addRunArtifact(ws_smoke);
        b.step("ws-smoke", "Run the WebSocket smoke test").dependOn(&ws_run.step);
    }

    const ble_probe = b.addExecutable(.{
        .name = "ble_probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/ble_probe.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "pulselink_ble", .module = ble },
                .{ .name = "pulselink_core", .module = core },
            },
        }),
    });
    b.installArtifact(ble_probe);
    const ble_run = b.addRunArtifact(ble_probe);
    b.step("ble-probe", "Scan for BLE devices").dependOn(&ble_run.step);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    const run_step = b.step("run", "Run the protocol probe");
    run_step.dependOn(&run_cmd.step);
}
