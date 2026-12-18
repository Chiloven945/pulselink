using PulseLink.WebSockets.Protocol;

namespace PulseLink.Tests;

public sealed partial class Vectors
{
    private static void SocketVector(string kind, JObject input, JObject expect)
    {
        switch (kind)
        {
            case "relay_frame":
            case "relay_frame_invalid":
                Check(V4.Relay(input), expect["variant"]);
                break;
            case "app_message":
            case "app_message_invalid":
                Check(V4.Rpc(input), expect["variant"]);
                if (expect["event"] != null) Check(V4.Event(input), expect["event"]);
                break;
            case "app_event":
                Check(V4.Event(input), expect["variant"]);
                break;
            case "device_operate":
            case "device_operate_invalid":
                Check(V4.Operation(input), expect["action"]);
                break;
            case "clear_operate":
                V4.Clear(input);
                break;
            case "device_operate_result":
                var result = V4.Result(input);
                Check(result.Action, expect["action"]);
                Check(result.Reason, expect["reason"]);
                break;
            default: Assert.Fail(kind); break;
        }

        return;

        static void Check(Enum actual, JToken? expected)
        {
            if (expected != null)
                Assert.AreEqual(expected.ToString().Replace("_", ""), actual.ToString(), true);
        }
    }
}