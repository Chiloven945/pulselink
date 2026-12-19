package top.chiloven.pulselink.device

import top.chiloven.pulselink.core.*
import top.chiloven.pulselink.device.internal.*
import top.chiloven.pulselink.pattern.Pattern
import top.chiloven.pulselink.pattern.PulseInterval
import top.chiloven.pulselink.protocol.coyote.v2.CoyoteV2Intensity
import top.chiloven.pulselink.protocol.coyote.v2.PwmAb2
import top.chiloven.pulselink.protocol.coyote.v2.PwmPulse
import top.chiloven.pulselink.protocol.pawprints.Command50
import top.chiloven.pulselink.protocol.pawprints.Message
import top.chiloven.pulselink.runtime.CoyoteV3Session
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow

/** A connected local device session. */
public sealed interface LocalSession : AutoCloseable {

    public val kind: DeviceKind
    public val state: StateFlow<DeviceState>
    public val events: SharedFlow<LocalEvent>
    public suspend fun shutdown()

    public class CoyoteV2 internal constructor(
        private val impl: CoyoteV2SessionImpl,
    ) : LocalSession {

        override val kind: DeviceKind
            get() = impl.kind
        override val state: StateFlow<DeviceState>
            get() = impl.state
        override val events: SharedFlow<LocalEvent>
            get() = impl.events

        public val wireIntensity: PwmAb2
            get() = impl.wireIntensity

        public suspend fun setWireIntensity(channel: Channel, intensity: CoyoteV2Intensity): Unit =
            impl.setWireIntensity(channel, intensity)

        public suspend fun setIntensity(channel: Channel, intensity: Intensity): Unit =
            impl.setIntensity(channel, intensity)

        public suspend fun setPulse(channel: Channel, pulse: PwmPulse): Unit =
            impl.setPulse(channel, pulse)

        public suspend fun setPulse(channel: Channel, interval: PulseInterval): Unit =
            impl.setPulse(channel, interval)

        override suspend fun shutdown(): Unit =
            impl.shutdown()

        override fun close(): Unit =
            impl.close()

    }

    public class CoyoteV3 internal constructor(
        private val impl: CoyoteV3SessionImpl,
    ) : LocalSession {

        override val kind: DeviceKind
            get() = impl.kind
        override val state: StateFlow<DeviceState>
            get() = impl.state
        override val events: SharedFlow<LocalEvent>
            get() = impl.events

        public val runtime: CoyoteV3Session
            get() = impl.runtime

        public suspend fun setIntensity(channel: Channel, intensity: Intensity): Unit =
            impl.setIntensity(channel, intensity)

        public suspend fun adjustIntensity(channel: Channel, delta: IntensityDelta): Unit =
            impl.adjustIntensity(channel, delta)

        public suspend fun play(pattern: Pattern): Unit =
            impl.play(pattern)

        public suspend fun stop(): Unit =
            impl.stop()

        public suspend fun reconnect(): Unit =
            impl.reconnect()

        override suspend fun shutdown(): Unit =
            impl.shutdown()

        override fun close(): Unit =
            impl.close()

    }

    public class Opossum internal constructor(
        private val impl: OpossumSessionImpl,
    ) : LocalSession {

        override val kind: DeviceKind
            get() = impl.kind
        override val state: StateFlow<DeviceState>
            get() = impl.state
        override val events: SharedFlow<LocalEvent>
            get() = impl.events

        public suspend fun setIntensity(channel: Channel, intensity: Intensity): Unit =
            impl.setIntensity(channel, intensity)

        public suspend fun indicator(color: Int, buttons: Boolean): Unit =
            impl.indicator(color, buttons)

        public suspend fun pulse(channel: Channel, values: List<Int>): Unit =
            impl.pulse(channel, values)

        public suspend fun display(a: Intensity, b: Intensity): Unit =
            impl.display(a, b)

        override suspend fun shutdown(): Unit =
            impl.shutdown()

        override fun close(): Unit =
            impl.close()

    }

    public class Civet internal constructor(
        private val impl: CivetSessionImpl,
    ) : LocalSession {

        override val kind: DeviceKind
            get() = impl.kind
        override val state: StateFlow<DeviceState>
            get() = impl.state
        override val events: SharedFlow<LocalEvent>
            get() = impl.events

        public suspend fun startPressure(color: Int = 0): Unit =
            impl.startPressure(color)

        public suspend fun stopPressure(color: Int = 0): Unit =
            impl.stopPressure(color)

        public suspend fun resetPressure(): Unit =
            impl.resetPressure()

        public suspend fun setOrientation(value: Int): Unit =
            impl.setOrientation(value)

        override suspend fun shutdown(): Unit =
            impl.shutdown()

        override fun close(): Unit =
            impl.close()

    }

    public class PawPrints internal constructor(
        private val impl: PawPrintsSessionImpl,
    ) : LocalSession {

        /** Subscribe before enabling sensor output. Slow collectors can miss older samples. */
        public val messages: SharedFlow<Message>
            get() = impl.messages

        override val kind: DeviceKind
            get() = impl.kind
        override val state: StateFlow<DeviceState>
            get() = impl.state
        override val events: SharedFlow<LocalEvent>
            get() = impl.events

        public suspend fun noTrigger(color: Int = 0): Unit =
            impl.noTrigger(color)

        public suspend fun configure(command: Command50): Unit =
            impl.configure(command)

        public suspend fun resetParameter(): Unit =
            impl.resetParameter()

        public suspend fun autoDetectAngles(): Unit =
            impl.autoDetectAngles()

        public suspend fun shoulderLight(color: Int): Unit =
            impl.shoulderLight(color)

        public suspend fun shoulderLightFlash(colorA: Int, colorB: Int, speed: Int): Unit =
            impl.shoulderLightFlash(colorA, colorB, speed)

        override suspend fun shutdown(): Unit =
            impl.shutdown()

        override fun close(): Unit =
            impl.close()

    }

}
