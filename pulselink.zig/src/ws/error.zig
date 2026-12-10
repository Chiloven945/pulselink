pub const WsError = error{
    InvalidUrl,
    ConnectFailed,
    HandshakeFailed,
    NotPaired,
    Closed,
    Disconnected,
    RpcTimeout,
    RpcFailed,
    InvalidParams,
    MessageTooLarge,
    OutOfMemory,
};

pub fn describe(err: WsError) []const u8 {
    return switch (err) {
        error.InvalidUrl => "WebSocket URL is invalid",
        error.ConnectFailed => "WebSocket connection failed",
        error.HandshakeFailed => "WebSocket handshake failed",
        error.NotPaired => "relay did not assign a target id",
        error.Closed => "socket is closed",
        error.Disconnected => "WebSocket disconnected",
        error.RpcTimeout => "RPC response timed out",
        error.RpcFailed => "app returned an RPC error",
        error.InvalidParams => "RPC parameters are invalid",
        error.MessageTooLarge => "WebSocket message exceeded the configured limit",
        error.OutOfMemory => "allocation failed",
    };
}
