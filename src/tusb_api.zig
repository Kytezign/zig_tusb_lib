// import port spesific exports
// import tusb c translate?
pub const api = @import("tinyusb");
pub const cdc_logging = @import("tusb_cdc_logging/tusb_log.zig");

// port may have some exported symbols so ensure they get compiled.
pub const port = @import("port");
comptime {
    _ = port;
}
