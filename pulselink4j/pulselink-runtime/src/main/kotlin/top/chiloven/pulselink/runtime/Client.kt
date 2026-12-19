package top.chiloven.pulselink.runtime

import top.chiloven.pulselink.core.BleDeviceId
import top.chiloven.pulselink.core.DeviceId
import top.chiloven.pulselink.core.DeviceInfo
import top.chiloven.pulselink.core.DeviceKind
import top.chiloven.pulselink.transport.Backend
import top.chiloven.pulselink.transport.DiscoveredDevice
import top.chiloven.pulselink.transport.ScanFilter
import kotlin.time.Duration
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout

/** Creates local sessions over a transport backend. */
public class Client(
    private val backend: Backend,
    private val config: ClientConfig = ClientConfig(),
) : AutoCloseable {

    private val sessions = mutableListOf<CoyoteV3Session>()
    private var closed = false

    /** Scans for devices. */
    public suspend fun scan(
        filter: ScanFilter = ScanFilter.all(),
        timeout: Duration,
    ): List<DiscoveredDevice> = backend.scan(filter, timeout)

    /** Connects and initializes a Coyote V3 session. */
    public suspend fun connectCoyoteV3(
        device: DiscoveredDevice,
        config: CoyoteV3Config = CoyoteV3Config(),
    ): CoyoteV3Session {
        synchronized(sessions) { if (closed) throw RuntimeException.Closed() }
        val link = withTimeout(this.config.connectTimeout) { backend.connect(device) }
        val session = CoyoteV3Session(
            backend = backend,
            link = link,
            info = DeviceInfo(
                DeviceId.Ble(BleDeviceId(device.id.value)),
                DeviceKind.CoyoteV3,
                device.name ?: "Coyote V3",
            ),
            config = config,
            fallbackFilter = ScanFilter(
                namePrefixes = listOf("47L121000"),
                serviceUuids = emptyList(),
            ),
        )
        try {
            session.initialize()
            synchronized(sessions) {
                if (closed) throw RuntimeException.Closed()
                sessions += session
            }
        } catch (error: Throwable) {
            withContext(NonCancellable) { session.shutdown() }
            throw error
        }
        return session
    }

    private fun drain(): List<CoyoteV3Session> = synchronized(sessions) {
        closed = true
        sessions.toList().also { sessions.clear() }
    }

    override fun close() {
        drain().forEach { it.close() }
    }

    /** Waits for every session to send its stop command and disconnect. */
    public suspend fun shutdown() {
        withContext(NonCancellable) { drain().forEach { it.shutdown() } }
    }

}
