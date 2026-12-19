package top.chiloven.pulselink.runtime.internal

import top.chiloven.pulselink.core.ConnectionState
import top.chiloven.pulselink.core.DeviceEvent
import top.chiloven.pulselink.protocol.coyote.v3.*
import top.chiloven.pulselink.runtime.CoyoteV3Balance
import top.chiloven.pulselink.runtime.CoyoteV3Event
import top.chiloven.pulselink.runtime.CoyoteV3Settings
import top.chiloven.pulselink.transport.GattCharacteristic
import top.chiloven.pulselink.transport.WriteMode
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch

internal class Initialization(private val core: SessionCore) {

    suspend fun run() {
        core.updateState {
            it.copy(common = it.common.copy(connection = ConnectionState.Connecting))
        }
        core.notifyJob?.cancel()
        core.batteryJob?.cancel()
        try {
            core.batteryJob = core.scope.launch(start = CoroutineStart.UNDISPATCHED) {
                core.link.subscribe(
                    GattCharacteristic(SERVICE_BATTERY, CHAR_BATTERY),
                ).collect { bytes ->
                    runCatching { decodeBattery(bytes) }.onSuccess { battery ->
                        core.updateBattery(battery)
                    }
                }
            }
            core.notifyJob = core.scope.launch(start = CoroutineStart.UNDISPATCHED) {
                core.link.subscribe(
                    GattCharacteristic(SERVICE_CONTROL, CHAR_NOTIFY),
                ).collect { bytes ->
                    core.notificationRouter.handle(bytes)
                }
            }
            val battery = core.link.read(
                GattCharacteristic(SERVICE_BATTERY, CHAR_BATTERY),
            )
            core.updateBattery(decodeBattery(battery))
            val (frequency, intensity) = core.config.balance ?: CoyoteV3Balance()
            val settings = core.currentState().settings.valueOrNull()
                ?: CoyoteV3Settings(
                    core.config.initialSoftLimit,
                    frequency,
                    intensity,
                )
            val bf = BfCommand(
                settings.softLimit,
                settings.frequencyBalance,
                settings.intensityBalance,
            )
            core.link.write(
                GattCharacteristic(SERVICE_CONTROL, CHAR_WRITE),
                bf.encode(),
                WriteMode.Auto,
            )
            core.applySettings(settings)
            core.updateState {
                it.copy(
                    common = it.common.copy(connection = ConnectionState.Ready).touch(),
                )
            }
        } catch (error: Throwable) {
            core.updateState {
                it.copy(common = it.common.copy(connection = ConnectionState.Degraded).touch())
            }
            core.emit(
                CoyoteV3Event.Device(
                    DeviceEvent.Error(
                        error.message ?: "initialization failed",
                    ),
                ),
            )
            throw error
        }
    }

}
