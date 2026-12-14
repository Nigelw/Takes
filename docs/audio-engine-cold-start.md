# Keeping Takes responsive during cold audio startup

**Status — deferred.** Keep the five-second pause policy. Revisit this work if
Play regularly makes controls, scrolling or window interaction stall after
launch or a long pause. If the interface responds promptly and the only issue
is the wait for sound, moving startup off the main thread is unlikely to help.

## What still blocks

A cold start is any Play that needs to start a stopped or paused audio engine.
In [PlaybackController.swift](../Sources/Takes/PlaybackController.swift),
`play()` calls `ensureEngineRunning()` on the main actor. The synchronous
`AVAudioEngine.start()` call can hold up both drawing and input processing
while the output device starts. Scheduling and transport anchoring follow it.

Apple documents that [pause()](https://developer.apple.com/documentation/avfaudio/avaudioengine/pause())
retains prepared resources but stops the audio hardware.
[Start()](https://developer.apple.com/documentation/avfaudio/avaudioengine/start())
starts the hardware again. Calling `prepare()` alone cannot eliminate that step.

The [current playback policy](performance-plan-status.md) already avoids most
restarts. Pause silences players immediately and keeps the engine running for
five seconds. Stop and playlist completion pause it immediately. Playing Next,
Previous and automatic advance reuse the running engine. Preserve those paths
and the single-engine design.

## Evidence and decision criteria

An isolated Swift probe on a Mac using BearPods over Bluetooth at 48 kHz
reproduced the player and mixer graph with a silent local WAV. Each row shows
medians across 20 trials per condition, with the test suite idle.

| Operation | Pause and restart engine | Reuse running engine |
| --- | ---: | ---: |
| Resume after a 200 ms pause | 313 ms | 9 ms |
| Reopen file and replace player and mixer | 550 ms | 14 ms |

The engine start call alone took a median of 304 ms on resume and 506 ms
during replacement. These timings measure synchronous API work. They exclude
the app UI and the delay until sound reaches the listener. The restart column
reproduces the former behavior. The probe did not measure a five-second timeout
or establish a typical delay for other devices.

Before refactoring, reproduce the reported stall in Takes. Record the Mac,
macOS version, output route, sample rate, file type and active lane count.
Compare built-in output and Bluetooth. Try first Play, resume after two seconds,
resume after ten seconds and a playing track change. Use Instruments and
signposts to separate input handling, file open, graph replacement, engine
start, scheduling and the first UI update. Record median and tail latencies.
Measure audible onset separately if that is the complaint.

Proceed if cold startup repeatedly stalls the UI and traces attribute the
stall to main-thread audio work. If file access or another operation dominates,
target that operation first.

## Recommended design

Give a **dedicated serial audio executor** exclusive ownership of the one
engine, attached nodes, open playback files and scheduling operations. Keep
observable UI state, user intent, navigation and persistence on the main actor.
Use a serial dispatch queue or a Swift actor backed by a dedicated serial
executor. This executor handles control operations outside the audio render
callback.

Moving only `engine.start()` into a detached task would leave the main actor
free to detach nodes, replace the graph or pause the same engine during
startup. Waiting on a lock from the main thread would reintroduce the stall.

1. **Establish ownership.** Audit every engine and player access in
   `PlaybackController`, including configuration notifications, gain and mute,
   imports, removal, seeks, loop scheduling and teardown. Pass value snapshots
   and stable IDs across the boundary. Keep live AVFoundation objects with
   their owner. Keep inactive playlist items free of nodes and waveform work.
2. **Represent pending Play explicitly.** Acknowledge input immediately and
   allow cancellation. Distinguish starting from playing so the playhead,
   elapsed time, Now Playing and saved position stay parked until playback
   starts. Coalesce duplicate Play commands.
3. **Make startup cancellable at the application level.** Pair the runtime
   context and generation with a transport request ID. Pause, Stop, a newer
   seek or a replacement can supersede Play within the same runtime. Split
   hardware startup from starting players. After startup returns, revalidate
   intent before authorizing playback. A cancel queued behind a blocking
   start cannot prevent stale audio if that same operation also starts players.
   Discard stale results and release an unused running engine. Never wait
   synchronously on the main actor.
4. **Preserve timing.** Return the schedule anchor captured when players start,
   including its transport position and monotonic timestamp. Publish it only
   for the current request. Preserve `displayTransportPosition()`, the
   `rescheduleAndStart` loop pre-queue and the playlist file-time mapping.
   Keep the existing rendering path free of per-frame SwiftUI updates.
5. **Handle recovery.** Serialize device changes and teardown with startup.
   Keep the loaded item available for retry on failure. A superseded operation
   must never overwrite a newer error, change selection or start old audio.

Review [PlaylistCoordinator.swift](../Sources/Takes/PlaylistCoordinator.swift)
alongside the controller. Its activation and navigation guards protect runtime
replacement. They do not cover every transport command within a single item.
Preserve paused workspace restoration and the ordering of external opens.

## Verification

- Inject a controllable startup delay and failure at the executor boundary.
  Hold startup pending while the main actor processes a UI action. Exercise
  Play twice, Pause, Stop, seek, Next, Previous, item removal, mode changes
  and output changes before releasing startup. Assert that only the latest
  valid request can start players. Check failure followed by retry.
- Extend [PlaylistRuntimeTests](../Tests/TakesTests/PlaylistRuntimeTests.swift)
  and [PlaylistCoordinatorTests](../Tests/TakesTests/PlaylistCoordinatorTests.swift).
  Retain checks for quick resume, timeout, immediate Stop, automatic advance,
  skipped files and engine start counts. Run the full suite with fresh
  DerivedData using [AGENTS.md](../AGENTS.md).
- Repeat the baseline measurements with a separate Debug build. Confirm that
  input and drawing continue during a cold start, the main thread never waits
  for the executor, and warm resume and track changes retain their latency.
  Check idle CPU after five seconds and after playlist completion.
- Listen for stale audio during rapid commands. Verify synchronized Compare
  lanes, gain changes, loop wraps and file position across mode changes.
  Report UI responsiveness and audible startup delay separately.
