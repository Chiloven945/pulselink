pub const profile = @import("profile.zig");
pub const client = @import("client.zig");

pub const DeviceProfile = profile.DeviceProfile;
pub const coyote_v3 = profile.coyote_v3;
pub const classify = profile.classify;
pub const Client = client.Client;
pub const DeviceError = client.DeviceError;
pub const AccessorySession = @import("accessory.zig").AccessorySession;
pub const AccessoryMessage = @import("accessory.zig").Message;

test {
    _ = client;
    _ = profile;
    _ = @import("accessory.zig");
    _ = @import("gatt_scenarios.zig");
}
