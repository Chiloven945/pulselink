package top.chiloven.pulselink.runtime.internal

import top.chiloven.pulselink.core.*
import top.chiloven.pulselink.protocol.coyote.v3.*
import top.chiloven.pulselink.runtime.CoyoteV3Balance
import top.chiloven.pulselink.runtime.CoyoteV3Settings
import top.chiloven.pulselink.runtime.IntensityChange
import top.chiloven.pulselink.runtime.RuntimeException
import top.chiloven.pulselink.transport.GattCharacteristic
import top.chiloven.pulselink.transport.WriteMode
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

internal class IntensityController(private val core: SessionCore) {

    private val changes = Mutex()

    suspend fun setIntensity(channel: Channel, intensity: Intensity): IntensityChange =
        changes.withLock { send(channel, intensity, IntensityOp.Set(intensity)) }

    suspend fun adjustIntensity(channel: Channel, delta: IntensityDelta): IntensityChange =
        changes.withLock {
            core.checkOpen()
            val maxDelta = core.config.safety.maxDelta?.get(channel)
            if (maxDelta != null && delta.magnitude() > maxDelta.magnitude()) {
                throw RuntimeException.SafetyLimit("delta ${delta.value} exceeds ${maxDelta.value}")
            }
            val current = core.currentState().common.channel(channel).intensity.valueOrNull()
                ?: throw RuntimeException.NotReady()
            val target = Intensity.of((current.value + delta.value).coerceIn(0, 200))
            val amount = Intensity.of(delta.magnitude())
            val op = when {
                delta.value > 0 -> IntensityOp.Increase(amount)
                delta.value < 0 -> IntensityOp.Decrease(amount)
                else -> IntensityOp.Keep
            }
            send(channel, target, op)
        }

    private suspend fun send(
        channel: Channel,
        target: Intensity,
        operation: IntensityOp,
    ): IntensityChange {
        core.checkOpen()
        val limit = minOf(
            core.config.safety.maxIntensity[channel],
            settingsOrThrow().softLimit[channel],
        )
        if (target > limit) throw RuntimeException.SafetyLimit("intensity $target exceeds $limit")
        val ops = when (channel) {
            Channel.A -> StereoIntensityOp(operation, IntensityOp.Keep)
            Channel.B -> StereoIntensityOp(IntensityOp.Keep, operation)
        }
        val reply = try {
            checkNotNull(core.b0Writer.send(ops, StereoWaveform.silent()))
        } catch (error: RuntimeException.AckTimeout) {
            core.updateState { state ->
                val channels = state.common.channels
                val unknown = channels[channel].copy(intensity = Observed.Unknown)
                val next = when (channel) {
                    Channel.A -> channels.copy(a = unknown)
                    Channel.B -> channels.copy(b = unknown)
                }
                state.copy(common = state.common.copy(channels = next).touch())
            }
            throw error
        }
        return IntensityChange(channel, target, reply.intensity[channel])
    }

    suspend fun setSoftLimit(channel: Channel, intensity: Intensity) = changes.withLock {
        core.checkOpen()
        val (softLimit, frequencyBalance, intensityBalance) = settingsOrThrow()
        val soft = when (channel) {
            Channel.A -> softLimit.copy(a = intensity)
            Channel.B -> softLimit.copy(b = intensity)
        }
        writeBf(soft, frequencyBalance, intensityBalance)
    }

    suspend fun setBalance(balance: CoyoteV3Balance) = changes.withLock {
        core.checkOpen()
        writeBf(settingsOrThrow().softLimit, balance.frequency, balance.intensity)
    }

    private suspend fun writeBf(
        soft: ChannelMap<Intensity>,
        frequency: ChannelMap<Int>,
        intensity: ChannelMap<Int>,
    ) {
        val command = BfCommand(
            soft,
            frequency,
            intensity,
        )
        core.writeMutex.withLock {
            core.checkOpen()
            core.link.write(
                GattCharacteristic(
                    SERVICE_CONTROL,
                    CHAR_WRITE,
                ),
                command.encode(),
                WriteMode.Auto,
            )
        }
        core.applySettings(CoyoteV3Settings(soft, frequency, intensity))
        core.tryEmit(top.chiloven.pulselink.runtime.CoyoteV3Event.Device(DeviceEvent.SettingsChanged))
    }

    private fun settingsOrThrow(): CoyoteV3Settings =
        core.currentState().settings.valueOrNull() ?: throw RuntimeException.NotReady()

}
