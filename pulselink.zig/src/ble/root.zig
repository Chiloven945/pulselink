const builtin = @import("builtin");

pub const backend = if (builtin.os.tag == .linux or builtin.os.tag == .windows)
    @import("backend.zig")
else
    @import("unsupported.zig");

pub const Backend = backend.Backend;
pub const Options = backend.Options;
