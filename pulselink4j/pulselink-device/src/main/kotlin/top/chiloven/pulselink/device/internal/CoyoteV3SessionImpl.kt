package top.chiloven.pulselink.device.internal

import top.chiloven.pulselink.core.*
import top.chiloven.pulselink.device.LocalEvent
import top.chiloven.pulselink.pattern.Pattern
import top.chiloven.pulselink.runtime.CoyoteV3Event
import top.chiloven.pulselink.runtime.CoyoteV3Session
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow

internal class CoyoteV3SessionImpl(
    private val session: CoyoteV3Session,
) {

    private val sessionScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    val kind: DeviceKind
        get() = DeviceKind.CoyoteV3
    val state: StateFlow<DeviceState>
        field = MutableStateFlow(session.state.value.common)
    val events: SharedFlow<LocalEvent>
        field = MutableSharedFlow<LocalEvent>(extraBufferCapacity = 64)

    val runtime: CoyoteV3Session
        get() = session

    init {
        sessionScope.launch {
            session.state.collect { state.value = it.common }
        }
        sessionScope.launch {
            session.events.collect { event ->
                if (event is CoyoteV3Event.Device) {
                    val local = when (val change = event.event) {
                        is DeviceEvent.ConnectionChanged ->
                            LocalEvent.ConnectionChanged(change.state)

                        is DeviceEvent.BatteryChanged ->
                            LocalEvent.BatteryChanged(change.battery)

                        is DeviceEvent.IntensityChanged ->
                            change.intensity.valueOrNull()?.let {
                                LocalEvent.IntensityChanged(change.channel, it)
                            }

                        is DeviceEvent.Error ->
                            LocalEvent.Error(change.message)

                        else -> null
                    }
                    if (local != null) events.emit(local)
                }
            }
        }
    }

    suspend fun setIntensity(channel: Channel, intensity: Intensity) {
        session.setIntensity(channel, intensity)
    }

    suspend fun adjustIntensity(
        channel: Channel,
        delta: IntensityDelta,
    ) {
        session.adjustIntensity(channel, delta)
    }

    suspend fun play(pattern: Pattern) {
        session.play(pattern)
    }

    suspend fun stop() {
        session.stop()
    }

    suspend fun reconnect() =
        session.reconnect()

    suspend fun shutdown() {
        session.shutdown()
        state.value = session.state.value.common
        events.tryEmit(LocalEvent.Closed)
        sessionScope.cancel()
    }

    fun close() {
        session.close()
        sessionScope.cancel()
    }

}
