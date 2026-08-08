const std = @import("std");
const Build = std.Build;

pub const DEFAULT_VID = 0xcafe;
pub const DEFAULT_PID = 0xefac;

/// Add microzig module to relivant tusb modules.
pub fn addMicroZig(tusb_dep: *Build.Dependency, microzig: *Build.Module) void {
    const tusb_mod = tusb_dep.module("tusb");
    tusb_mod.addImport("microzig", microzig);
    tusb_mod.import_table.get("port").?.addImport("microzig", microzig);

    // We also do the c translate here because we are currently copying the include directories
    // from the tusb_lib module (which may include external directories)
    addCTranslate(tusb_dep);
}

fn addCTranslate(tusb_dep: *Build.Dependency) void {
    const b = tusb_dep.builder;
    const tiny_usb_dep = b.dependency("tusb", .{});
    const tusb_src = tiny_usb_dep.path("src");

    const tinyusb_c = b.addTranslateC(.{
        .root_source_file = tusb_src.path(b, "tusb.h"),
        .target = tusb_dep.module("tusb_lib").resolved_target.?,
        .optimize = .ReleaseFast,
        .link_libc = false,
    });

    tinyusb_c.addIncludePath(tusb_src);

    // Not sure where these are suposed to come from but it was apparently lost after Zig 0.15
    tinyusb_c.defineCMacro("wint_t", "unsigned int");

    // don't care to expose port spesific functions etc.???
    tinyusb_c.defineCMacro("CFG_TUSB_MCU", "OPT_MCU_NONE");
    tinyusb_c.defineCMacro("CFG_TUSB_OS", "OPT_OS_NONE");

    // copying includes from
    // TODO: is there a better way?
    var tmp = tusb_dep.module("tusb_lib").include_dirs; // makes copy
    const iter = tmp.toOwnedSlice(b.allocator) catch unreachable;
    for (iter) |incl_dir| {
        tinyusb_c.addIncludePath(incl_dir.path);
    }

    // Do override for some translation issues with zig 0.17.x (not sure which)
    // Done by compl9ining a helper executable.
    const original_translation = tinyusb_c.getOutput();
    const translate_fix_exe = b.addExecutable(.{
        .name = "ctrans_fix",
        .root_module = tusb_dep.module("ctranslate_fix"),
    });
    const translate_fix = b.addRunArtifact(translate_fix_exe);
    translate_fix.addFileArg(original_translation);

    const final_translation = translate_fix.addOutputFileArg2("final_header.zig", .{});
    const tusb_api = b.createModule(.{ .root_source_file = final_translation });

    // end override
    // const tusb_api = tinyusb_c.createModule();

    const tusb_mod = tusb_dep.module("tusb");
    tusb_mod.addImport("tinyusb", tusb_api);
}

/// Modules:  tinyusb_api
/// Artifacts: tinyusb_lib
/// Should be able to get the two modules and add them as imports
/// Then add the object to FW.
pub fn build(b: *Build) !void {

    // Build Library...
    const target = b.standardTargetOptions(.{});
    const optimize: std.builtin.OptimizeMode = .ReleaseFast; // b.standardOptimizeOption(.{});
    const module = b.addModule("tusb_lib", .{
        .link_libc = false,
        .target = target,
        // seems important to release fast to avoid some extra symbols that don't resolve
        .optimize = optimize,
    });
    // Overwrite the fast function section like this... Not sure it's the best way
    const wf_step = b.addWriteFile("tusb.h", tusb_h_contents);
    module.addIncludePath(wf_step.getDirectory());

    // TinyUSB src folder
    const tusb_dep = b.dependency("tusb", .{});
    const tusb_src = tusb_dep.path("src");
    module.addIncludePath(tusb_src);
    for (tinyusb_source_files) |file| {
        module.addCSourceFile(.{ .file = tusb_src.path(b, file) });
    }

    // Add libc for embedded
    const newlib_dep = b.dependency("newlib", .{});
    module.addIncludePath(newlib_dep.path("newlib/libc/include"));

    // Add port
    const port_mod = createPort(b, module);

    // Add default if aproprate
    const enable_default = b.option(
        bool,
        "enable_default_config",
        "If set, debug logging will be enabled",
    ) orelse false;
    if (enable_default) {
        addDefaultCdc(b, module);
    }

    const enable_debug = b.option(
        bool,
        "enable_debug_logging",
        "If set, debug logging will be enabled",
    ) orelse false;
    if (enable_debug) {
        enableDebug(module);
    }

    const tinyusb = b.addLibrary(.{
        .linkage = .static,
        .name = "tinyusb_lib",
        .root_module = module,
        .use_llvm = true,
    });
    _ = b.installArtifact(tinyusb);

    const tusb_mod = b.addModule(
        "tusb",
        .{ .root_source_file = b.path("src/tusb_api.zig") },
    );

    tusb_mod.addImport("port", port_mod);

    _ = b.addModule("ctranslate_fix", .{
        .root_source_file = b.path("buildtools/ctranslate_fix.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .link_libc = true,
    });
}

const tusb_h_contents =
    \\#include_next "tusb.h"
    \\#define TU_ATTR_FAST_FUNC       __attribute__((section(".ram_text")))
    \\
    \\#ifdef remove_volatile_cast
    \\#undef remove_volatile_cast
    \\#endif
    \\#define remove_volatile_cast(type, val) ((type)(uintptr_t)(val))
;

const PortOptions = enum {
    RP2040,
    None,
};

/// Add chip specific things to built library
fn createPort(b: *Build, module: *Build.Module) *Build.Module {
    const port_selected = b.option(
        PortOptions,
        "port",
        "Select TinyUsb Port (if supported) default to None",
    ) orelse @panic("Must include port option");
    return switch (port_selected) {
        .RP2040 => blk: {
            module.addCMacro("CFG_TUSB_MCU", "OPT_MCU_RP2040");
            module.addCMacro("CFG_TUSB_OS", "OPT_OS_NONE");
            module.addCMacro("PICO_RP2040", "1");
            module.addCMacro("BOARD_TUD_RHPORT", "0");
            module.addCMacro("PICO_RP2040_USB_FAST_IRQ", "1");
            module.addCMacro("__not_in_flash(group)", "__attribute__((section(\".ram_text\")))");

            // add empty files for pico headers to be happy
            // TODO: empty seems to work but maybe we'd prefer to add something.
            const wf_step = b.addWriteFiles();
            _ = wf_step.add("pico/config_autogen.h", "");
            _ = wf_step.add("pico/version.h", "");
            module.addIncludePath(wf_step.getDirectory());
            // pico-sdk headers
            addPicoSdkInclude(b, module);

            break :blk b.createModule(.{
                .root_source_file = b.path("src/ports/rp2xxx.zig"),
            });
        },
        .None => blk: {
            module.addCMacro("CFG_TUSB_MCU", "OPT_MCU_NONE");
            module.addCMacro("CFG_TUSB_OS", "OPT_OS_NONE");
            break :blk b.createModule(.{
                .root_source_file = b.path("src/ports/none.zig"),
            });
        },
    };
}

/// Enables debug logging in the generated tusb library
fn enableDebug(module: *Build.Module) void {
    // Add printf implementation
    const prntf_dep = module.owner.lazyDependency("printf", .{});
    if (prntf_dep) |dep| {
        module.addIncludePath(dep.path(""));
        module.addCSourceFile(.{ .file = dep.path("printf.c") });
        module.addCMacro("CFG_TUSB_DEBUG_PRINTF", "printf_");
        module.addCMacro("snprintf", "snprintf_");
        module.addCMacro("CFG_TUSB_DEBUG", "3");
    }
}

/// List of all .c files in the tinyUSB src directory less the portable directory files
/// tinyusb does a good job only compiling based on options selected.
const tinyusb_source_files = [_][]const u8{
    "tusb.c",
    "device/usbd.c",
    "device/usbd_control.c",
    "class/msc/msc_host.c",
    "class/msc/msc_device.c",
    "class/cdc/cdc_host.c",
    "class/cdc/cdc_rndis_host.c",
    "class/cdc/cdc_device.c",
    "class/dfu/dfu_rt_device.c",
    "class/dfu/dfu_device.c",
    "class/video/video_device.c",
    "class/usbtmc/usbtmc_device.c",
    "class/vendor/vendor_host.c",
    "class/vendor/vendor_device.c",
    "class/net/ecm_rndis_device.c",
    "class/net/ncm_device.c",
    // "class/mtp/mtp_device.c", not available in older tinyusb compatible with sdk?
    "class/audio/audio_device.c",
    "class/bth/bth_device.c",
    "class/midi/midi_device.c",
    // "class/midi/midi_host.c", not available in older tinyusb compatible with sdk?
    "class/hid/hid_device.c",
    "class/hid/hid_host.c",
    "host/usbh.c",
    "host/hub.c",
    "common/tusb_fifo.c",
    "typec/usbc.c",
    "portable/raspberrypi/rp2040/rp2040_usb.c",
    "portable/raspberrypi/rp2040/dcd_rp2040.c",
};

fn addPicoSdkInclude(b: *std.Build, m: *std.Build.Module) void {
    const pico_sdk_dep = b.lazyDependency("pico_sdk", .{});
    if (pico_sdk_dep) |pico_dep| {
        for (rp_2040_includes) |dir| {
            m.addIncludePath(pico_dep.path(dir));
        }
    }
}

const rp_2040_includes = [_][]const u8{
    "src",
    "src/common/pico_base_headers/include",
    "src/common/pico_time/include",
    "src/rp2_common/pico_platform_compiler/include",
    "src/rp2_common/pico_platform_sections/include",
    "src/rp2_common/pico_platform_panic/include",
    "src/rp2_common/pico_platform_common/include",
    "src/rp2_common/hardware_timer/include",
    "src/rp2_common/hardware_base/include",
    "src/common/pico_sync/include",
    "src/rp2_common/hardware_sync/include",
    "src/rp2_common/hardware_sync_spin_lock/include",
    "src/rp2_common/hardware_irq/include",
    "src/rp2_common/hardware_resets/include",
    // I think these are the only things that would need to change for RP2350
    "src/rp2040/pico_platform/include",
    "src/rp2040/hardware_structs/include",
    "src/rp2040/hardware_regs/include",
    "src/rp2040/hardware_regs/include",
    "src/rp2040/hardware_structs/include",
};

fn addDefaultCdc(b: *Build, module: *Build.Module) void {
    module.addIncludePath(b.path("src/tusb_cdc_logging"));
    module.addCSourceFile(.{ .file = module.owner.path("src/tusb_cdc_logging/tusb_cdc_desc.c") });
    const vid_str = std.fmt.comptimePrint("0x{x}", .{DEFAULT_VID});
    module.addCMacro("USB_VID", vid_str);
    const pid_str = std.fmt.comptimePrint("0x{x}", .{DEFAULT_PID});
    module.addCMacro("USB_PID", pid_str);
}
