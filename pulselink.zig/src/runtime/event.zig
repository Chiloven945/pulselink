const core = @import("pulselink_core");
const state = @import("state.zig");

pub const CoyoteV3Event = union(enum) {
    device: core.DeviceEvent,
    b1_mismatch: struct {
        expected: u8,
        received: u8,
    },
    ack_timeout: u8,
    pattern_started: state.PatternId,
    pattern_finished: struct {
        id: state.PatternId,
        reason: state.PlayEndReason,
    },
    lag: struct {
        behind_ms: u64,
    },
    reconnecting: struct {
        attempt: u32,
        delay_ms: u64,
    },
    reconnected,
    reconnect_failed: struct {
        attempts: u32,
    },
    closed,
};
