const core = @import("pulselink_core");

pub const service_control = core.Uuid.from16(0x180C);
pub const char_write = core.Uuid.from16(0x150A);
pub const char_notify = core.Uuid.from16(0x150B);
pub const service_battery = core.Uuid.from16(0x180A);
pub const char_battery = core.Uuid.from16(0x1500);

pub const device_name = "47L121000";
pub const sensor_name = "47L120100";
