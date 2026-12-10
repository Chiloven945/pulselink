pub const RuntimeError = error{
    NotReady,
    Busy,
    Timeout,
    AckTimeout,
    Closed,
    Canceled,
    Disconnected,
    SafetyLimit,
    ReconnectFailed,
    Transport,
    Unsupported,
    OutOfMemory,
};

pub fn describe(err: RuntimeError) []const u8 {
    return switch (err) {
        error.NotReady => "session is not ready",
        error.Busy => "session queue or reply table is full",
        error.Timeout => "operation timed out",
        error.AckTimeout => "device did not acknowledge the intensity request",
        error.Closed => "session is closed",
        error.Canceled => "operation was canceled",
        error.Disconnected => "device is disconnected",
        error.SafetyLimit => "requested intensity exceeds the safety policy",
        error.ReconnectFailed => "reconnect attempts were exhausted",
        error.Transport => "BLE transport failed",
        error.Unsupported => "operation is not supported",
        error.OutOfMemory => "allocation failed",
    };
}
