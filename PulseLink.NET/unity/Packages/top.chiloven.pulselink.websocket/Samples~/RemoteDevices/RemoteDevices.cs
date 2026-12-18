using System;
using PulseLink.Unity;
using PulseLink.WebSockets;
using UnityEngine;

[RequireComponent(typeof(PulseLinkLifetime))]
public sealed class RemoteDevices : MonoBehaviour
{
    public string Endpoint = "ws://127.0.0.1:8787/v4";
    private string pairing;

    private async void Start()
    {
        var lifetime = GetComponent<PulseLinkLifetime>();
        var token = lifetime.Token;
        try
        {
            var socket = await lifetime.OwnAsync(PulseLinkSocket.ConnectAsync(new Uri(Endpoint), token), token);
            pairing = socket.GetPairingUri().AbsoluteUri;
            var app = await socket.WaitForAppAsync(token);
            pairing = null;
            foreach (var device in await app.GetDevicesAsync(token))
                Debug.Log(device.Name + " " + device.Type);
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception error) { Debug.LogError(error.GetType().Name); }
        finally { pairing = null; }
    }

    private void OnGUI()
    {
        if (pairing != null) GUI.Label(new Rect(20, 20, Screen.width - 40, 60), pairing);
    }
}
