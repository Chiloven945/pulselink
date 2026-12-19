package top.chiloven.pulselink.device.internal

import top.chiloven.pulselink.core.Channel
import top.chiloven.pulselink.core.DeviceKind
import top.chiloven.pulselink.core.DeviceState
import top.chiloven.pulselink.core.Intensity
import top.chiloven.pulselink.device.LocalEvent
import top.chiloven.pulselink.pattern.PulseInterval
import top.chiloven.pulselink.protocol.coyote.v2.CoyoteV2Intensity
import top.chiloven.pulselink.protocol.coyote.v2.PwmAb2
import top.chiloven.pulselink.protocol.coyote.v2.PwmPulse
import top.chiloven.pulselink.protocol.coyote.v2.encodeInterval
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

internal class CoyoteV2SessionImpl(
    private val base: BaseSession,
    private val wire: AtomicReference<PwmAb2>,
) {

    private val updates = Mutex()
    val wireIntensity: PwmAb2
        get() = wire.get()

    val kind: DeviceKind
        get() = DeviceKind.CoyoteV2
    val state: StateFlow<DeviceState>
        get() = base.state
    val events: SharedFlow<LocalEvent>
        get() = base.events

    suspend fun setIntensity(channel: Channel, intensity: Intensity) =
        setWireIntensity(channel, CoyoteV2Intensity.fromDisplay(intensity.value))

    suspend fun setWireIntensity(channel: Channel, value: CoyoteV2Intensity) =
        updates.withLock {
            val current = wire.get()
            val next = when (channel) {
                Channel.A -> current.copy(a = value)
                Channel.B -> current.copy(b = value)
            }
            base.writeRaw(GattIds.PWM_AB2, next.encode())
            if (wire.compareAndSet(current, next)) {
                base.updateIntensity(channel, Intensity.of(value.display()))
            }
        }

    suspend fun setPulse(channel: Channel, pulse: PwmPulse) {
        val characteristic = when (channel) {
            Channel.A -> GattIds.PWM_A34
            Channel.B -> GattIds.PWM_B34
        }
        base.writeRaw(characteristic, pulse.encode())
    }

    suspend fun setPulse(
        channel: Channel,
        interval: PulseInterval,
    ) =
        setPulse(channel, encodeInterval(interval))

    suspend fun shutdown(): Unit =
        base.shutdown()

    fun close(): Unit =
        base.close()

}
