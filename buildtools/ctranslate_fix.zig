const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const alloc = init.gpa;
    const io = init.io;
    var args = try init.minimal.args.iterateAllocator(alloc);
    defer args.deinit();
    _ = args.skip();

    // Extract the first argument (Input File)
    const input_path = args.next() orelse {
        std.debug.print("Usage: {s} <input_file> <output_file>\n", .{"modifier"});
        return error.MissingInputFile;
    };

    // Extract the second argument (Output File)
    const output_path = args.next() orelse {
        std.debug.print("Usage: {s} <input_file> <output_file>\n", .{"modifier"});
        return error.MissingOutputFile;
    };

    // Open and read the INPUT file using the std.Io system
    const cwd = std.Io.Dir.cwd();
    const in_file = try cwd.openFile(io, input_path, .{});
    defer in_file.close(io);

    var file_buffer: [4096]u8 = undefined;
    var reader = in_file.reader(io, &file_buffer);

    const out_file = try cwd.createFile(io, output_path, .{});
    defer out_file.close(io);
    // Setup buffered streaming writer
    var out_buf: [4096]u8 = undefined;
    var writer = out_file.writerStreaming(io, &out_buf);
    const out = &writer.interface;

    var replace_buff: [4096]u8 = undefined;

    // 4. Loop until the end of the file (EOF)
    while (try reader.interface.takeDelimiter('\n')) |line| {
        // Perform the replacement
        for (search_replace) |v| {
            const search = v[0];
            const start_index = std.mem.find(u8, line, search);
            if (start_index) |i| {
                const start = line[0..i];
                const replace = v[1];
                const end = line[i + search.len ..];
                const new_line = try std.fmt.bufPrint(&replace_buff, "{s}{s}{s}", .{ start, replace, end });
                try out.print("{s}\n", .{new_line});
                break;
            }
        } else {
            try out.print("{s}\n", .{line});
        }
    }
    try out.flush();

    const stdout = std.Io.File.stdout();
    try stdout.writeStreamingAll(io, "File transformed successfully!\n");
}

// Not sure why it can't infer array size
const search_replace: [7]struct { []const u8, []const u8 } = .{
    .{ "@as(c_int, result) += 1;", "result += 1; // Fixed translation!" },
    .{ "@as(c_int, sem_hdl.*.count) += 1;", "sem_hdl.*.count += 1; // Fixed translation!" },
    .{ "@as(c_int, sem_hdl.*.count) -= 1;", "sem_hdl.*.count -= 1; // Fixed translation!" },
    .{ thing1, "// Fixed translation!" },
    .{ thing2, "// Fixed translation!" },
    .{ thing3, "// Fixed translation!" },
    .{ thing4, "// Fixed translation!" },
};

const thing1 =
    \\if (!(@sizeOf(tusb_desc_endpoint_t) == @as(c_uint, 7))) @compileError("static assertion failed \"size is not correct\"");
;
const thing2 =
    \\if (!(@sizeOf(tusb_control_request_t) == @as(c_uint, 8))) @compileError("static assertion failed \"size is not correct\"");
;
const thing3 =
    \\if (!(@sizeOf(cdc_line_control_state_t) == @as(c_uint, 2))) @compileError("static assertion failed \"size is not correct\"");
;
const thing4 =
    \\if (!(@sizeOf(cdc_acm_capability_t) == @as(c_uint, 1))) @compileError("static assertion failed \"mostly problem with compiler\"");
;
