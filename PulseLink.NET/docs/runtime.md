# Coyote V3 runtime

ConnectCoyoteV3Async returns a ready session after service discovery, property checks, 150B and 1500
subscriptions, battery read and BF write. BF is persistent on the device. AppliedSettings means the
transport accepted the command. The device sends no BF ACK.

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

PlayAsync takes a Pattern and a finite loop count. A frame contains four 25 ms samples for each
channel. The scheduler uses monotonic elapsed time, skips expired frames and rechecks elapsed time
after obtaining the writer. The default 500 ms lag threshold ends playback with silence and a
TimeoutException. PauseAsync cancels the current timeline. Call PlayAsync again to start another
one. Waveforms and B1 waits progress independently.

StopAsync invalidates queued commands, cancels playback and sends absolute zero on both channels
with silent samples. Await it for positive device confirmation. A nonzero reply, disconnect or
timeout fails the request. DisposeAsync attempts a stop, records errors in State.LastError and
releases resources. A lost radio connection can prevent a software stop from reaching hardware.

ReconnectOptions.MaxAttempts defaults to zero. Enabling recovery uses bounded exponential delays and
reapplies BF after each new link is initialized. Old intensity commands and patterns expire with the
link. Explicitly establish observed state before resuming.
