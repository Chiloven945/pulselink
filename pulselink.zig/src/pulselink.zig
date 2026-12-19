const core = @import("pulselink_core");
const pattern = @import("pulselink_pattern");
const protocol = @import("pulselink_protocol");
const transport = @import("pulselink_transport");
const runtime = @import("pulselink_runtime");
const device = @import("pulselink_device");

pub const core_types = core;
pub const pattern_types = pattern;
pub const protocol_types = protocol;
pub const transport_types = transport;
pub const runtime_types = runtime;
pub const device_types = device;

pub const Uuid = core.Uuid;
pub const BleAddress = core.BleAddress;
pub const Channel = core.Channel;
pub const ChannelMap = core.ChannelMap;
pub const Intensity = core.Intensity;
pub const IntensityDelta = core.IntensityDelta;
pub const Pressure = core.Pressure;
pub const BatteryLevel = core.BatteryLevel;
pub const Observed = core.Observed;
pub const DeviceKind = core.DeviceKind;
pub const DeviceState = core.DeviceState;

pub const PulseInterval = pattern.PulseInterval;
pub const PulseIntensity = pattern.PulseIntensity;
pub const PulseSample = pattern.PulseSample;
pub const ChannelFrame = pattern.ChannelFrame;
pub const StereoFrame = pattern.StereoFrame;
pub const Pattern = pattern.Pattern;
pub const PatternCursor = pattern.PatternCursor;

pub const DeviceClient = device.Client;
pub const profile = device.profile;
pub const coyote_v3 = device.coyote_v3;
pub const RuntimeConfig = runtime.Config;
pub const CoyoteV3Session = runtime.Session;
pub const AccessorySession = device.AccessorySession;
pub const AccessoryMessage = device.AccessoryMessage;
pub const CoyoteV2Intensity = protocol.coyote.v2.CoyoteV2Intensity;
pub const PwmPulse = protocol.coyote.v2.PwmPulse;
pub const CoyoteV3Event = runtime.CoyoteV3Event;
pub const SessionResult = runtime.Result;

pub const TransportBackend = transport.Backend;
pub const TransportError = transport.Error;
pub const ScanFilter = transport.ScanFilter;
pub const DiscoveredDevice = transport.DiscoveredDevice;
pub const WriteMode = transport.WriteMode;
pub const freeScanResults = transport.freeScanResults;
