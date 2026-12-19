package top.chiloven.pulselink.device

import top.chiloven.pulselink.core.Channel
import top.chiloven.pulselink.core.ChannelMap
import top.chiloven.pulselink.core.Intensity
import top.chiloven.pulselink.core.IntensityDelta
import top.chiloven.pulselink.device.internal.GattIds
import top.chiloven.pulselink.protocol.coyote.v2.CoyoteV2Intensity
import top.chiloven.pulselink.protocol.coyote.v2.PwmPulse
import top.chiloven.pulselink.protocol.pawprints.Command50
import top.chiloven.pulselink.runtime.CoyoteV3Config
import top.chiloven.pulselink.testing.MockBackend
import top.chiloven.pulselink.testing.MockGattLink
import top.chiloven.pulselink.transport.DiscoveredDevice
import top.chiloven.pulselink.transport.GattCharacteristic
import top.chiloven.pulselink.transport.TransportDeviceId
import top.chiloven.pulselink.transport.TransportException
import java.io.File
import kotlin.test.*
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first
import kotlinx.serialization.json.*

class GattScenarioTest {

    @Test
    fun gattScenarios(): Unit =
        runBlocking {
            val source = File(System.getProperty("pulselink.scenarios")).readText()
            val scenarios = Json.parseToJsonElement(source).jsonArray
            assertTrue(scenarios.isNotEmpty())
            for (entry in scenarios) {
                val name = entry.jsonObject.getValue("name").jsonPrimitive.content
                val device = DiscoveredDevice(TransportDeviceId(name), name, null, emptyList())
                val link = MockGattLink(device.id)
                link.setMtu(23)
                val backend = MockBackend(listOf(device))
                backend.pushLink(link)
                DeviceClient(backend).use { client ->
                    val session = if (COYOTE_V3.matches(device)) {
                        link.setReadData(
                            GattCharacteristic(
                                GattIds.BATTERY_SERVICE,
                                GattIds.BATTERY_CHAR,
                            ),
                            byteArrayOf(80),
                        )
                        val limits = ChannelMap(Intensity.of(20), Intensity.of(20))
                        client.connectCoyoteV3(device, CoyoteV3Config(initialSoftLimit = limits))
                    } else client.connect(device)
                    val service = if (session is LocalSession.CoyoteV2) GattIds.PWM_SERVICE else GattIds.CONTROL_SERVICE
                    var offset = 0
                    for (item in entry.jsonObject.getValue("steps").jsonArray) {
                        val step = item.jsonObject
                        val op = step.getValue("op").jsonPrimitive.content
                        val args = step["args"]?.jsonArray.orEmpty().map { it.jsonPrimitive.int }
                        if (session is LocalSession.CoyoteV3) {
                            executeV3(
                                session,
                                link,
                                op,
                                args,
                                step["reply"]?.jsonPrimitive?.content,
                            )
                        } else execute(session, op, args)
                        val writes = link.writes()
                        val actual = writes.drop(offset).map {
                            assertEquals(service, it.characteristic.service, "$name $op")
                            val id = it.characteristic.characteristic.toString().substring(4, 8)
                            "$id:${it.data.toHexString()}".uppercase()
                        }
                        assertEquals(
                            step.getValue("writes").jsonArray.map { it.jsonPrimitive.content },
                            actual,
                            "$name $op",
                        )
                        offset = writes.size
                    }
                    if (session is LocalSession.CoyoteV3) session.shutdown()
                    assertFalse(link.isConnected)
                }
            }
        }

    private suspend fun executeV3(
        session: LocalSession.CoyoteV3,
        link: MockGattLink,
        op: String,
        args: List<Int>,
        reply: String?,
    ) =
        coroutineScope {
            val start = link.writes().size
            if (reply != null) launch {
                withTimeout(2000.milliseconds) {
                    while (link.writes().size <= start) delay(1.milliseconds)
                    link.injectNotification(
                        GattCharacteristic(
                            GattIds.CONTROL_SERVICE,
                            GattIds.CONTROL_NOTIFY,
                        ),
                        reply.hexToByteArray(),
                    )
                }
            }
            when (op) {
                "connected" -> Unit
                "limit-b" -> session.runtime.setSoftLimit(Channel.B, Intensity.of(args.single()))
                "intensity-a" -> session.setIntensity(Channel.A, Intensity.of(args.single()))
                "increase-a" -> session.adjustIntensity(Channel.A, IntensityDelta.of(args.single()))
                "stop" -> assertTrue(session.runtime.stop().acknowledged)
                else -> error(op)
            }
            if (reply != null) {
                assertEquals(
                    reply.hexToByteArray()[2].toUByte().toInt(),
                    session.runtime.state.value.common.channels.a.intensity.valueOrNull()?.value,
                )
            }
        }

    private suspend fun execute(session: LocalSession, op: String, args: List<Int>) {
        val channel = if (op.endsWith("-a")) Channel.A else Channel.B
        when (op) {
            "shutdown" ->
                session.shutdown()

            "intensity-a", "intensity-b" ->
                when (session) {
                    is LocalSession.CoyoteV2 -> session.setWireIntensity(
                        channel,
                        CoyoteV2Intensity.of(args.single()),
                    )

                    is LocalSession.Opossum -> session.setIntensity(
                        channel,
                        Intensity.of(args.single()),
                    )

                    else -> error(op)
                }

            "pulse-a", "pulse-b" ->
                when (session) {
                    is LocalSession.CoyoteV2 -> session.setPulse(
                        channel,
                        PwmPulse(args[0], args[1], args[2]),
                    )

                    is LocalSession.Opossum -> session.pulse(channel, args)
                    else -> error(op)
                }

            "indicator" ->
                (session as LocalSession.Opossum).indicator(args.single(), true)

            "report" ->
                (session as LocalSession.Civet).startPressure(args.single())

            "orientation" ->
                (session as LocalSession.Civet).setOrientation(args.single())

            "reset" ->
                when (session) {
                    is LocalSession.Civet -> session.resetPressure()
                    is LocalSession.PawPrints -> session.resetParameter()
                    else -> error(op)
                }

            "connected" ->
                check(session is LocalSession.PawPrints)

            "sensor" ->
                (session as LocalSession.PawPrints).configure(Command50.rawSensor(args.single()))

            "light" ->
                (session as LocalSession.PawPrints).shoulderLight(args.single())

            "angles" ->
                (session as LocalSession.PawPrints).autoDetectAngles()

            "flash" ->
                (session as LocalSession.PawPrints).shoulderLightFlash(
                    args[0],
                    args[1],
                    args[2],
                )

            else -> error(op)
        }
    }

    @Test
    fun preservesWireFeedbackAndStopsBothChannelsAfterFailedWrite(): Unit =
        runBlocking {
            val device = DiscoveredDevice(
                TransportDeviceId("test"),
                "D-LAB ESTIM01",
                null,
                emptyList(),
            )
            val link = MockGattLink(device.id)
            val backend = MockBackend(listOf(device))
            backend.pushLink(link)
            DeviceClient(backend).use { client ->
                val session = client.connect(device) as LocalSession.CoyoteV2
                link.injectNotification(
                    GattCharacteristic(GattIds.PWM_SERVICE, GattIds.PWM_AB2),
                    byteArrayOf(20, 80, 0),
                )
                withTimeout(2000.milliseconds) { session.state.first { session.wireIntensity.b.value == 20 } }
                session.setWireIntensity(Channel.A, CoyoteV2Intensity.of(1))
                assertContentEquals(byteArrayOf(20, 8, 0), link.writes().single().data)
                link.failNextWrite(TransportException.Timeout())
                session.shutdown()
                session.shutdown()
                assertFalse(link.isConnected)
                assertEquals(
                    listOf(GattIds.PWM_AB2, GattIds.PWM_A34, GattIds.PWM_B34),
                    link.writes().drop(1).map { it.characteristic.characteristic },
                )
                assertFailsWith<DeviceError.Closed> {
                    session.setWireIntensity(
                        Channel.A,
                        CoyoteV2Intensity.of(1),
                    )
                }
            }
        }

}
