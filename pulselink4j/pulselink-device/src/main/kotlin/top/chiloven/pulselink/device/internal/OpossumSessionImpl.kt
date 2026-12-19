package top.chiloven.pulselink.device.internal

import top.chiloven.pulselink.core.Channel
import top.chiloven.pulselink.core.DeviceKind
import top.chiloven.pulselink.core.DeviceState
import top.chiloven.pulselink.core.Intensity
import top.chiloven.pulselink.device.LocalEvent
import top.chiloven.pulselink.protocol.opossum.Command50
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import top.chiloven.pulselink.protocol.opossum.B0 as OpossumB0
import top.chiloven.pulselink.protocol.opossum.B2 as OpossumB2
import top.chiloven.pulselink.protocol.opossum.B3 as OpossumB3

internal class OpossumSessionImpl(private val base: BaseSession) {

    val kind: DeviceKind get() = DeviceKind.Opossum
    val state: StateFlow<DeviceState> get() = base.state
    val events: SharedFlow<LocalEvent> get() = base.events

    private val updates = Mutex()
    private var vibration = OpossumB0(
        List(4) { 0 },
        List(4) { 0 },
    )

    suspend fun indicator(color: Int, buttons: Boolean) =
        base.writeRaw(
            GattIds.CONTROL_WRITE,
            Command50(color, buttons).encode(),
        )

    suspend fun setIntensity(channel: Channel, intensity: Intensity) {
        val a = if (channel == Channel.A) intensity.value else null
        val b = if (channel == Channel.B) intensity.value else null
        base.writeRaw(
            GattIds.CONTROL_WRITE,
            OpossumB3(a, b).encode(),
        )
        base.updateIntensity(channel, intensity)
    }

    suspend fun pulse(channel: Channel, values: List<Int>) =
        updates.withLock {
            val next = when (channel) {
                Channel.A -> vibration.copy(a = values.toList())
                Channel.B -> vibration.copy(b = values.toList())
            }
            base.writeRaw(GattIds.CONTROL_WRITE, next.encode())
            vibration = next
        }

    suspend fun display(a: Intensity, b: Intensity) {
        if ((base.link.mtu() ?: 0) >= 24) {
            base.writeRaw(
                GattIds.CONTROL_WRITE,
                OpossumB2(a.value, b.value).encode(),
            )
        }
    }

    suspend fun shutdown() =
        base.shutdown()

    fun close() =
        base.close()

}
