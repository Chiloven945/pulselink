package top.chiloven.pulselink.protocol

import top.chiloven.pulselink.protocol.coyote.v2.CoyoteV2Intensity
import top.chiloven.pulselink.protocol.coyote.v2.PwmAb2
import top.chiloven.pulselink.protocol.coyote.v2.PwmPulse
import top.chiloven.pulselink.protocol.opossum.B0
import top.chiloven.pulselink.protocol.opossum.B2
import top.chiloven.pulselink.protocol.opossum.B3Message
import top.chiloven.pulselink.protocol.pawprints.Command50
import top.chiloven.pulselink.protocol.pawprints.Message
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlinx.serialization.json.*
import top.chiloven.pulselink.protocol.civet.Command50 as PressureCommand
import top.chiloven.pulselink.protocol.civet.D0Message as PressureReport
import top.chiloven.pulselink.protocol.opossum.D0Message as Buttons

class DeviceVectorTest {

    private val vectors = VectorLoader()

    @Test
    fun devicePackets() {
        listOf(
            "coyote-v2/pwm.json",
            "civet/pressure.json",
            "paw-prints/messages.json",
            "opossum/packets.json",
        ).forEach { path ->
            vectors.cases(path).forEach {
                val id = it.getValue("id").jsonPrimitive.content
                val kind = it.getValue("kind").jsonPrimitive.content
                val expected = it.getValue("expect").jsonObject
                val input = it.getValue("input").jsonObject
                if (expected["error"]?.jsonPrimitive?.boolean == true) {
                    assertFailsWith<ProtocolException>(id) { checkPacket(kind, input, expected) }
                } else {
                    try {
                        checkPacket(kind, input, expected)
                    } catch (error: Throwable) {
                        throw AssertionError(id, error)
                    }
                }
            }
        }
    }

    private fun checkPacket(kind: String, input: JsonObject, expected: JsonObject) {
        fun JsonObject.int(key: String) =
            getValue(key).jsonPrimitive.int

        fun JsonObject.list(key: String) =
            getValue(key).jsonArray.map { it.jsonPrimitive.int }

        fun raw() =
            vectors.unhex(input.getValue("hex").jsonPrimitive.content)

        fun encoded(bytes: ByteArray) =
            assertEquals(expected.getValue("hex").jsonPrimitive.content, vectors.hex(bytes))

        fun fields(vararg pairs: Pair<String, Int>) =
            pairs.forEach { [key, value] ->
                assertEquals(expected.int(key), value, key)
            }

        when (kind) {
            "v2.intensity" -> {
                val pair = PwmAb2(
                    CoyoteV2Intensity.of(input.int("a")),
                    CoyoteV2Intensity.of(input.int("b")),
                )
                encoded(pair.encode())
                assertEquals(pair, PwmAb2.decode(pair.encode()))
            }

            "v2.pulse" -> {
                val pulse = PwmPulse(input.int("x"), input.int("y"), input.int("z"))
                encoded(pulse.encode())
                assertEquals(pulse, PwmPulse.decode(pulse.encode()))
            }

            "v2.intensity.decode" ->
                PwmAb2.decode(raw())

            "v2.pulse.decode" ->
                PwmPulse.decode(raw())

            "civet.report" ->
                encoded(
                    PressureCommand(
                        input.int("color"),
                        input.getValue("enabled").jsonPrimitive.boolean,
                    ).encode(),
                )

            "civet.pressure" ->
                with(PressureReport.decode(raw())) {
                    fields("color" to color, "centi_kpa" to pressure.centiKpa)
                }

            "opossum.vibrate" ->
                encoded(B0(input.list("a"), input.list("b")).encode())

            "opossum.display" ->
                encoded(B2(input.int("a"), input.int("b")).encode())

            "opossum.buttons" ->
                with(Buttons.decode(raw())) {
                    fields("buttons" to buttons.bits, "sequence" to sequence)
                }

            "opossum.intensity" ->
                with(B3Message.decode(raw())) { fields("a" to a, "b" to b) }

            "paw.none" ->
                encoded(Command50.noTrigger(input.int("color")).asBytes())

            "paw.raw" ->
                encoded(Command50.rawSensor(input.int("color")).asBytes())

            "paw.info" ->
                with((Message.decode(raw()) as Message.Info).message) {
                    fields("color" to color, "type" to deviceType, "battery" to battery)
                }

            "paw.activated" ->
                with((Message.decode(raw()) as Message.Activated).message) {
                    fields("color" to color, "event" to eventId, "parameter" to parameter)
                }

            "paw.sensor" ->
                with((Message.decode(raw()) as Message.Sensor).message) {
                    fields(
                        "color" to color,
                        "sequence" to sequence,
                        "button" to button,
                        "acceleration" to acceleration,
                        "x" to x,
                        "y" to y,
                        "z" to z,
                        "voltage" to voltage,
                    )
                }

            "paw.angles" ->
                with((Message.decode(raw()) as Message.Angles).message) {
                    assertEquals(expected.list("degrees"), x.toList() + y.toList() + z.toList())
                }

            else -> error("Unknown device vector $kind")
        }
    }

}
