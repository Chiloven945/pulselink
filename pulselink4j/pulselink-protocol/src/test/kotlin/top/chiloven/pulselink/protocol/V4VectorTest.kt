package top.chiloven.pulselink.protocol

import top.chiloven.pulselink.protocol.websocket.v4.*
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFails
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

class V4VectorTest {

    private val vectors = VectorLoader()

    @Test
    fun v4DeviceOperations(): Unit =
        vectors.cases("websocket-v4/device-op.json").forEach {
            val kind = it.getValue("kind").jsonPrimitive.content
            val input = it.getValue("input").jsonObject
            val expect = it.getValue("expect").jsonObject
            val valid = expect["valid"]?.jsonPrimitive?.content?.toBoolean()
            when (kind) {
                "device_operate" -> {
                    val operation = PulselinkJson.decodeFromString(
                        DeviceOperate.serializer(),
                        input.toString(),
                    )
                    if (valid == true) {
                        operation.validate()
                        val action = expect.getValue("action").jsonPrimitive.content
                        assertEquals(action, actionName(operation.action))
                    } else {
                        assertFails { operation.validate() }
                    }
                }

                "clear_operate" -> {
                    val clear = PulselinkJson.decodeFromString(
                        ClearOperate.serializer(),
                        input.toString(),
                    )
                    if (valid == true) clear.validate() else assertFails { clear.validate() }
                }

                "device_operate_result" -> {
                    (val action, val reason) = PulselinkJson
                            .decodeFromString(
                        DeviceOperateResult.serializer(),
                        input.toString(),
                    )
                    assertEquals(
                        expect.getValue("action").jsonPrimitive.content,
                        actionName(action),
                    )
                    assertEquals(
                        expect.getValue("reason").jsonPrimitive.content,
                        reason.name.lowercase(),
                    )
                }

                else -> error("Unknown V4 operation vector $kind")
            }
        }

    @Test
    fun v4InvalidPackets(): Unit =
        vectors.cases("websocket-v4/invalid.json").forEach {
            val input = it.getValue("input").toString()
            val id = it.getValue("id").jsonPrimitive.content
            when (val kind = it.getValue("kind").jsonPrimitive.content) {
                "relay_frame_invalid" -> assertFails(id) { decodeRelayFrame(input) }
                "app_message_invalid" -> assertFails(id) { decodeAppMessage(input) }
                "device_operate_invalid" -> assertFails(id) {
                    PulselinkJson.decodeFromString(DeviceOperate.serializer(), input)
                }

                else -> error("Unknown invalid vector $kind")
            }
        }

    @Test
    fun v4RpcVectors(): Unit =
        vectors.cases("websocket-v4/rpc.json").forEach {
            val input = it.getValue("input").jsonObject
            val message = decodeAppMessage(input.toString())
            val expect = it.getValue("expect").jsonObject
            val variant = expect.getValue("variant").jsonPrimitive.content
            when (message) {
                is AppMessage.Req -> assertEquals(
                    "req",
                    variant,
                )

                is AppMessage.Resp -> assertEquals(
                    "resp",
                    variant,
                )

                is AppMessage.Ev -> {
                    assertEquals("ev", variant)
                    val event = expect["event"]?.jsonPrimitive?.content
                    if (event != null) assertEquals(event, eventName(message.event))
                }
            }
        }

    @Test
    fun v4FramesAndEvents() {
        vectors.cases("websocket-v4/frames.json").forEach {
            val input = it.getValue("input").jsonObject
            val frame = decodeRelayFrame(input.toString())
            val variant = it.getValue("expect").jsonObject
                    .getValue("variant").jsonPrimitive.content
            assertEquals(variant, variantName(frame))
        }
        vectors.cases("websocket-v4/events.json").forEach {
            val input = it.getValue("input").jsonObject
            val event = decodeAppEvent(input.toString())
            assertEquals(
                it.getValue("expect").jsonObject.getValue("variant").jsonPrimitive.content,
                eventName(event),
            )
            if (it.getValue("expect").jsonObject["valid"]?.jsonPrimitive?.content?.toBoolean() == false) {
                assertFails { event.validate() }
            } else {
                event.validate()
            }
        }
    }

    private fun actionName(action: ActionType): String =
        when (action) {
            ActionType.AppendPulseData -> "append_pulse_data"
            ActionType.AddIntensity -> "add_intensity"
            ActionType.SetTempIntensity -> "set_temp_intensity"
            ActionType.SetIntensity -> "set_intensity"
        }

    private fun eventName(event: AppEvent): String =
        when (event) {
            is AppEvent.DevicesSnapshot -> "devices_snapshot"
            is AppEvent.DevicesPatch -> "devices_patch"
            is AppEvent.SlotsPatch -> "slots_patch"
            is AppEvent.CustomAction -> "custom_action"
            is AppEvent.Unknown -> "unknown"
        }

    private fun variantName(frame: RelayFrame): String =
        when (frame) {
            is RelayFrame.Hello -> "hello"
            is RelayFrame.ClientAttached -> "client_attached"
            is RelayFrame.ClientDisconnected -> "client_disconnected"
            is RelayFrame.ControllerAttached -> "controller_attached"
            is RelayFrame.ControllerDisconnected -> "controller_disconnected"
            RelayFrame.Heartbeat -> "heartbeat"
            is RelayFrame.Ping -> "ping"
            is RelayFrame.Pong -> "pong"
            is RelayFrame.Message -> "message"
            RelayFrame.IdleTimeout -> "idle_timeout"
            is RelayFrame.Error -> "error"
            is RelayFrame.Unknown -> "unknown"
        }

}
