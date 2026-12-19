package top.chiloven.pulselink.java.device;

public sealed interface PawPrintsMessage {

    record DeviceInfo(
            int color,
            int deviceType,
            int battery
    ) implements PawPrintsMessage {

    }

    record Activated(
            int color,
            int eventId,
            int parameter
    ) implements PawPrintsMessage {

    }

    record Deactivated(
            int color,
            int eventId
    ) implements PawPrintsMessage {

    }

    record Parameter(
            int color,
            int eventId,
            int parameter
    ) implements PawPrintsMessage {

    }

    record Sensor(
            int color,
            int sequence,
            int button,
            int acceleration,
            int x,
            int y,
            int z,
            int voltage
    ) implements PawPrintsMessage {

    }

    record Angles(
            int xMin,
            int xMax,
            int yMin,
            int yMax,
            int zMin,
            int zMax
    ) implements PawPrintsMessage {

    }

}
