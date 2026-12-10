pub const PatternError = error{
    Empty,
    InvalidInterval,
    InvalidFrequency,
    InvalidIntensity,
};

pub fn describe(err: PatternError) []const u8 {
    return switch (err) {
        error.Empty => "a pattern must contain at least one frame",
        error.InvalidInterval => "pulse interval is outside 10..1000 ms",
        error.InvalidFrequency => "pulse frequency cannot be represented as an interval",
        error.InvalidIntensity => "pulse intensity is outside 0..100",
    };
}
