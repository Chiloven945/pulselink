using PulseLink.Transport;

namespace PulseLink.Devices;

[Flags]
public enum DeviceCapabilities
{
    None = 0,
    Battery = 1,
    Waveform = 2,
    Intensity = 4,
    Trigger = 8,
    Pressure = 16,
    Vibration = 32,
    Buttons = 64
}

public sealed record DeviceProfile(
    DeviceKind Kind,
    string Name,
    Guid Service,
    DeviceCapabilities Capabilities);

public sealed record DiscoveredDevice(
    DeviceId Id,
    string? Name,
    DeviceProfile Profile,
    bool IsCandidate = false)
{
    public DeviceKind Kind => Profile.Kind;
}

public static class DeviceProfiles
{
    private const DeviceCapabilities Stimulator =
        DeviceCapabilities.Battery
        | DeviceCapabilities.Intensity
        | DeviceCapabilities.Waveform;

    private static readonly Guid Control = GattAddress.Expand(0x180C);

    private static readonly DeviceProfile[] All;

    static DeviceProfiles()
    {
        All =
        [
            CoyoteV2,
            CoyoteV3,
            PawPrints10,
            PawPrints11,
            Civet,
            Opossum
        ];
    }

    public static DeviceProfile CoyoteV2 { get; } = new(
        DeviceKind.CoyoteV2,
        "D-LAB ESTIM01",
        GattAddress.Expand(0x180B),
        Stimulator);

    public static DeviceProfile CoyoteV3 { get; } = new(
        DeviceKind.CoyoteV3,
        "47L121000",
        Control,
        Stimulator);

    public static DeviceProfile PawPrints10 { get; } = new(
        DeviceKind.PawPrints10,
        "47L120100",
        Control,
        DeviceCapabilities.Trigger | DeviceCapabilities.Battery);

    public static DeviceProfile PawPrints11 { get; } = new(
        DeviceKind.PawPrints11,
        "47L120300",
        Control,
        DeviceCapabilities.Trigger | DeviceCapabilities.Battery);

    public static DeviceProfile Civet { get; } = new(
        DeviceKind.Civet,
        "47L124000",
        Control,
        DeviceCapabilities.Pressure | DeviceCapabilities.Battery);

    public static DeviceProfile Opossum { get; } = new(
        DeviceKind.Opossum,
        "47L127000",
        Control,
        DeviceCapabilities.Intensity
        | DeviceCapabilities.Buttons
        | DeviceCapabilities.Vibration
        | DeviceCapabilities.Battery);

    public static DiscoveredDevice? Identify(Advertisement device, DeviceProfile? requested = null)
    {
        var profile = All.FirstOrDefault(p =>
            device.Name?.StartsWith(p.Name, StringComparison.Ordinal) == true);

        return (profile, requested) switch
        {
            (not null, null)
                => new DiscoveredDevice(device.Id, device.Name, profile),

            (not null, var r)
                when r == profile
                => new DiscoveredDevice(device.Id, device.Name, profile),

            (not null, _)
                => null,
            _
                when !string.IsNullOrWhiteSpace(device.Name)
                => null,

            var (_, r)
                when r == CoyoteV3
                && device.Services.Contains(Control)
                => new DiscoveredDevice(device.Id, device.Name, CoyoteV3, true),

            var (_, r)
                when (r == null || r == CoyoteV2)
                && device.Services.Contains(CoyoteV2.Service)
                => new DiscoveredDevice(device.Id, device.Name, CoyoteV2, true),

            _
                => null
        };
    }
}