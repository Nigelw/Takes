# Takes macOS 15 cleanup plan

## Handoff to the implementing agent

Keep the existing interaction model while simplifying the code. Read [AGENTS.md](../AGENTS.md) and inspect the current diff first. Confirm the app and test targets require macOS 15 and the Playback menu uses `modifierKeyAlternate(.option)`. Preserve any uncommitted work on those changes.

Work in order. Keep each pass independently reviewable and split pass 3 into two independent experiments. Run the full suite after each retained change set. Give Nigel a Debug build and the corresponding checklist before stacking another interaction change on top. Record pending manual checks explicitly. Keep the previous working implementation wherever an experiment fails or remains unverified.

Leave the playlist outline, drag payloads, audio engine, waveform rendering, offset editor, window sizing policy and observation architecture alone. Some changes below were already possible before macOS 15.

## Pass 1 — Modernize small APIs

- [TakesApp.swift](../Sources/Takes/TakesApp.swift) and [ContentView.swift](../Sources/Takes/ContentView.swift) — replace the five `NSApp.activate(ignoringOtherApps: true)` calls with `NSApp.activate()`. Preserve activation policy, window ordering and first-click handling. Check launch, inactive-window activation and both Debug tools.
- [ContentView.swift](../Sources/Takes/ContentView.swift) — try `NSCursor.columnResize` for the loop boundary in `setTimelineCursor`. Update the cursor instance in `cursorResetPolicyRestoresArrowOnlyOutsideTextInputs` in [SessionTests.swift](../Tests/TakesTests/SessionTests.swift). Keep the current hit zones and cursor manager until pass 3.
- [StreamingTrackImport.swift](../Sources/Takes/StreamingTrackImport.swift) — replace the manual lock in `YTDLPCancellableProcess` with a single [Mutex](https://developer.apple.com/documentation/synchronization/mutex) holding the process and cancellation flag. Use checked `Sendable`. Make registration and cancellation decisions under the lock. Terminate the captured process outside it. Preserve cancellation before launch, in the gap between launch and registration, during download and after exit. Avoid duplicate termination.
- Add deterministic tests in [StreamingTrackImportTests.swift](../Tests/TakesTests/StreamingTrackImportTests.swift) using a local stub process or controlled synchronization. Cover both registration orders, repeated cancellation, normal completion and failure. Confirm cancellation yields `CancellationError` and leaves no running child. Existing manager installation tests cover a different path.

**Accept when** the suite passes, cancellation tests run offline and the activation and cursor checks below pass. Isolate any activation regression to its call site.

## Pass 2 — Give WorkspaceView ownership of the main window

[WorkspaceView.swift](../Sources/Takes/WorkspaceView.swift) hosts both modes. [ContentView.swift](../Sources/Takes/ContentView.swift) still discovers the same window and observes its key status separately.

1. Trace `MainWindowConfigurationView`, `mainWindow`, `mainWindowIsKey`, `InactiveWindowInteractionShield` and `windowActivityAppearance` in both views. Check all ContentView initializers before deleting any setup.
2. Keep window discovery, initial key status, window-specific notifications, text-focus refresh and the interaction shield in WorkspaceView. Pass the window reference and key status to Compare as read-only inputs. Preserve the mouse monitor's window identity checks, including when the window is initially nil or changes.
3. Remove Compare's duplicate appearance assignments and observers. Check whether the inherited transport appearance and workspace background render identically during the crossfade before removing the inner copies. Keep Compare's own inactive treatment where needed so the file-drop glow draws above it.
4. Preserve waveform synchronization, mouse monitor installation and teardown, and the playlist's retained selection and scroll position. Keep the Command-key exception in the shield. Check for stale references after repeated mode switches.

**Accept when** there is one main-window observer path for these two views and one shield, with no change to focus, activation, drop feedback or appearance. Keep separate rendering layers if removing them changes the transition.

## Pass 3 — Prototype native interactions independently

### 3A. Window dragging

Try [WindowDragGesture](https://developer.apple.com/documentation/swiftui/windowdraggesture) on the empty drag surfaces currently provided by `WindowDragArea` in [TransportControls.swift](../Sources/Takes/TransportControls.swift), [BottomBar.swift](../Sources/Takes/BottomBar.swift) and [CoverArtwork.swift](../Sources/Takes/CoverArtwork.swift). Preserve their background or overlay placement. Avoid a window-wide gesture or content shape that captures controls.

Check double-click behavior against a standard macOS title bar for every available system setting. The old helper reads `AppleActionOnDoubleClick` and falls back to zoom. Record any existing difference for Fill separately. Do not assume the gesture handles double-clicks. Remove the helper only if dragging, double-clicks and adjacent controls all work. Otherwise keep the helper and document the gap.

### 3B. Timeline cursors

Try SwiftUI [PointerStyle](https://developer.apple.com/documentation/swiftui/pointerstyle) on the existing playhead and loop hit regions in ContentView. Evaluate `.grabIdle`, `.grabActive` and `.columnResize`. Preserve the ruler grabber, lane hit widths and playhead priority over loop edges, including over lane strips. Keep the offset field's I-beam elsewhere.

Check the AppKit scroll overlay and view boundary crossings before removing `reassertTimelineCursor`. Remove only redundant cursor work. The mouse monitor also handles clicks and text editing. Avoid publishing mouse movement or playback position through the whole view tree to drive cursor changes.

**Accept each experiment separately** only if its checklist passes and the result simplifies the implementation. Report any retained AppKit code and the specific behavior it protects.

## Agent verification and handoff

Use a fresh DerivedData directory for each test run from the repo root.

```sh
test_dir=$(mktemp -d /private/tmp/takes-macos15-tests.XXXXXX)
xcodebuild -project Takes.xcodeproj -scheme Takes \
  -destination 'platform=macOS' -derivedDataPath "$test_dir" \
  CODE_SIGNING_ALLOWED=NO test
git diff --check
```

Use the run-takes skill for a separate Debug build. Confirm build success before launching. The launch script restarts Takes, so avoid interrupting an active import or manual check. For each handoff record the revision or diff, macOS version, test result, checks completed and outstanding, and which changes to keep or revert. Test on macOS 15 and the current development OS where available. Identify any untested OS.

## Nigel's manual checklist

**Setup** — Use two short local audio files in one comparison and at least one other playlist item. Keep one lane at zero offset and nudge the other. Before changes, try the inactive-window and drag checks once as a baseline. Repeat each section on its corresponding build. Report the check ID, observed behavior and macOS version for failures.

### Pass 1

- [ ] **1A** Launch Takes from Finder. Switch to another app, then click Play in the inactive Takes window. The first click activates Takes without starting playback. The second starts playback.
- [ ] **1B** In a Debug build, open Analysis twice, then Compare Quality twice. Each command brings the intended window forward without leaving duplicate windows. Close them and return to Takes.
- [ ] **1C** Create a loop. Hover and drag both edges. The horizontal resize cursor appears on both boundaries and clears when you leave.
- [ ] **1D** With a supported URL you can download, start a streaming import. Choose Cancel Import during download. Confirm progress ends, no cancelled track appears and a subsequent import succeeds. If unavailable, mark this check skipped and rely on the agent's offline cancellation tests for that path.

### Pass 2

- [ ] **2A** Scroll the playlist, select a group, enter Compare and return several times during playback. Selection, scroll position and playback remain stable. No background flash or double dimming appears.
- [ ] **2B** In each mode, switch to Finder and back. Try a first click, right-click and scroll separately while inactive. Each activates the window without operating the underlying control. Command-click follows the baseline exception.
- [ ] **2C** Edit a lane offset, open and dismiss the file picker, then return to editing. Typing stays in the field. After finishing the edit, Space controls playback again. With the zero-offset lane active, hold Option in Playback and confirm Reset All Offsets is enabled.
- [ ] **2D** Switch light and dark appearance, toggle Artwork, Player and Playlist, and resize the window. Check the title bar for seams and the toggles for missed clicks. Drag an audio file from Finder over each inactive mode, then drag out without dropping. The highlight stays vivid and clears on exit.

### Pass 3A

- [ ] **3A-1** Drag from artwork and empty space on both bars in each mode. The window moves smoothly. Buttons, sliders, seeking and title bar toggles still work without moving the window.
- [ ] **3A-2** Note your original double-click preference in System Settings → Desktop & Dock. For each available option (Fill, Zoom, Minimize, Do Nothing), double-click a standard title bar and then each Takes drag surface. Compare results and restore your original preference afterward.

### Pass 3B

- [ ] **3B-1** Hover the ruler grabber and playhead line across multiple lanes. The open hand becomes a closed hand while dragging. Release outside the timeline and confirm the cursor recovers.
- [ ] **3B-2** Hover and drag both loop edges, including over a lane strip. Put the playhead on an edge. The playhead wins at the overlap. Away from the handles, the offset field shows an I-beam and remains editable.
- [ ] **3B-3** Repeat while playing, after scrolling and zooming, and after leaving and reopening Compare. Cross between the timeline, offset field and toolbar slowly. Look for flicker, a stuck cursor, missed clicks or playback stutter.
