package top.chiloven.pulselink.device.internal

import top.chiloven.pulselink.core.*
import top.chiloven.pulselink.device.DeviceError
import top.chiloven.pulselink.device.LocalEvent
import top.chiloven.pulselink.protocol.opossum.B0
import top.chiloven.pulselink.protocol.opossum.B3
import top.chiloven.pulselink.transport.GattCharacteristic
import top.chiloven.pulselink.transport.GattLink
import top.chiloven.pulselink.transport.WriteMode
import java.util.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import top.chiloven.pulselink.protocol.civet.Command50 as Pressure
import top.chiloven.pulselink.protocol.pawprints.Command50 as TriggerCommand

internal class BaseSession(
    val link: GattLink,
    private val kind: DeviceKind,
    private val notifyService: UUID,
    notifyCharacteristic: UUID,
    decoder: (BaseSession, ByteArray) -> Unit,
) {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val mutableState = MutableStateFlow(DeviceState.empty(ConnectionState.Initializing))
    private val mutableEvents = MutableSharedFlow<LocalEvent>(extraBufferCapacity = 128)
    private val notifications = SessionNotifications(
        this,
        notifyService,
        notifyCharacteristic,
        decoder,
    )
    private val battery = SessionBattery(this)
    private var notifyJob: Job? = null
    private var batteryJob: Job? = null
    private val writes = Mutex()
    private var closed = false

    val state: StateFlow<DeviceState> get() = mutableState.asStateFlow()
    val events: SharedFlow<LocalEvent> get() = mutableEvents.asSharedFlow()

    suspend fun initialize() =
        try {
            notifyJob = notifications.subscribe(scope)
            if (kind == DeviceKind.PawPrints) {
                writeRaw(GattIds.CONTROL_WRITE, TriggerCommand.noTrigger(0).asBytes())
            } else {
                batteryJob = battery.subscribe(scope)
                battery.readLevel()?.let(::updateBattery)
            }
            mutableState.update { it.copy(connection = ConnectionState.Ready).touch() }
        } catch (error: Exception) {
            scope.cancel()
            withContext(NonCancellable) {
                try {
                    link.disconnect()
                } catch (failure: Exception) {
                    error.addSuppressed(failure)
                }
            }
            throw error
        }

    suspend fun writeRaw(characteristic: UUID, bytes: ByteArray) =
        writes.withLock {
            if (closed) throw DeviceError.Closed()
            send(characteristic, bytes)
        }

    private suspend fun send(characteristic: UUID, bytes: ByteArray) {
        link.write(GattCharacteristic(notifyService, characteristic), bytes, WriteMode.Auto)
    }

    fun updateBattery(level: BatteryLevel) {
        mutableState.update { it.copy(battery = Observed.Known(BatteryState(level))).touch() }
        mutableEvents.tryEmit(LocalEvent.BatteryChanged(BatteryState(level)))
    }

    fun emit(event: LocalEvent) {
        mutableEvents.tryEmit(event)
    }

    fun updateIntensity(channel: Channel, intensity: Intensity) {
        mutableState.update {
            val current = it.channels[channel].copy(intensity = Observed.Known(intensity))
            val channels = when (channel) {
                Channel.A -> ChannelMap(current, it.channels.b)
                Channel.B -> ChannelMap(it.channels.a, current)
            }
            it.copy(channels = channels).touch()
        }
        mutableEvents.tryEmit(LocalEvent.IntensityChanged(channel, intensity))
    }

    private fun stopCommands(): List<Pair<UUID, ByteArray>> = when (kind) {
        DeviceKind.CoyoteV2 ->
            listOf(
                GattIds.PWM_AB2,
                GattIds.PWM_A34,
                GattIds.PWM_B34,
            ).map { it to ByteArray(3) }

        DeviceKind.Opossum ->
            listOf(
                GattIds.CONTROL_WRITE to B0(List(4) { 0 }, List(4) { 0 }).encode(),
                GattIds.CONTROL_WRITE to B3(0, 0).encode(),
            )

        DeviceKind.Civet ->
            listOf(
                GattIds.CONTROL_WRITE to Pressure(0, false).encode(),
            )

        DeviceKind.PawPrints ->
            listOf(
                GattIds.CONTROL_WRITE to TriggerCommand.noTrigger(0).asBytes(),
            )

        else -> error("Unsupported session $kind")
    }

    suspend fun shutdown() =
        withContext(NonCancellable) {
            writes.withLock {
                if (closed) return@withLock
                closed = true
                notifyJob?.cancelAndJoin()
                batteryJob?.cancelAndJoin()
                stopCommands().forEach { [characteristic, bytes] ->
                    try {
                        send(characteristic, bytes)
                    } catch (error: Exception) {
                        emit(LocalEvent.Error(error.message ?: "Stop failed"))
                    }
                }
                try {
                    link.disconnect()
                } catch (error: Exception) {
                    emit(LocalEvent.Error(error.message ?: "Disconnect failed"))
                } finally {
                    mutableState.update {
                        it.copy(connection = ConnectionState.Disconnected)
                                .touch()
                    }
                    emit(LocalEvent.Closed)
                    scope.cancel()
                }
            }
        }

    fun close() {
        scope.launch(start = CoroutineStart.UNDISPATCHED) { shutdown() }
    }

}
