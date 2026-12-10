pub const ProtocolError = error{
    InvalidLength,
    InvalidHeader,
    InvalidSequence,
    ValueOutOfRange,
    InvalidPulseFrame,
    InvalidActionType,
    InvalidParameters,
    InvalidJson,
    UnsupportedVersion,
};

pub fn describe(err: ProtocolError) []const u8 {
    return switch (err) {
        error.InvalidLength => "wire value has the wrong length",
        error.InvalidHeader => "wire value has an unknown header byte",
        error.InvalidSequence => "sequence is outside 0..15",
        error.ValueOutOfRange => "wire value is outside the allowed range",
        error.InvalidPulseFrame => "pulse frame has the wrong shape or length",
        error.InvalidActionType => "device operation type is unsupported",
        error.InvalidParameters => "device operation parameters are inconsistent",
        error.InvalidJson => "JSON payload does not match the protocol schema",
        error.UnsupportedVersion => "protocol version is unsupported",
    };
}
