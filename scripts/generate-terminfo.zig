// Generate resources from the pinned upstream definition; never edit the output.
const std = @import("std");
const upstream = @import("ghostty-terminfo");
pub fn main(init: std.process.Init) !void {
    var buffer: [4096]u8 = undefined;
    var output = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    try upstream.ghostty.encode(&output.interface);
    try output.interface.flush();
}
