# Coyote V3 runtime

ConnectCoyoteV3Async returns a ready session after service discovery, property checks, 150B and 1500
subscriptions, battery read and BF write. BF is persistent on the device. AppliedSettings means the
transport accepted the command. The device sends no BF ACK.

Use `SetSoftLimitAsync(channel, limit)` or `SetBalanceAsync(frequency, intensity)` for a partial
change. Each call merges its values with the latest accepted settings under the command lock. Both
write the entire persistent BF packet. `ConfigureAsync` replaces all fields.

The default SafetyPolicy and BF soft limits are zero. Use explicit per-channel limits on both to
authorize playback. The lower limit wins. Absolute zero is always allowed. An optional maximum delta
also limits absolute jumps from known values. An increase requires a known current value. The
runtime rejects active frames outside the configured limits or with unknown intensity. Read
State.Actual for observed values.

SetIntensityAsync and AdjustIntensityAsync return the actual pair received in B1. Up to 64 intensity
operations share a single pending ACK. Sequences cycle through 1–15. Sequence zero and mismatches
refresh observed values. The default one-second timeout marks intensity unknown and fails the
operation. The client never retries a relative change. Canceling a caller's wait cannot recall a
packet already sent to the link.

`State.LastResponse` retains the last decoded B1, including its sequence. Use `State.Actual`
for decisions about current intensity because a timeout invalidates the observation.
`SessionEvent` and `SessionEventsAsync` report nonzero sequence mismatches, ACK timeouts, reconnect
attempts and results, playback starts and finishes, and excessive scheduler lag. Use `StateChanged`
or `EventsAsync` for state snapshots.

PlayAsync takes a Pattern and a finite loop count. A frame contains four 25 ms samples for each
channel. The scheduler uses monotonic elapsed time, skips expired frames and rechecks elapsed time
after obtaining the writer. The default 500 ms lag threshold ends playback with silence and a
TimeoutException. PauseAsync cancels the current timeline. Call PlayAsync again to start another
one. Waveforms and B1 waits progress independently.

Use `StartPlayback` when you need to resume the same pattern. Keep the returned handle for the life
of that playback. This example uses silent frames.

```csharp
var pattern = new PatternBuilder().Append(default, default, 20).Build();
var handle = session.StartPlayback(pattern, loops: 2, token: cancellationToken);
await handle.PauseAsync();
var position = handle.Position;
Console.WriteLine($"Loop {position.LoopIndex}, next frame {position.NextFrame}");
handle.Resume();
await handle.Completion;
```

Handle pause waits for an in-flight write and sends a silent frame. It preserves intensity. Only
`session.StopAsync()` requests confirmed zero. Position uses zero-based indices and advances after
each successful write. The end position is the loop count and frame zero. Paused time is excluded
from scheduling. Resume checks the next active frame against the current limits. If validation fails
the handle stays paused. A failed pause write faults both the pause and completion tasks. Stop,
cancellation, replacement, disconnection and disposal invalidate the handle. Always observe
`Completion`, including cancellation.

The integer overload replaces any previous playback. To reject an accidental replacement, use
`session.StartPlayback(pattern, new PlaybackOptions(Loops: 2), cancellationToken)`. The options
overload supports continuous repetition with `Loops: null` and explicit replacement with
`Replace: true`. Keep a cancellation token or stop the handle to end continuous playback.

`session.CurrentPlayback` includes a paused handle. Each handle has a session-local `Id`.
`await handle.StopAsync()` silences just that playback and leaves intensity unchanged. A stale
handle cannot stop a replacement. After `Completion` settles, `EndReason` distinguishes normal
completion, explicit stop, caller cancellation, replacement, lag, link loss, shutdown and failure.
An explicit stop still cancels `Completion`.

For offline previews, `pattern.CreateCursor(loops)` tracks elapsed time independently.
`Advance(delta)` returns the current frame or null after the last loop. `Reset()` rewinds.
`PulseInterval.FromHz(hertz)` rounds to the nearest millisecond and accepts intervals from 10 to
1000 ms. The `Hertz` property reflects the rounded interval.

`PlaybackTick` reports scheduler delay after acquiring the writer and the number of frames skipped
on that tick. Events use the bounded asynchronous dispatcher. A slow subscriber can miss events.
Read `Position` for current progress.

StopAsync invalidates queued commands, cancels playback and sends absolute zero on both channels
with silent samples. Await it for positive device confirmation. A nonzero reply, disconnect or
timeout fails the request. DisposeAsync attempts a stop, records errors in State.LastError and
releases resources. A lost radio connection can prevent a software stop from reaching hardware.

ReconnectOptions.MaxAttempts defaults to zero. Enabling recovery uses bounded exponential delays and
reapplies BF after each new link is initialized. Old intensity commands and patterns expire with the
link. Explicitly establish observed state before resuming.

After a disconnect, `await session.ReconnectAsync(token)` joins an active recovery or tries
immediately, even with automatic recovery disabled. Concurrent callers share the operation.
Canceling a wait affects that caller. Disposing the session ends recovery. Calling it on a ready
session leaves the connection intact.
