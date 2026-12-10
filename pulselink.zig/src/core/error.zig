pub const CoreError = error{
    InvalidIntensity,
    InvalidIntensityDelta,
    InvalidPressure,
    InvalidBattery,
    InvalidAddress,
    InvalidUuid,
};

pub fn describe(err: CoreError) []const u8 {
    return switch (err) {
        error.InvalidIntensity => "intensity is outside 0..200",
        error.InvalidIntensityDelta => "intensity delta is outside -200..200",
        error.InvalidPressure => "pressure value is outside the supported range",
        error.InvalidBattery => "battery level is outside 0..100",
        error.InvalidAddress => "Bluetooth address is malformed",
        error.InvalidUuid => "UUID is malformed",
    };
}
