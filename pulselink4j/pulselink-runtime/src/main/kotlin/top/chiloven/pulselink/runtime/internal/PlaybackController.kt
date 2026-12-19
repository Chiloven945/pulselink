package top.chiloven.pulselink.runtime.internal

import top.chiloven.pulselink.core.ChannelMap
import top.chiloven.pulselink.core.Intensity
import top.chiloven.pulselink.core.Observed
import top.chiloven.pulselink.pattern.Pattern
import top.chiloven.pulselink.pattern.PatternCursor
import top.chiloven.pulselink.protocol.coyote.v3.IntensityOp
import top.chiloven.pulselink.protocol.coyote.v3.StereoIntensityOp
import top.chiloven.pulselink.protocol.coyote.v3.StereoWaveform
import top.chiloven.pulselink.runtime.*
import kotlin.time.Duration
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.withLock

internal class PlaybackController(private val core: SessionCore) {

    suspend fun play(
        pattern: Pattern,
        options: PlayOptions = PlayOptions(),
    ): PlayHandle = core.playbackLock.withLock {
        core.checkOpen()
        if (core.playJob != null && !options.replace) throw RuntimeException.Busy()
        finishCurrent(PlayEndReason.Replaced)
        val id = PatternId(++core.nextPatternId)
        val handle = PlayHandle(id, ::stopPlayback)
        core.playId = id
        core.playHandle = handle
        core.updateState {
            it.copy(
                pattern = PatternPlaybackState(
                    id,
                    Duration.ZERO,
                    0,
                    pattern.looped,
                ),
            )
        }
        core.tryEmit(CoyoteV3Event.PatternStarted(id))
        core.playJob = core.scope.launch(start = CoroutineStart.LAZY) {
            val cursor = PatternCursor(pattern)
            var elapsed = Duration.ZERO
            try {
                while (true) {
                    val (a, b) = cursor.currentFrame()
                    core.b0Writer.send(
                        StereoIntensityOp(
                            IntensityOp.Keep,
                            IntensityOp.Keep,
                        ),
                        StereoWaveform(
                            a.toWave(),
                            b.toWave(),
                        ),
                        awaitAck = false,
                    )
                    core.updateState {
                        it.copy(
                            pattern = PatternPlaybackState(
                                id,
                                elapsed,
                                cursor.frameIndex,
                                pattern.looped,
                            ),
                        )
                    }
                    delay(core.config.tickInterval)
                    elapsed += core.config.tickInterval
                    if (!cursor.advance()) break
                }
                core.playbackLock.withLock { finish(id, PlayEndReason.Completed) }
            } catch (error: Exception) {
                if (error is CancellationException) throw error
                if (core.closed) return@launch
                core.playbackLock.withLock { finish(id, PlayEndReason.Failed) }
            }
        }
        core.playJob?.start()
        handle
    }

    private fun finish(id: PatternId, reason: PlayEndReason) {
        if (core.playId != id) return
        val handle = core.playHandle
        core.playJob = null
        core.playId = null
        core.playHandle = null
        core.updateState { it.copy(pattern = null) }
        handle?.finish(reason)
        core.tryEmit(CoyoteV3Event.PatternFinished(id, reason))
    }

    private suspend fun finishCurrent(reason: PlayEndReason) {
        val id = core.playId ?: return
        core.playJob?.cancelAndJoin()
        finish(id, reason)
    }

    suspend fun cancel(reason: PlayEndReason) =
        core.playbackLock.withLock { finishCurrent(reason) }

    private suspend fun stopPlayback(id: PatternId) {
        core.playbackLock.withLock {
            if (core.playId != id) return
            finishCurrent(PlayEndReason.Stopped)
            core.b0Writer.send(
                StereoIntensityOp(IntensityOp.Keep, IntensityOp.Keep),
                StereoWaveform.silent(),
                awaitAck = false,
            )
        }
    }

    suspend fun stop(): StopOutcome =
        core.playbackLock.withLock {
            core.checkOpen()
            finishCurrent(PlayEndReason.Stopped)
            val reply = try {
                core.b0Writer.send(
                    StereoIntensityOp(
                        IntensityOp.Set(Intensity.MIN),
                        IntensityOp.Set(Intensity.MIN),
                    ),
                    StereoWaveform.silent(),
                )
            } catch (_: Exception) {
                currentCoroutineContext().ensureActive()
                null
            }
            val levels: ChannelMap<Observed<Intensity>> = reply?.intensity?.map { Observed.Known(it) }
                ?: ChannelMap(Observed.Unknown, Observed.Unknown)
            StopOutcome(reply != null, levels)
        }

}
