const std = @import("std");
const microzig = @import("microzig");
const tinyusb = @import("tinyusb");

const time = microzig.hal.time;

var _initialized: bool = false;
var _wait_terminal = false;

/// Initialized USB interface and logging.
/// If watch_boot_cmd is enable it will also watch for a magic baud rate to attempt to send a reboot.
/// May not be valid for all chip/board etc. types
pub fn init(wait_terminal_conn: bool) void {
    _ = tinyusb.tud_init(0);
    _initialized = true;

    // Waits for terminal connection.
    if (wait_terminal_conn) {
        while (!tinyusb.tud_cdc_connected()) {
            tinyusb.tud_task();
        }
    }

    write("===================== USB Logging Initialized =====================\r\n", .{});
}
/// wait time before giving up on writing - once reached this will not reset until there is
/// a write can be completed (the fifo has space again - may loose data)
const write_timeout_ms = 1000;
var write_timeout_occurred: bool = false;

// Create a buffer with a overflow message appended
// TODO: how can we move the overflow message adding into something else
const tx_buff_len = 128;
const overflow_msg = "... \r\n";
const blank_msg: [tx_buff_len]u8 = @splat(' ');
var tx_full_buff: [tx_buff_len + overflow_msg.len]u8 = (blank_msg ++ overflow_msg).*;
const tx_buff_partial = tx_full_buff[0..128];

pub fn write(comptime fmt: []const u8, args: anytype) void {
    const next_time = time.get_time_since_boot().add_duration(.from_ms(write_timeout_ms));
    if (tinyusb.tud_cdc_connected()) {
        // if there is an overflow, write what we can and append the overflow message.
        var text = std.fmt.bufPrint(tx_buff_partial, fmt, args) catch tx_full_buff[0..tx_full_buff.len];
        while (text.len > 0) {
            while (tinyusb.tud_cdc_write_available() == 0) {
                tinyusb.tud_task();
                // If timeout occurs we'll start dropping data (not waiting for avalible).
                // until a successful write occurs
                if (write_timeout_occurred or next_time.is_reached_by(time.get_time_since_boot())) {
                    write_timeout_occurred = true;
                    break;
                }
            } else {
                write_timeout_occurred = false;
            }
            const write_len = tinyusb.tud_cdc_write(
                @ptrCast(text),
                text.len,
            );
            text = text[write_len..text.len];
            if (write_len == 0)
                break;
            _ = tinyusb.tud_cdc_write_flush();
        }
    }
}

pub fn read(buff: []u8) []u8 {
    const count = tinyusb.tud_cdc_read(&buff, buff.len);
    return buff[0..count];
}

pub fn log(
    comptime level: std.log.Level,
    comptime scope: @TypeOf(.EnumLiteral),
    comptime format: []const u8,
    args: anytype,
) void {
    const level_prefix = comptime "[{}.{:0>6}] " ++ level.asText();
    const prefix = comptime level_prefix ++ switch (scope) {
        .default => ": ",
        else => " (" ++ @tagName(scope) ++ "): ",
    };

    const current_time = time.get_time_since_boot();
    const seconds = current_time.to_us() / std.time.us_per_s;
    const microseconds = current_time.to_us() % std.time.us_per_s;
    write(prefix ++ format ++ "\r\n", .{ seconds, microseconds } ++ args);
}
