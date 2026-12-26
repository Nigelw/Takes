# Takes Agent Notes

Takes is a native macOS SwiftUI app built with Xcode. App code lives in
`Sources/Takes/` and tests in `Tests/TakesTests/`.

## Verification

Use `xcodebuild test` with fresh DerivedData under `/private/tmp`:

```bash
xcodebuild \
  -project Takes.xcodeproj \
  -scheme Takes \
  -destination 'platform=macOS' \
  -derivedDataPath /private/tmp/takes-derived-data \
  CODE_SIGNING_ALLOWED=NO \
  test
```

Use a separate Debug build for manual app or UI checks:

```bash
xcodebuild \
  -project Takes.xcodeproj \
  -scheme Takes \
  -configuration Debug \
  -derivedDataPath /private/tmp/takes-debug-derived-data \
  CODE_SIGNING_ALLOWED=NO \
  build
```

## Entry points

- `WorkspaceView.swift` owns mode navigation, shared import and Locate routing,
  and main-window chrome. `TakesApp.swift` owns app commands and Finder opens.
- `PlaylistCoordinator.swift` owns workspace edits, Undo, and runtime
  activation. `PlaylistPlaybackBoundary.swift` translates between playlist
  file time and comparison timeline time.
- `PlaybackController.swift` owns audio scheduling and transport.
  `PlaylistPersistenceController.swift` owns restore and save timing.
  `PlaylistWorkspaceStore.swift` owns snapshot format and recovery.
- `PlaylistOutlineView.swift` owns the AppKit playlist table.
  `ContentView.swift` owns the Compare timeline and lanes.
- `WorkspaceControlBar.swift` owns the control bar both modes share, the
  Compact header, and the toolbar with the layout button. `TimelineStrip.swift` owns Compact's
  progress line and Compare's minimap. `WorkspaceVisibility` in
  `AppSettings.swift` holds the layout and what it shows, and
  `TakesWindowPolicy` derives every bar and window height from it.

## Constraints to preserve

- Keep one `PlaybackController` and audio engine. Inactive playlist items are
  persisted values with no audio nodes or waveform generation. Navigate through
  `replaceRuntimeSession(_:context:)`.
- Route new open and import entry points through the shared path. Capture
  `PlaylistImportDestination` before asynchronous work. Preserve workspace-wide
  duplicate detection by standardized, symlink-resolved URL and the 32-version
  limit per item.
- Apply comparison edits and rebase Undo by stable version ID. Playlist
  playback uses original gain and file time. Read the transport anchor and
  active offset from the same runtime when handing off between modes.
- Compare keeps missing files as silent lanes without audio nodes or waveform
  work. Preserve the runtime and remaining tracks' adjustments when removing a
  lane with surviving versions. Rejection changes update loaded lanes in place.
- The playlist key is derived from version order and rejection state. Changing
  it leaves the current playback version alone. Preserve older snapshot
  decoding when changing the workspace format.
- Restore the workspace paused before draining external opens. Failed recovery
  blocks automatic saves. Keep snapshots side-effect free and save observation
  independent of frame-by-frame viewport motion. Position checkpoints run only
  when Remember Playback Position is enabled.
- Keep the playlist as an `NSOutlineView`. Its native drag callbacks support
  selection, insertion feedback, and multi-row previews. Mirror selection and
  expansion through `PlaylistPresentationState`. Read the drag notes before
  changing any drop target in the main window.
- Keep global shortcuts focus-safe so active text fields retain editing keys.

## Playback and rendering performance

- Derive live position from schedule anchors via `displayTransportPosition()`.
  Write observed transport position only at anchor events. Keep elapsed digits
  in a leaf that updates once per displayed second.
- Drive continuous playhead, meter, and marquee motion with Core Animation.
  Keep steady playback free of per-frame SwiftUI invalidation.
- Draw waveform paths synchronously from the peak pyramid. Asynchronous
  rasterized images caused blank or stale lanes during zoom and scroll. Keep
  viewport updates in lane leaves through `LaneViewportStore`, with track rows
  and info strips isolated from per-scroll and per-zoom updates. The minimap
  reads the visible window too, so keep it a leaf.
- Pre-queue the next loop or repeat iteration. Keep wraps to re-anchoring,
  audibility changes, and queueing the following iteration. Schedule changes
  go through `rescheduleAndStart` to re-arm the pre-queue.

## Read when relevant

- Read the [metadata editor specification](docs/metadata-editor.md) and
  [implementation checklist](docs/metadata-editor-implementation.md) before
  working on tag editing, purchaser information removal or playlist privacy
  badges. The checklist tracks planned work and verification by phase.
- [Playlist row drag](docs/playlist-row-drag.md) explains AppKit's count-badge
  behavior, the main-window drop-target constraints, and manual drag checks.
- [Window layouts](docs/window-layouts.md) describes Showcase and Compact,
  what each can hide, and how the window resizes between them.
- [Performance plan and measurements](docs/performance-plan-status.md) records
  profiling results and regressions from earlier rendering approaches.
- [Comparative quality analysis](docs/comparative-quality-analysis.md) explains
  the ranking gates, abstention rules, and threshold findings. Read it before
  changing comparative metrics or pair alignment. Verify such changes with
  `scripts/analysis-benchmark.sh compare-benchmark` and
  `scripts/analysis-benchmark.sh` after generating the corpus with
  `scripts/make-analysis-corpus.sh`.

## Updating guidance

Use the implementation and tests to check current behavior. When a change
alters a documented command, constraint, or design decision, update the
affected guidance in the same PR. Keep rationale and manual verification
steps in the relevant feature doc.
