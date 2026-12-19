package top.chiloven.pulselink.runtime.internal

import top.chiloven.pulselink.core.*
import top.chiloven.pulselink.protocol.coyote.v3.*
import top.chiloven.pulselink.runtime.*
import top.chiloven.pulselink.transport.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

internal class SessionCore(
    val backend: Backend,
    var link: GattLink,
    val info: DeviceInfo,
    val config: CoyoteV3Config,
    val fallbackFilter: ScanFilter,
) {

    val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val mutableState = MutableStateFlow(
        CoyoteV3State(
            common = DeviceState.empty(ConnectionState.Connecting),
            settings = Observed.Unknown,
        ),
    )
    private val mutableEvents = MutableSharedFlow<CoyoteV3Event>(extraBufferCapacity = 256)

    val state: StateFlow<CoyoteV3State> get() = mutableState.asStateFlow()
    val events: SharedFlow<CoyoteV3Event> get() = mutableEvents.asSharedFlow()

    val writeMutex = Mutex()
    val playbackLock = Mutex()

    var notifyJob: Job? = null
    var batteryJob: Job? = null
    var playJob: Job? = null
    var playId: PatternId? = null
    var playHandle: PlayHandle? = null
    @Volatile
    var closed: Boolean = false
        private set
    var nextPatternId: Long = 0L

    val ackTracker = AckTracker()
    val b0Writer = B0Writer(this)
    val notificationRouter = NotificationRouter(this)
    val initialization = Initialization(this)
    val intensityController = IntensityController(this)
    val playbackController = PlaybackController(this)
    val reconnectController = ReconnectController(this)

    fun currentState(): CoyoteV3State =
        mutableState.value

    fun updateState(transform: (CoyoteV3State) -> CoyoteV3State) =
        mutableState.update(transform)

    suspend fun emit(event: CoyoteV3Event) =
        mutableEvents.emit(event)

    fun tryEmit(event: CoyoteV3Event) {
        mutableEvents.tryEmit(event)
    }

    fun checkOpen(): Unit =
        if (closed)
            throw RuntimeException.Closed()
        else
            Unit

    suspend fun initialize() {
        initialization.run()
    }

    fun applySettings(settings: CoyoteV3Settings) =
        updateState { state ->
            val (a, b) = state.common.channels
            state.copy(
                common = state.common.copy(
                    channels = ChannelMap(
                        a.copy(softLimit = Observed.Known(settings.softLimit.a)),
                        b.copy(softLimit = Observed.Known(settings.softLimit.b)),
                    ),
                ).touch(),
                settings = Observed.Known(settings),
            )
        }

    fun updateBattery(battery: BatteryLevel) {
        updateState {
            it.copy(
                common = it.common.copy(
                    battery = Observed.Known(BatteryState(battery)),
                    revision = it.common.revision + 1,
                ),
            )
        }
        tryEmit(CoyoteV3Event.Device(DeviceEvent.BatteryChanged(BatteryState(battery))))
    }

    @Synchronized
    fun close() {
        if (closed) return
        closed = true
        notifyJob?.cancel()
        batteryJob?.cancel()
        shutdownJob.start()
    }

    suspend fun shutdown() {
        close()
        shutdownJob.join()
    }

    private val shutdownJob = scope.launch(start = CoroutineStart.LAZY) {
        playbackController.cancel(PlayEndReason.Shutdown)
        writeMutex.withLock {
            ackTracker.close()
            try {
                val zero = IntensityOp.Set(Intensity.MIN)
                link.write(
                    GattCharacteristic(SERVICE_CONTROL, CHAR_WRITE),
                    B0Command(
                        Sequence.ZERO,
                        StereoIntensityOp(zero, zero),
                        StereoWaveform.silent(),
                    ).encode(),
                    WriteMode.Auto,
                )
            } catch (error: Exception) {
                tryEmit(CoyoteV3Event.Device(DeviceEvent.Error(error.message ?: "Stop failed")))
            }
            try {
                link.disconnect()
            } catch (error: Exception) {
                tryEmit(
                    CoyoteV3Event.Device(
                        DeviceEvent.Error(
                            error.message ?: "Disconnect failed",
                        ),
                    ),
                )
            }
        }
        updateState {
            it.copy(
                common = it.common.copy(connection = ConnectionState.Disconnected)
                        .touch(),
            )
        }
        tryEmit(CoyoteV3Event.Closed)
        scope.cancel()
    }

}
