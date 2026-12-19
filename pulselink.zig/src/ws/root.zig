pub const options = @import("options.zig");
pub const errors = @import("error.zig");
pub const socket = @import("socket.zig");

pub const Options = options.Options;
pub const SocketState = options.SocketState;
pub const SocketEvent = options.SocketEvent;
pub const EventId = options.EventId;
pub const WsEvent = options.WsEvent;
pub const WsError = errors.WsError;
pub const Socket = socket.Socket;
pub const AppClient = socket.AppClient;
pub const Devices = socket.Devices;
pub const OperationResult = socket.OperationResult;
pub const DeviceSnapshot = socket.DeviceSnapshot;
pub const Device = socket.Device;

test {
    @import("std").testing.refAllDecls(@This());
}
