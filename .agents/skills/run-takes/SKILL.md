---
name: run-takes
description: Run, launch, start, build, screenshot, or verify the Takes macOS audio comparison app. Use when asked to run Takes, take a screenshot of Takes, test Takes UI, hand the app to the user to test, or confirm a UI change works.
---

Takes is a native macOS SwiftUI app for comparing multiple audio tracks on a shared transport timeline. It is driven by launching the `.app` bundle with `open`. From there you can either drive the UI yourself with **computer-use** tools, or just hand the running app to the user to test by hand.

All paths below are relative to the repo root (`Takes/`).

## Pick a mode

There are two ways to run the app. Choose based on what the user asked for:

- **Hand-off mode** — build, launch, and let the user test it themselves. Use this when the user says they want to test/try/drive it, "let me test", "I'll check it", or otherwise wants the app in front of them. Do **not** take screenshots or click around; just get it running and stop. See [Run (hand-off to user)](#run-hand-off-to-user).
- **Agent-driven mode** — build, launch, then verify the change yourself with computer-use (screenshots, clicks). Use this when asked to "take a screenshot", "confirm the change works", "verify the UI", or when the user isn't at the machine. See [Run (agent path)](#run-agent-path).

When it's ambiguous which mode is wanted, prefer hand-off mode and tell the user the app is ready for them to test.

## Prerequisites

- macOS (required — app won't build or run on Linux)
- Xcode with command-line tools: `xcode-select --install`
- No extra `apt-get` or `brew` packages needed

## Build

```bash
xcodebuild \
  -project Takes.xcodeproj \
  -scheme Takes \
  -configuration Debug \
  -derivedDataPath .derived-data \
  build
```

Output app: `.derived-data/Build/Products/Debug/Takes.app`

Build time: ~30 s cold, seconds incremental. Look for `** BUILD SUCCEEDED **` at the end.

## Run (agent path)

Use `build-debug.sh` to build, quit any running instance, and launch:

```bash
bash scripts/build-debug.sh
```

Skip the rebuild if the app is already built:

```bash
bash scripts/build-debug.sh --no-build
```

After the script prints `Takes is running`, use computer-use tools to interact:

1. Call `request_access` with `["Takes"]` (tier: full).
2. Call `screenshot` to see the current state.
3. Use `left_click`, `key`, `type`, etc. to interact.
4. Call `screenshot` (with `save_to_disk: true`) to capture the result.

## Load audio files (agent path)

To get audio into the app, **don't drive the open dialog with computer-use**. Instead pass the files to `build-debug.sh`, which relaunches the Debug build with them. The app declares `public.audio` as a handled document type and routes opened URLs through `AppDelegate.application(_:open:)`, the same code path as File ▸ Open / drag-and-drop:

```bash
bash scripts/build-debug.sh --no-build "Private/Audio Samples/track-a.m4a" "Private/Audio Samples/track-b.m4a"
```

- Leave out `--no-build` to build first. Relative paths are fine; the script makes them absolute.
- The relaunched build restores its playlist first, so the files **append** to it, like opening files normally. For a clean load, click Clear All first.
- Don't use `open -a "$APP" files…`. An installed Takes in `/Applications` has the same bundle ID, and Launch Services may hand the files to it instead of the Debug build. The script opens them with `open -n` as part of the launch, so they reach the new Debug process.
- Sample audio for testing lives in `Private/Audio Samples/` (e.g. the two `Where to Begin` takes make a good comparison pair).

After loading, use computer-use only for what genuinely needs eyes — confirming the waveform rendered, checking playback, reading the UI.

### Quit the app

Match the Debug build's path: `pkill -x Takes` would also quit an installed copy in `/Applications`.

```bash
pkill -f "$PWD/.derived-data/Build/Products/Debug/Takes.app/Contents/MacOS/Takes"
```

## Run (hand-off to user)

Build and launch, then stop and let the user drive it. `build-debug.sh` builds, quits any running instance, and launches:

```bash
bash scripts/build-debug.sh
```

Skip the rebuild if the app is already built and you only need it relaunched:

```bash
bash scripts/build-debug.sh --no-build
```

Once the script prints `Takes is running`, you're done — the app is on screen for the user. **Do not** call `request_access`, `screenshot`, or click anything. Tell the user it's ready to test, and optionally offer to preload sample audio (see [Load audio files](#load-audio-files-agent-path)) so they land on a populated timeline. Loading files from the shell is fine in this mode — it's the computer-use interaction you skip, not the setup.

## UI smoke checks

Use only the checks relevant to the change unless the user asks for a full manual pass:

1. Confirm the top transport shows play/pause, switch, blind listening,
   auto-align, zoom, repeat, and signed time readout controls.
2. Load one file and confirm it creates Track 1 and makes it active.
3. Load additional files and confirm they append in order.
4. Confirm switching cycles through three or more tracks in row order.
5. Confirm waveform lanes render progressively, the playhead spans visible
   lanes, and clicking a waveform lane seeks.
6. Confirm positive offsets create leading blank space and negative offsets
   extend the visible timeline left of zero.
7. Drag a row and confirm the session order changes without changing the active
   file unexpectedly.
8. Remove a non-active track during playback and confirm playback continues.
9. Remove the active track and confirm playback pauses and selects the next
    track, or previous if the removed track was last.
10. Toggle Repeat Off, Repeat One, and Switch & Repeat and confirm end-of-range
    behavior.
11. Drag a loop selection, play through it, resize it, then deselect it.
12. Zoom in/out, zoom to fit, and zoom to selection; confirm scroll/pinch keep
    the playhead and ruler aligned.
13. Toggle Blind Listening Mode and confirm rows show anonymous labels and
    placeholder waveforms without shifting layout.
14. Use Finder selection import, Music selection import, and Show in Finder from
    both UI/menu paths when those areas are affected.

## Gotchas

- **A failed build launches nothing.** `build-debug.sh` writes xcodebuild's output to `.derived-data/build-debug.log`. On success it prints `Build succeeded (N warnings; …)`. On failure it prints the `error:` lines (compiler errors included, with their file paths) and `** BUILD FAILED **`, exits with xcodebuild's non-zero status, and leaves any running Takes alone. Never report the app as ready unless the script printed `Takes is running` and exited 0; read the log for full context.
- **`open` returns immediately** — the process takes ~1 second to appear. `build-debug.sh` polls for the Debug build's process, matched by its path, to wait. Don't screenshot immediately after calling `open`; wait for the script to confirm the PID.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `** BUILD FAILED **` with missing Sparkle framework | Run `xcodebuild` once; it fetches the SPM dependency automatically on first run. If it still fails, open `Takes.xcodeproj` in Xcode once to resolve packages. |
| `open` reports the app can't be opened (damaged/quarantine) | Run `xattr -d com.apple.quarantine .derived-data/Build/Products/Debug/Takes.app` |
| `build-debug.sh` reports Takes did not start | Check Console.app for crash logs; usually a missing entitlement or code-signing issue on unsigned builds. Re-run the full build step. |
| The Debug build is already running from a previous session | `build-debug.sh` quits it before launching. It leaves an installed copy in `/Applications` running. |
