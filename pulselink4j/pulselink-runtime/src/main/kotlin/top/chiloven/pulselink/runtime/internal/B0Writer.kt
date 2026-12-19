package top.chiloven.pulselink.runtime.internal

import top.chiloven.pulselink.protocol.coyote.v3.*
import top.chiloven.pulselink.runtime.CoyoteV3Event
import top.chiloven.pulselink.runtime.RuntimeException
import top.chiloven.pulselink.transport.GattCharacteristic
import top.chiloven.pulselink.transport.WriteMode
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.withLock

internal class B0Writer(private val core: SessionCore) {

    private var sequence: Int = 0

    suspend fun send(
        intensity: StereoIntensityOp,
        waveform: StereoWaveform,
        awaitAck: Boolean = true,
    ): B1Message? {
        var seq = Sequence.ZERO
        var waiter: CompletableDeferred<B1Message>? = null
        try {
            core.writeMutex.withLock {
                core.checkOpen()
                if (awaitAck) {
                    sequence = if (sequence >= Sequence.MAX) 1 else sequence + 1
                    seq = Sequence.of(sequence)
                    waiter = core.ackTracker.register(seq)
                }
                core.link.write(
                    GattCharacteristic(SERVICE_CONTROL, CHAR_WRITE),
                    B0Command(seq, intensity, waveform).encode(),
                    WriteMode.Auto,
                )
            }
            return waiter?.let { pending ->
                try {
                    withTimeout(core.config.ackTimeout) { pending.await() }
                } catch (_: TimeoutCancellationException) {
                    core.emit(CoyoteV3Event.AckTimeout(seq))
                    throw RuntimeException.AckTimeout(seq.value)
                }
            }
        } finally {
            waiter?.let { pending ->
                withContext(NonCancellable) { core.ackTracker.remove(seq, pending) }
            }
        }
    }

}
