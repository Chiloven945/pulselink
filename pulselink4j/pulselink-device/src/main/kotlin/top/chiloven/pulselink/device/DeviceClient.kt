package top.chiloven.pulselink.device

import top.chiloven.pulselink.device.internal.SessionFactory
import top.chiloven.pulselink.runtime.CoyoteV3Config
import top.chiloven.pulselink.transport.Backend
import top.chiloven.pulselink.transport.DiscoveredDevice
import top.chiloven.pulselink.transport.ScanFilter
import kotlin.time.Duration
import kotlinx.coroutines.*
import top.chiloven.pulselink.runtime.Client as RuntimeClient

/** Connects and classifies local DG-LAB devices. */
public class DeviceClient(
    private val backend: Backend,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
) : AutoCloseable {

    private val runtime = RuntimeClient(backend)
    private val factory = SessionFactory(backend, runtime)
    private val sessions = mutableListOf<LocalSession>()
    private var closed = false

    private suspend fun <T : LocalSession> register(session: T): T {
        synchronized(sessions) {
            if (!closed) {
                sessions += session
                return session
            }
        }
        withContext(NonCancellable) { session.shutdown() }
        throw DeviceError.Closed()
    }

    private fun drain(): List<LocalSession> = synchronized(sessions) {
        closed = true
        sessions.toList().also { sessions.clear() }
    }

    /** Scans for devices. */
    public suspend fun scan(
        filter: ScanFilter = ScanFilter.all(),
        timeout: Duration,
    ): List<DiscoveredDevice> =
        backend.scan(filter, timeout)

    /** Scans by profile, retrying with service UUIDs when the name scan is empty. */
    public suspend fun scanProfile(
        profile: DeviceProfile,
        timeout: Duration,
    ): List<DiscoveredDevice> {
        val named = backend.scan(profile.scanFilter(), timeout)
                .filter(profile::matches)
        if (profile != COYOTE_V3 && profile != COYOTE_V2)
            return named
        return named.ifEmpty {
            backend.scan(profile.fallbackScanFilter(), timeout)
                    .filter(profile::matches)
        }
    }

    /** Connects and initializes a local session. */
    public suspend fun connect(device: DiscoveredDevice): LocalSession {
        synchronized(sessions) { if (closed) throw DeviceError.Closed() }
        return register(factory.connect(device))
    }

    /** Connects a Coyote V3 session. */
    public suspend fun connectCoyoteV3(
        device: DiscoveredDevice,
        config: CoyoteV3Config = CoyoteV3Config(),
    ): LocalSession.CoyoteV3 {
        synchronized(sessions) { if (closed) throw DeviceError.Closed() }
        return register(factory.connectCoyoteV3(device, config))
    }

    public suspend fun shutdown(): Unit =
        withContext(NonCancellable) {
            drain().forEach { it.shutdown() }
            runtime.shutdown()
            scope.cancel()
        }

    override fun close() {
        drain().forEach { it.close() }
        runtime.close()
        scope.cancel()
    }

}
