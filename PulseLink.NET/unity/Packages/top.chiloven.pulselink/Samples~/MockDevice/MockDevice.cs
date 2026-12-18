using System;
using PulseLink.Patterns;
using PulseLink.Runtime;
using PulseLink.Testing;
using PulseLink.Transport;
using PulseLink.Unity;
using UnityEngine;

[RequireComponent(typeof(PulseLinkLifetime))]
public sealed class MockDevice : MonoBehaviour
{
    private async void Start()
    {
        var lifetime = GetComponent<PulseLinkLifetime>();
        var token = lifetime.Token;
        var post = lifetime.CaptureDispatcher();
        try
        {
            var session = await lifetime.OwnAsync(
                CoyoteV3Session.ConnectAsync(new MockBluetooth(), new DeviceId("mock"), token: token), token);
            session.StateChanged += state => post(() => Debug.Log(state.Connection));
            await session.StopAsync(token);
            var pattern = new PatternBuilder().Append(default, default, 10).Build();
            await session.PlayAsync(pattern, token: token);
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception error) { Debug.LogException(error); }
    }
}
