package top.chiloven.pulselink.runtime.internal

import top.chiloven.pulselink.protocol.coyote.v3.B1Message
import top.chiloven.pulselink.protocol.coyote.v3.Sequence
import top.chiloven.pulselink.runtime.RuntimeException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

internal class AckTracker {

    private val lock = Mutex()
    private val waiters = mutableMapOf<Int, CompletableDeferred<B1Message>>()

    suspend fun register(sequence: Sequence): CompletableDeferred<B1Message> {
        val waiter = CompletableDeferred<B1Message>()
        lock.withLock {
            if (sequence.value in waiters) throw RuntimeException.Busy()
            waiters[sequence.value] = waiter
        }
        return waiter
    }

    suspend fun remove(sequence: Sequence, waiter: CompletableDeferred<B1Message>) {
        lock.withLock { waiters.remove(sequence.value, waiter) }
    }

    suspend fun close() {
        val pending = lock.withLock { waiters.values.toList().also { waiters.clear() } }
        pending.forEach { it.completeExceptionally(RuntimeException.Closed()) }
    }

    suspend fun complete(message: B1Message) {
        val waiter = lock.withLock { waiters.remove(message.sequence.value) }
        waiter?.complete(message)
    }

}
