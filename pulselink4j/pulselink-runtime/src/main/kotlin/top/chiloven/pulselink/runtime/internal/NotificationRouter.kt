package top.chiloven.pulselink.runtime.internal

import top.chiloven.pulselink.core.*
import top.chiloven.pulselink.protocol.coyote.v3.B1Message
import top.chiloven.pulselink.runtime.CoyoteV3Event

internal class NotificationRouter(private val core: SessionCore) {

    suspend fun handle(bytes: ByteArray) {
        if (bytes.isEmpty() || bytes[0].toInt() and 0xFF != 0xB1) return
        val message = runCatching { B1Message.decode(bytes) }.getOrElse { error ->
            core.emit(CoyoteV3Event.Device(DeviceEvent.Error(error.message ?: "invalid B1")))
            return
        }
        core.updateState { state ->
            val (a, b) = state.common.channels
            state.copy(
                common = state.common.copy(
                    channels = ChannelMap(
                        a.copy(intensity = Observed.Known(message.intensity.a)),
                        b.copy(intensity = Observed.Known(message.intensity.b)),
                    ),
                ).touch(),
                lastB1 = message,
            )
        }
        if (message.sequence.value != 0) core.ackTracker.complete(message)
        Channel.entries.forEach {
            val change = DeviceEvent.IntensityChanged(
                it,
                Observed.Known(message.intensity[it]),
                IntensitySource.Device,
            )
            core.tryEmit(CoyoteV3Event.Device(change))
        }
    }

}
