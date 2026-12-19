//! Runs the shared GATT scenarios through the public device sessions.

use std::fmt::Write;
use std::sync::Arc;

use std::time::Duration;

use pulselink_core::{Channel, ChannelMap, Intensity, IntensityDelta};
use pulselink_device::{DeviceClient, LocalSession};
use pulselink_protocol::coyote::v2::{CoyoteV2Intensity, PwmPulse};
use pulselink_protocol::coyote::v3::gatt::{CHAR_BATTERY, CHAR_NOTIFY};
use pulselink_protocol::paw_prints::Command50;
use pulselink_runtime::{CoyoteV3Config, CoyoteV3Session};
use pulselink_transport::mock::{MockBackend, MockLink};
use pulselink_transport::{DiscoveredDevice, GattLink, TransportDeviceId};
use serde_json::Value;

async fn execute(session: &LocalSession, op: &str, args: &[u16]) {
    let channel = if op.ends_with("-a") {
        Channel::A
    } else {
        Channel::B
    };
    let byte = |i: usize| u8::try_from(args[i]).expect("byte argument");
    let result = match (session, op) {
        (_, "shutdown") => session.clone().shutdown().await,
        (LocalSession::CoyoteV2(s), "intensity-a" | "intensity-b") => {
            s.set_intensity(
                channel,
                CoyoteV2Intensity::new(args[0]).expect("wire intensity"),
            )
            .await
        }
        (LocalSession::CoyoteV2(s), "pulse-a" | "pulse-b") => {
            s.set_pulse(
                channel,
                PwmPulse::new(byte(0), args[1], byte(2)).expect("pulse"),
            )
            .await
        }
        (LocalSession::Opossum(s), "indicator") => s.indicator(byte(0), true).await,
        (LocalSession::Opossum(s), "intensity-a" | "intensity-b") => {
            s.set_intensity(channel, Intensity::new(byte(0)).expect("intensity"))
                .await
        }
        (LocalSession::Opossum(s), "pulse-a" | "pulse-b") => {
            s.set_pulse(channel, std::array::from_fn(byte)).await
        }
        (LocalSession::Civet(s), "report") => s.report_pressure(true, byte(0)).await,
        (LocalSession::Civet(s), "orientation") => s.set_orientation(byte(0)).await,
        (LocalSession::Civet(s), "reset") => s.reset_pressure().await,
        (LocalSession::PawPrints(_), "connected") => Ok(()),
        (LocalSession::PawPrints(s), "sensor") => s.configure(Command50::raw_sensor(byte(0))).await,
        (LocalSession::PawPrints(s), "light") => s.set_shoulder_light(byte(0)).await,
        (LocalSession::PawPrints(s), "flash") => {
            s.flash_shoulder_light(byte(0), byte(1), byte(2)).await
        }
        (LocalSession::PawPrints(s), "angles") => s.auto_detect_angles().await,
        (LocalSession::PawPrints(s), "reset") => s.reset_parameter().await,
        _ => panic!("unsupported {op} for {:?}", session.kind()),
    };
    result.expect(op);
}

async fn execute_v3(
    session: &CoyoteV3Session,
    link: &MockLink,
    op: &str,
    args: &[u16],
    step: &Value,
) {
    let value = || Intensity::new(u8::try_from(args[0]).expect("level")).expect("intensity");
    let offset = link.writes().len();
    let command = async {
        match op {
            "connected" => {}
            "limit-b" => session
                .set_soft_limit(Channel::B, value())
                .await
                .expect("limit"),
            "intensity-a" => {
                session
                    .set_intensity(Channel::A, value())
                    .await
                    .expect("set");
            }
            "increase-a" => {
                let delta = IntensityDelta::new(i16::from(value().get())).expect("delta");
                session
                    .adjust_intensity(Channel::A, delta)
                    .await
                    .expect("increase");
            }
            "stop" => assert!(session.stop().await.expect("stop").acknowledged),
            _ => panic!("unknown V3 action {op}"),
        }
    };
    let feedback = async {
        if let Some(reply) = step["reply"].as_str() {
            while link.writes().len() <= offset {
                tokio::time::sleep(Duration::from_millis(1)).await;
            }
            let mut bytes = [0; 4];
            for (i, byte) in bytes.iter_mut().enumerate() {
                *byte = u8::from_str_radix(&reply[i * 2..i * 2 + 2], 16).expect("B1 byte");
            }
            link.inject_notification(CHAR_NOTIFY, &bytes);
        }
    };
    tokio::time::timeout(Duration::from_secs(3), async {
        tokio::join!(command, feedback);
    })
    .await
    .expect("V3 timeout");
}

#[tokio::test]
async fn gatt_scenarios() {
    let source = std::env::var_os("PULSELINK_SCENARIOS").map_or_else(
        || include_str!("../../../spec/scenarios/gatt.json").to_owned(),
        |path| std::fs::read_to_string(path).expect("scenario file"),
    );
    let scenarios: Vec<Value> = serde_json::from_str(&source).expect("scenarios");
    assert!(!scenarios.is_empty(), "expected at least one GATT scenario");
    for scenario in scenarios {
        let name = scenario["name"].as_str().expect("name");
        let device = DiscoveredDevice {
            id: TransportDeviceId::new(name),
            name: Some(name.to_owned()),
            rssi: None,
            service_uuids: vec![],
            manufacturer_data: vec![],
        };
        let link = MockLink::new(device.id.clone());
        link.set_mtu(23);
        let backend = MockBackend::new(vec![device.clone()]);
        backend.push_link(link.clone());
        let client = DeviceClient::new(Arc::new(backend));
        let session = if name.starts_with("47L121000") {
            link.set_read_data(CHAR_BATTERY, vec![80]);
            let limit = Intensity::new(20).expect("limit");
            let config = CoyoteV3Config {
                initial_soft_limit: ChannelMap::new(limit, limit),
                ..CoyoteV3Config::default()
            };
            client
                .connect_coyote_v3_with(&device, config)
                .await
                .expect("V3")
        } else {
            client.connect(&device).await.expect("connect")
        };
        let mut offset = 0;
        for step in scenario["steps"].as_array().expect("steps") {
            let op = step["op"].as_str().expect("operation");
            let args: Vec<u16> = step.get("args").map_or_else(Vec::new, |a| {
                serde_json::from_value(a.clone()).expect("arguments")
            });
            if let LocalSession::CoyoteV3(v3) = &session {
                execute_v3(v3, &link, op, &args, step).await;
            } else {
                execute(&session, op, &args).await;
            }
            let writes = link.writes();
            let actual: Vec<_> = writes[offset..]
                .iter()
                .map(|record| {
                    let mut out = format!("{:04X}:", record.characteristic.as_fields().0);
                    for byte in &record.data {
                        write!(out, "{byte:02X}").expect("hex");
                    }
                    out
                })
                .collect();
            assert_eq!(Value::from(actual), step["writes"], "{name} {op}");
            offset = writes.len();
        }
        if matches!(session, LocalSession::CoyoteV3(_)) {
            session.shutdown().await.expect("V3 shutdown");
        }
        assert!(!link.is_connected(), "{name} still connected");
    }
}
