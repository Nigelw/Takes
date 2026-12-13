# Takes Agent Notes

Takes is an Xcode-based native macOS SwiftUI app, not a SwiftPM package. Do not
use `swift test` as the verification path.

## Keeping this file current

After any merge or PR, review this file and update it to match the merged code
before considering the work done. Check the ownership list, Playback Model,
Behavior Invariants (especially the performance-architecture ones), and Test
Map against what changed, and verify any symbol or behavior it names still
exists before relying on it. Treat a stale AGENTS.md as a bug: its whole value
is that an agent can trust it without re-deriving the codebase.

## Verification

Use `xcodebuild test` with fresh DerivedData under `/private/tmp` for the
canonical repo check:

```bash
xcodebuild \
  -project Takes.xcodeproj \
  -scheme Takes \
  -destination 'platform=macOS' \
  -derivedDataPath /private/tmp/takes-derived-data \
  CODE_SIGNING_ALLOWED=NO \
  test
```

Use a separate Debug build when a manual app/UI sanity check is needed:

```bash
xcodebuild \
  -project Takes.xcodeproj \
  -scheme Takes \
  -configuration Debug \
  -derivedDataPath /private/tmp/takes-debug-derived-data \
  CODE_SIGNING_ALLOWED=NO \
  build
```

## Project Shape

Main app code lives in `Sources/Takes/`. Tests live in `Tests/TakesTests/`.
The app project is `Takes.xcodeproj`.

Key ownership:

- `TakesApp.swift`: app windows, app/menu commands, files opened from Finder,
  remote media commands, the main-window size policy (`TakesWindowPolicy`:
  A2 default/minimum sizes, visibility toggle resizing, fitting the window
  to added and removed tracks (`frameFittingContent`), frame clamping), and
  Debug menu wiring.
- `WorkspaceView.swift`: playlist/comparison navigation, shared import routing,
  the shared Open and Locate file picker,
  startup restoration ordering, the playlist control bar
  (`PlaylistTransportView`) with the playlist bottom bar placed below the
  list, window-wide file drops (`WorkspaceFileDropDelegate`, its policy
  `WorkspaceDrop`), the shared
  `FileImportEmptyState` badge and `FileImportHighlight` glow, keyboard focus
  handling (including Esc clearing compare's loop), when the
  window fits its tracks (`scheduleContentFit`), the
  window chrome both modes share: the cover above the control bar and the
  titlebar Artwork, Player, and Playlist toggles, and the main window
  itself: it alone finds the window (`MainWindowConfigurationView`),
  observes its key status and installs the inactive-window shield
  (`InactiveWindowInteractionShield`); compare gets the window and key
  status as inputs.
- `TransportControls.swift`: the A2 control bar both modes share
  (`ControlBarLayout`: transport row and readout slot (playlist only);
  `ControlBarMetrics`; `ControlBarSideButtonStyle` for Shuffle/Blind/Repeat
  (`SideButtonAppearance`) and `ControlBarRepeatSymbol`;
  `ControlBarDivider`), v2.9.0's `CircleTransportButtonStyle`,
  `SevenSegmentDisplay`,
  window drag/background helpers (`WindowDragArea`: `WindowDragGesture`,
  plus the title bar double-click action, `TitlebarDoubleClickAction`,
  inside the titlebar band only), and the Debug Appearance Tuner.
- `BottomBar.swift`: the A2 bottom bar both modes share (A2 §7):
  `BottomBarLayout` and `BottomBarMetrics`, the +/− segmented control
  (`BottomBarAddRemoveControl`), the Reject button
  (`BottomBarRejectButton`), the playlist bar (`PlaylistBottomBar`, its
  summary text in `PlaylistSummaryText`), the compare bar
  (`CompareBottomBar`: `CompareAlignButton` with the "Couldn't Align Tracks"
  popover and `AlignmentOfferText`, and the zoom leaf `CompareZoomControl`),
  and the compare bar's enablement (`CompareBottomBarState`).
- `DotMatrixReadout.swift`: the playlist readout
  (`PlaylistControlBarReadout`, its title rule in `ControlBarReadoutTitle`),
  the elapsed-time leaf both modes use (`ControlBarElapsedDigits`), the
  compare info bar's framed time (`CompareInfoBarTime`), the dot-matrix
  text and marquee, the seekable LED meter (`DotMatrixProgressBar`), and the
  Glass frame (`readoutGlass`).
- `CoverArtwork.swift`: `PlaylistArtworkStore` (in-memory, downsampled,
  bounded embedded-artwork caches: the cover, and the playlist rows'
  thumbnails), the width-scaled cover view, the record placeholder
  (`RecordPlaceholder`: the bundled bitmaps' names, geometry and
  cover-square sizing), the empty-state and Blind Listening artwork
  (`PlaceholderArtwork`: its roles, image names, grounds and random
  picks), the cover's placeholder view and its live ground
  (`CoverPlaceholder`, `CoverGround`, `CoverPlaceholderView`), and the
  titlebar toggle style and custom artwork sleeve glyph.
- `ArtworkTransitions.swift`: the cover's track change animations
  (`ArtworkTransitionStyle`, chosen in Settings ▸ General ▸ Appearance ▸
  Artwork animation, `AppSettings.trackChangeAnimation`), artwork
  fingerprints, prepared backgrounds, the interruptible preview
  (`ArtworkTransitionPreview`), and the Carousel's strip of covers
  (`ArtworkCarousel`, `ArtworkCarouselSegment`).
- `PlaylistView.swift`: the playlist list's SwiftUI host (empty state, no
  header bar), selection/expansion presentation state, the Track menu, and
  the selection-aware organization commands (`PlaylistCommandContext`,
  including Reject / Clear Rejection's targets, `rejectionTargets`); the
  Track menu's focused validation (`PlaylistOrganizationAvailability`)
  for Move Up/Down, Group/Ungroup Versions, and Reject, in that order;
  and `PlaylistRejectionCommand`
  (the command's title rule and its R key).
- `PlaylistOutlineView.swift`: the playlist table — an `NSOutlineView` wrapped
  in `NSViewRepresentable` (items with versions as children), the A2 rows
  (`PlaylistRowMetrics`, `PlaylistRowView`, `PlaylistItemCellView`,
  `PlaylistVersionCellView` and its mark column, the thumbnail with its
  rejection badge, chevron and Compare pill views, and `PlaylistGlyphView`
  for their glyphs), the row text colours (`PlaylistRowTextStyle`),
  visible-row thumbnail requests, context menu, keyboard
  handling, and the table's drag-and-drop callbacks (`PlaylistOutlineController`)
  and drop feedback (`PlaylistNSOutlineView.showDropFeedback`). Row colors
  are `PlaylistRowPalette` in `Theme.swift`.
- `PlaylistRowDrag.swift`: playlist row drags
  ([docs/playlist-row-drag.md](docs/playlist-row-drag.md)): where a drop
  lands (`PlaylistRowDrop`, pure over playlist values), the drag in flight
  and its dragging items (`PlaylistRowDrag`), the drag image
  (`PlaylistRowDragPreview`), the file column (`RowDragFileLayout`) and the
  insertion line (`PlaylistDropInsertionLine`).
- `ContentView.swift`: the compare control bar's buttons, the compare title
  bar (`CompareInfoBar`: `CompareInfoBarMetrics`, the version count and
  `CompareInfoBarText`, the centring `CompareInfoBarRow`, and
  `CompareDoneButtonStyle`; [docs/a2-compare-info-bar-spec.md](docs/a2-compare-info-bar-spec.md)),
  and the compact compare area (A2 §8): ruler and lane sizing
  (`CompareLaneLayout`), the 21 pt ruler (`TimelineHeaderRulerView`,
  `TimelineRulerMetrics`), the
  playhead (`PlayheadGeometry`, `TimelinePlayheadVisual`), the full-width
  lanes (`TrackRowView` → `LaneView` → `WaveformLaneView`), their info
  strips (`LaneStripView`, `LaneOffsetField`, `LaneStripText`, the strip's
  drag source and context menu, `RejectionBadgeView`), the lane hatching
  (`LanePresentation`, `LaneHatching`), loop gestures, and reorder
  drag-and-drop.
  The compare bottom bar sits below the lanes; it lives in `BottomBar.swift`.
- `AppSettings.swift` and `SettingsView.swift`: persisted user preferences
  (including `WorkspaceVisibility`, the titlebar toggles' state) and the Settings
  window.
- `PlaybackController.swift`: loading files, session state, transport control,
  playback scheduling, audibility, compare switching, and applying
  rejection to loaded lanes in place (`setRejectedTracks`).
- `Models.swift`: `LoadedTrack` (including `isMissing` and `isRejected`),
  `SessionTrack`, `ComparisonSession` (switching: `canSwitchPlayback`,
  `switchTarget(forward:)`; Align's `hasMultipleTracks`), `PlaybackError`,
  repeat modes, loop regions, and timeline marker helpers.
- `PlaylistWorkspace.swift`: playlist value model (the culling flags
  `PlaylistItem.isRejected` and `PlaylistVersion.isRejected`, the derived
  `PlaylistItem.keyVersion`, schema-1 decoding of the retired stored key),
  stable version ownership, organization operations (`setRejected`
  included), and snapshot validation.
- `PlaylistCoordinator.swift`: mode transitions, captured-destination imports,
  playlist traversal (skipping rejected and unavailable tracks),
  organization/Undo (Reject / Clear Rejection: `toggleRejection`), and active
  runtime coordination.
- `PlaylistWorkspaceStore.swift`: versioned atomic snapshots (schema 2;
  schema 1 still decodes, `migratableSchemaVersions`), recovery protection,
  bookmarks, and retained download storage. Debug builds use Application
  Support's `Takes Internal` directory for the playlist, its backup, and
  retained downloads. Beta and release builds share the `Takes` directory.
- `PlaylistPersistenceController.swift`: startup restoration, event saves,
  opt-in playback-position checkpoints, and quit-time flushing.
- `PlaylistStreamingImporter.swift`: streaming downloads into workspace storage.
- `PlaylistPlaybackBoundary.swift`: value conversion between playlist versions
  and comparison sessions, file-time mapping, and adjustment capture by ID.
- `PlaylistContracts.swift`: captured import destinations, runtime activation
  identities, and the workspace persistence protocol.
- `TransportMapping.swift`: pure transport math, signed timeline bounds,
  transport-to-file mapping, audibility checks, and gain conversion.
- `TrackAligner.swift`: audio-derived quick alignment and deeper tempo
  analysis.
- `TrackMetadataMatcher.swift`: normalized title matching with filename
  fallback for automatic playlist grouping.
- `TrackSimilarityClustering.swift`: deterministic conservative grouping and
  existing-item admission from pairwise metadata evidence.
- `RejectedMark.swift`: the rejection mark, a broken heart drawn in code
  (culling §9.1): its geometry on the 24-unit grid (the zigzag per size,
  starting with a short drop from the notch, and the halves moved apart),
  its image, the bar button's filled and outline template images
  (`templateImage(size:filled:)`; the outline is one heart whose inner edge
  is a smaller heart, `innerHeart`, with a crack line from that heart's top
  centre to its bottom point, `outlineCrack`; its point, `outlineTip`, is
  shorter and blunter than the filled mark's `tip`, and the crack narrows
  into it, `outlineCrackShape`), and the badge's ring outline.
- `WaveformStore.swift`: in-memory (process-lifetime) waveform generation —
  bounded to 2 concurrent decodes in session (top-first) order — plus the
  multi-resolution peak pyramid (`Waveform.reducedLevels`) the lanes draw
  from. No disk caches. A new runtime context restarts in-flight generations;
  finished waveforms survive a re-activation of the same item (for example,
  regrouping can rebuild the runtime), so lanes don't redraw
  from scratch. Finished waveforms also go into `WaveformCache.shared`
  (process lifetime, keyed by `WaveformSource.Identity`: path, size and
  modification date; least recently used evicted past 64 MB), which
  outlives compare's view and its `WaveformStore`, so re-entering an item
  already compared, or any item sharing a file, draws its lanes without
  decoding. Only a full read is cached (`WaveformProgress.decoded`); a
  cancelled decode, or one that stopped early (`.stoppedEarly`: the file
  wouldn't open or a read failed or came up short), is not, so the next
  activation retries it. The identity reads size and date from the
  symlink-resolved file, so rewriting a link's target misses the cache.
- `AudioFileLoader.swift`: local file metadata through `AVAudioFile`, embedded
  title/artist/album tags and cover art (`embeddedArtworkData(for:)`) through
  `AVURLAsset`, and audio-runtime file preparation.
- `LibraryTrackSelectionLoader.swift`: AppleScript-based Music.app selection
  loading.
- `MusicPlaylistLibrary.swift` and `MusicPlaylistSheet.swift`: playlist-only
  Add Tracks to Apple Music… from the File and row menus. The File command
  uses the selected rows or all track rows when the selection is empty.
  Kept track rows send
  their kept versions, rejected track rows send their versions, and a selected
  child on its own sends that version. For mixed selections, the destination
  picker offers counted Add All Tracks (Return), Add Kept (⌘K) and Add Rejected (⌘R).
  Choose Apple Music Library to import without choosing a playlist. Playlist
  folders appear as nested submenus keyed by persistent ID.
  Takes remembers the last chosen destination for the app session.
  The AppleScript transfer sends each resolved file directly to Music and
  reports partial results.
- `RejectedFileMove.swift`: opt-in moves into a `Rejected` folder beside each
  source. `PlaylistFileReference.rejectionOriginalURL` remembers where to restore
  the file when both rejection flags clear. Clearing rejection and Undo can
  restore tracked moves after the preference is turned off. Moves fail on name
  collisions and cleanup removes only empty folders.
- `StreamingTrackImport.swift`: streaming URL metadata, yt-dlp management, and
  downloaded audio import.
- `SoftwareUpdater.swift`: Sparkle and yt-dlp update state, including the
  opt-in `beta` channel. `scripts/build-release.sh --beta-notes` prepares
  local beta artifacts and a separate signed appcast candidate for that
  channel, archived with the `AppIconBeta` icon set
  (`ASSETCATALOG_COMPILER_APPICON_NAME`; Release builds use `AppIcon`,
  Debug builds `AppIconInternal`). The
  [beta release workflow](.agents/skills/release/beta.md)
  publishes the GitHub prerelease and appcast.
- `Analysis/`: the experimental single-file Analysis window (Debug → Analysis,
  ⌘⌥Z) and the experimental multi-track Compare Quality window
  (Debug → Compare Quality, ⇧⌘L). Both are debug-only and deliberately not
  integrated into the main UI. See
  [docs/experimental-audio-analysis.md](docs/experimental-audio-analysis.md)
  and
  [docs/comparative-quality-analysis.md](docs/comparative-quality-analysis.md).

## Playback Model

Takes keeps an ordered playlist with up to 32 versions per item and no global
32-file cap. Playlist playback loads only one version (the item's key
version, or the version named explicitly), at original gain and file time. Comparison loads only the current item's versions on a
shared signed timeline. Playback uses one
`AVAudioEngine`, one `AVAudioPlayerNode` per loaded track, and one per-track
mixer node per loaded track. All loaded tracks are scheduled against the same
transport model, and only the active track is audible.

Comparison transport behavior to preserve:

- Playback is allowed with one loaded track.
- The timeline is based on the union of loaded track ranges and the global 0:00
  point.
- Negative offsets extend the visible timeline before 0:00; positive offsets
  create leading empty space before a shifted track starts.
- If the active track is out of range, playback remains silent until transport
  re-enters that track's valid range.
- Repeat Off parks the playhead at the end of the playable range; the next Play
  starts from the beginning of the range.
- Repeat One restarts the current track at the beginning of the playable range.
- Switch & Repeat advances to the next track that isn't rejected or
  missing and restarts; with one track, or no other such track, it behaves
  like Repeat One.
- A selected loop constrains the playable range until the loop is deselected.
- Timeline zoom changes the visible window, not the underlying session range.
- `AVAudioEngineConfigurationChange` should reschedule playback after output
  route/configuration changes when possible.

## Behavior Invariants

These are here to prevent parallel implementations and subtle regressions:

- Keep one `PlaybackController` and audio engine. Inactive playlist items are
  persisted values, with no audio nodes or waveform generation. Navigation uses
  `replaceRuntimeSession(_:context:)`, never the legacy `clearTracks()` path.
- Capture `PlaylistImportDestination` before asynchronous import work. General
  imports create items; comparison imports target the captured item ID even if
  the user navigates. Canonical duplicate detection covers the whole workspace.
- Save comparison edits by stable version ID; playlist playback ignores their
  gain, offset, loop, and blind ordering. Mode transitions translate file time.
  Read the transport and active offset from the same runtime when handing off.
  Back, and a Compare restoration that fails for a reason other than a
  missing file, return to the playlist. Missing files never block compare
  (next item).
- Compare opens with missing files. `materializedComparisonItem` returns
  the missing version IDs; `activateComparison` marks their tracks
  `LoadedTrack.isMissing` and starts on the first available version when the
  incoming one is missing. A missing track keeps its lane (from stored
  metadata) but gets no audio nodes (`replaceRuntimeSession` skips it), no
  waveform decode (`WaveformStore.sync`), and no alignment; it is silent
  like a track out of range, and `ComparisonSession.isPlayable` needs at
  least one available track. When no lane is playable, Play does nothing in
  Compare. Switch Track passes over the missing lane
  (`SessionTrack.isSwitchable`); clicking its lane or its number hotkey
  still selects it. Its lane draws
  no waveform and shows the rejected lanes' neutral hatching across the
  whole lane (`LaneHatching`, drawn by `TrackRowView`, blind or not; there
  is no dashed warning band), its strip dims like a rejected lane's and
  shows `File Not Found` in place of the format, and the lane menu adds
  Locate File… (the playlist's Locate
  dialog, through `ContentView.locateVersion`) and disables Reveal in
  Finder. Locating any version of the compared item rebuilds compare
  (`locateFile`), keeping the audible version.
- Restore before draining external-open events and always restore paused.
  Remember Playback Position defaults to off. Workspace restoration keeps the
  current item and version and starts at the version's file beginning when
  this setting is off. Event and quit saves write zero file position in that
  case, and periodic position checkpoints only save when opted in.
  Failed recovery blocks automatic saves; successful streaming downloads stay
  in workspace storage so navigation, quit, and Undo cannot delete them.
- Keep persistence snapshots side-effect free. Position checkpoints may read
  transport anchors but must not create periodic observed workspace mutations.
  Save observation follows the settled viewport revision so scrolling and
  animated playback page turns do not rearm it per frame.
- Route new import/open entry points through the existing shared loading path
  instead of adding separate import behavior.
- Adding files to Compare or organizing playlist versions beyond the 32-version
  limit shows a version-limit alert and leaves group membership intact.
- Validate multi-row organization on one candidate workspace; use the source
  and destination references from before the edit for offset translation.
  Undo and Redo rebase the recorded edit against current versions and retain
  live playback by stable ID when that version survives.
- Automatic grouping uses the normalized title alone. Strip recognized
  performance markers and trailing performance descriptions before matching.
  Incoming and existing versions use the same rules. Each incoming version
  needs a match and no conflicts within a unique existing item, and imports
  never merge existing items. Normalize each version once per matching pass
  and recheck the matching inputs before committing evidence computed off the
  main actor.
- Preserve canonical duplicate detection by standardized, symlink-resolved file
  URL.
- Keep removal behavior state-safe: removing one version from an active
  comparison with surviving versions detaches only its audio nodes and
  preserves the runtime context, waveform work, and remaining offsets.
  Removing the active version pauses and selects a replacement immediately.
  Removing all tracks clears session-wide state.
- Preserve Blind Listening Mode as a runtime anonymization/shuffle layer that
  reapplies when importing while the mode is already enabled.
- The playlist table is an `NSOutlineView`, not a SwiftUI `List`. Do not move
  it back: SwiftUI row `onDrag` swallowed selection clicks and offered no
  insertion indicator, drop-on-row, or multi-row drag image.
  `PlaylistPresentationState` stays the source of truth for selection and
  expansion; the outline controller mirrors it in both directions.
  Imports preserve playlist selection and expansion. Newly imported groups
  start collapsed, including those opened in Compare by Shift-drop.
- Playlist row drags ([docs/playlist-row-drag.md](docs/playlist-row-drag.md),
  `PlaylistRowDrag.swift`) organize the playlist in-app (reorder, drop on a
  track to group, move versions between tracks, drop versions between
  tracks to separate them) and carry file URLs out to Finder. A dragged
  track carries every version whose file is there, each file once. Read
  the doc before changing drag code; the rules:
  - In-app drops read the dragged rows (`PlaylistRowDrag.nodes`), never the
    pasteboard.
  - Nothing in the main window refuses a row or lane drag: AppKit re-forms
    a refused drag and moves its count badge. `PlaylistRowDrop.resolve`
    returns a plan for every proposal; `.noChange` validates as a move,
    shows no feedback and is declined on release, so the preview slides back.
    The window's drop target validates row and lane drags as a move and
    declines them (`WorkspaceDrop`). No view inside a row registers for
    drag types (row glyphs are `PlaylistGlyphView`). The formation stays
    `.none`. A new view in the window that registers for file URLs breaks
    this.
  - Drop feedback goes through `PlaylistNSOutlineView.showDropFeedback`:
    AppKit's style is `.none` except for a drop on a row. The table draws
    its own insertion line, and `PlaylistRowView` highlights the parent
    when the line falls between versions. Individual tracks and groups use
    the same purple fill and ring. Selected rows stay inactive throughout
    the drag.
    The lower edge of an expanded parent inserts
    before its first version. A collapsed target pauses after AppKit's hover
    delay, then pulses the selection color twice over the purple fill before
    it opens. The ring stays visible. A dragged track never expands mid-drag.
  - The preview snapshots the grabbed row (`PlaylistRowView.dragImage`) at
    its displayed width and height, aligned to the original grab point.
    Unselected previews have a nearly opaque surface. Multi-row drags use
    the grouped artwork's translucent backing-card colors on 3 pt strips
    below and to the left, with a 24 pt limit for the stack.
    The deduplicated payload sizes the stack.
    The grabbed row leads even if it shares a file with a selected
    parent. The leading item's frame is a square in the artwork column.
    One custom image component draws the whole row and stack. Every other file gets
    a square below it (`RowDragFileLayout`) for Finder's icons. Dragged rows
    stay in place at 30% with their hover backgrounds hidden. Their selection
    fill fades out at pickup. The window animates a cancelled preview toward
    the grabbed row's current position and fades it at the viewport edge when
    the row is offscreen. The source rows stay dimmed and hover stays
    suppressed through the return slide. A visible selected preview fades out
    over the restored row, while the other dragged rows fade their selection
    fills back in. The selection fade and preview return respect Reduce Motion.
  - Drops that reorder siblings use `NSOutlineView.moveItem` with the
    dragged rows and their visible children above the other rows. The
    animation respects Reduce Motion. Drops that change group membership
    refresh the outline directly.
- During playlist row drags, `PlaylistNSOutlineView.adjustScroll` caps AppKit's
  vertical autoscroll step by elapsed time and eases the speed toward the
  viewport edge. Trackpad and wheel scrolling bypass that cap. The scroll view has zero vertical content
  insets so the drag-scroll zones extend to the top and bottom edges.
  The playlist's 5 pt end padding scrolls with the rows (`PlaylistClipView`).
  A resize that clamps the offset (growing past the last row) is undone
  when the clip shrinks again, unless the list was scrolled in between
  (`PlaylistClipView.setFrameSize`): compare's crossfade briefly grows the
  hidden list, and the list must come back where it was left.
  The empty outline shares the populated outline's top scroll origin so the
  first import shows the top padding even when the rows overflow the window.
  When files are added or removed, the outline retains the first visible row
  as a scroll anchor when possible and clamps the offset to the padded range.
- Finder file drops are position
  independent: they go through the shared import path, which merges into a
  metadata match or appends. Holding Shift at drop time creates one new
  comparison in drop order, even for a single audio file and with automatic
  grouping disabled. App icon drops use the same destination when Shift is
  held as AppKit delivers the document-open event. A regular drop onto the
  Compare window adds versions to that item.
- An external file drag over the window lights the visible list or waveform
  area with the v2.9.0 wash and edge glow, and shades the cover and the
  control bar, buttons included (`FileDropShade`, `Theme.fileDropShade`:
  black 10%; the control bar's `Theme.controlBarFileDropShade` is 20% in
  dark), driven by
  the `isFileDropTargeted` environment value. Compare's lane list has its own
  drop target, which combines its hover state with the window target's.
  The window-wide `onDrop` takes no `contentShape`: a full-window content
  shape made AppKit treat clicks in the titlebar band as window drags, so
  the titlebar toggles stopped responding.
  The empty playlist and timeline share a clickable badge that darkens and
  swaps its drag prompt for a click prompt on mouse hover. A file drag tints
  the badge and restores the drag prompt.
- Context-menu commands act on the selection when opened on a selected row and
  on the clicked row alone otherwise (`PlaylistCommandContext.rows`).
- Move Up/Down shifts selected tracks and selected versions one place among
  their siblings, keeping their relative order and disabling directions that
  would leave the order unchanged. A selected track covers its child rows.
  The commands animate playlist rows through `NSOutlineView.moveItem`, with
  selected rows and their expanded children above the rows they pass, and
  animate the active lane in Compare. Playlist Undo and Redo reuse the
  original move’s row IDs for the same native animation. Compare keeps the audio runtime in place, and
  a Blind Listening move changes only the displayed order. Both animations
  respect Reduce Motion.
  Group Versions uses the first selected track as the destination and selects
  its collapsed group row. A drop on a track row appends and selects the
  collapsed group. A drop between versions of an expanded group inserts
  there and selects the group row while keeping it expanded.
  Ungroup Versions splits all versions of each selected track and any
  individually selected versions into standalone tracks, then selects the
  resulting track rows.
- The playlist table (A2 §6) is one full-width column with no header.
  AppKit's disclosure triangle and indentation are suppressed
  (`frameOfOutlineCell`, `frameOfCell`); item rows (46 pt) draw their own
  chevron in an always-reserved 12 pt slot, only on multi-version items.
  `PlaylistRowView` draws every background (selection, hover, the
  drop-on-item ring) inside the 10 pt edge inset with a 6 pt radius; the
  geometry lives in `PlaylistRowMetrics`. Now playing draws no row
  background. Item and version
  titles truncate in the middle; item metadata truncates at the tail.
  Item rows use their key version's title tag or filename stem, duration,
  thumbnail, and metadata. A multi-version item's thumbnail shows two
  card edges below and left of the tile (`PlaylistRowMetrics.thumbnailStack`:
  each 1 pt smaller per side and 3 pt further down and left, a 2 pt strip).
  The edges are translucent (`PlaylistRowPalette.stackNearEdge`/`stackFarEdge`,
  the far one fainter) so a selected row's colour shows through. Each draws only
  its visible strip (`CardStack.visibleStrips`, a `PlaylistShapeView`), so
  the fills never add up where cards overlap. The Metadata tab in Settings controls which fields
  appear on the second line (`TrackMetadataField`, Artist by default).
  `PlaylistRowText.metadataLine` joins enabled, available values with ` • `.
- The key version is derived, never stored ([docs/culling-spec.md](docs/culling-spec.md)
  §2–3): `PlaylistItem.keyVersion` is the first version that isn't
  rejected, else the first version. Availability doesn't enter into it (a
  missing key stays key, so unplugging a drive never changes a row). To
  change it, reorder versions or reject the ones above it; there is no Set
  as Key Version command or control. A key change never touches playback:
  the current version keeps playing until the track is next reached by
  sequential navigation or played from its item row. Snapshot schema 2
  dropped `selectedVersionID`; decoding a schema-1 item moves its stored
  key to the front of `versions`.
- Version rows (30 pt) are named by their title tag, else the filename
  without its extension (`PlaylistRowText.versionName`). The row shows the
  duration. The title tooltip includes the filename and format details.
  A single click selects the row. The hover Compare pill turns white with
  accent text on a selected row (`PlaylistComparePill.isEmphasized`). Double-clicking (or Return on) an item row plays its key
  version, resuming a track that is already current on its current
  version; on a version row it plays that version from the beginning,
  rejected or not, and leaves the key alone. Unavailable files show a
  warning triangle with the load
  error in its tooltip. The warning shows the plain tile instead of the record placeholder.
  Double-clicking a row with a missing playback file opens the Locate picker
  for that version. A failed play attempt leaves playback alone. The row and
  lane context menus also offer Locate File…. The hover Compare pill
  (multi-version items only) and the context menu's Compare are the ways
  into compare from a row; neither asks to locate missing files first.
- Entering compare never starts an item: another item's playback stops, and
  only the item already playing keeps playing
  (`PlaylistCoordinator.enterComparison`). It starts on the playing version
  if that item is playing, otherwise on the key version.
- Culling ([docs/culling-spec.md](docs/culling-spec.md)): tracks and
  versions carry independent `isRejected` flags, saved by stable ID and
  carried by every organization operation (Ungroup Versions starts the new
  track unrejected). Reject / Clear Rejection is one toggle
  (`PlaylistCoordinator.toggleRejection`, one undoable organization edit
  rebased by ID): it reads Clear Rejection only when every target is
  rejected. Targets: the selection or clicked row
  (`PlaylistCommandContext.rejectionTargets`), where a selected item row
  targets the track only and version rows their versions; in compare the
  active lane, or the right-clicked lane in Compare. It appears in
  the Track menu, the row context menu, both bottom bars' Reject button
  and the lane menu. ⌘R runs it in both modes through the key monitor
  (`PlaylistRejectionCommand.keyCode`). Rejecting never moves rows, never
  changes the selection and never refreshes the audio runtime
  (`runtimeRequiresRefresh` ignores the flags): the current track or version
  keeps playing, and compare's lanes take the flag in place
  (`syncRuntimeRejection` → `PlaybackController.setRejectedTracks`).
- Rejected and missing rows dim to the same grey
  (`PlaylistRowTextStyle`, `PlaylistRowPalette.dimmedTitle`/`dimmedDetail`);
  the broken heart (`RejectedMark`) marks a rejection and the triangle a
  missing file. A missing file's empty tile (no artwork) stays at full
  strength so it reads as empty artwork; otherwise a dimmed item's
  thumbnail goes greyscale at 45% (a Core Image filter on the tile layer),
  and a rejected track carries the 16 pt broken-heart badge at its
  artwork's bottom-right, its 2 pt heart-shaped ring
  (`RejectedMark.ringOutline`, `PlaylistThumbnailView.badgeCutout`: an
  offset of the heart's silhouette, `gridSilhouette`, so it ends in one
  point below the split tip) cut out
  of the tile and stack (`PlaylistCardsView`'s mask) so the row shows
  around it and through its crack. A version row's 34 pt mark column holds
  the speaker, the warning and the 12 pt heart, side by side.
  Selected dimmed rows keep the selection colours at 65%. Rejected rows add
  "Rejected" to their accessibility value. The item row shows its own flag
  only; a track whose every version is rejected shows nothing extra.
- Now playing has no row background: the white speaker over the artwork
  carries a glow (`PlaylistRowPalette.nowPlayingSpeakerGlow`); the speaker over the artwork, the
  title, the metadata and the duration take the tint
  (`PlaylistRowPalette.nowPlayingTitle`/`nowPlayingDetail`), which replaces
  rejected dimming (a playing rejected track keeps its badge). An expanded
  track splits the state: the item row keeps its tinted text and the speaker
  moves to the playing version's mark column, whose text takes the tint
  (`PlaylistItemCellView.Content.showsSpeakerOnArtwork`); collapsing moves it
  back. The outline gets the current version (`currentVersionID`) for this.
- The playlist has no header bar. Its bottom bar (A2 §7) has Add Files…
  (⌘O's dialog) and Remove Selected (Delete's selection-aware removal),
  Reject (`BottomBarRejectButton`, the menu's targets; its heart is
  filled when every target is rejected, an outline otherwise, mixed
  selections included, like Photos' Favorite button), and the
  `N tracks · m:ss` summary (one track per item, at its key version's
  duration; rejected tracks are left out). Selecting multiple track rows
  shows `N of M tracks · m:ss` with the selected duration. This view
  counts explicitly selected rejected tracks and uses the full playlist
  count. The File menu has the import commands (⌘O, ⇧⌘O, ⇧⌘F, ⇧⌘M).
  Reveal in Finder (⇧⌘R) targets one selected playlist row or the active
  comparison version. In compare it is disabled during Blind Listening and
  when the active version's file is missing. The Track menu has
  Remove Selected Tracks and Remove All Tracks in the playlist, and Remove
  Current Version and Remove All Versions in compare (Delete and ⌘Delete
  in both modes).
- Help ▸ Debug ▸ Reset Window Size (`WorkspaceView.resetWindowSize`) turns
  the artwork on and sets the default 360 pt width and the mode's height: the
  playlist's default (760 pt, then stored as its height) or compare's fit
  to its lanes; top-left kept (`frameResettingSize(currentFrame:height:)`).
- The playlist outline stays mounted behind Compare to preserve its scroll
  position. Its native scroll view is hidden so AppKit tooltips stay off.
  On deactivation the outline releases AppKit first responder, declines
  keyboard, mouse and drag input, and stops writing selection or expansion
  back to the presentation state. Playlist row commands require playlist mode.
  Edit ▸ Select All uses the text responder when editing in the workspace.
- Keep global shortcuts focus-safe; active numeric text fields should retain
  normal text editing behavior. The key monitor (`WorkspaceView.setupKeyboard`)
  reads text editing from the first responder at each key press
  (`GlobalShortcutFocusPolicy`), never from `textInputIsFocused`: that
  notification-driven flag goes stale when a field is torn down mid-edit, and
  once blocked Space and every other global shortcut until relaunch. The flag
  only disables menu shortcuts (`canUseShortcuts`). Editing notifications
  come from workspace controls, excluding sheets and other windows. The
  workspace rechecks its responder after a sheet ends, on return to the key
  window, and on mode switches.
- Transport shortcuts differ by mode. Playlist: Space play/pause; ⌘← / ⌘→
  Previous / Next Track, which behave like a media player
  (`PlaylistCoordinator.previous`/`next`): Previous restarts the track past
  `previousTrackRestartThreshold` (3 s), or when there is no previous track.
  Next and Previous follow the current list order with Shuffle off. In
  Shuffle, Previous walks back through listening history and Next retraces
  it before continuing the shuffle cycle. Next
  wraps with Repeat All, and past the last track returns to the first
  track that is neither rejected nor unavailable, paused (or does nothing
  if there is none). Sequential navigation (Previous through history and
  list order, Next, natural advancement, Repeat All, Shuffle, the media
  keys, the cover's Previous/Next) skips rejected tracks and unavailable
  files without adding the skipped items to listening history; natural
  advancement with only rejected tracks left ends playback. Explicit play
  (double-click, Return) ignores the flag, and Repeat One repeats a
  rejected current track. Space resumes the current track, rejected or
  not; with none, Play starts the first track that is neither rejected nor
  unavailable. The control bar's buttons and the media keys use the same
  commands. ⌥← / ⌥→ skip (⇧ for 10 s), since plain arrows move through the
  list. Edit ▸ Select All (⌘A) selects all visible rows in playlist mode when
  the list is shown and has tracks. Select Rejected and Select Kept replace
  the selection with matching track rows regardless of expansion. Both
  require a rejected track, and Select Kept also requires a kept track.
  Edit ▸ Deselect All (⌘D) and Esc clear the selection. Track ▸ Go
  to Current Track (⌘L) selects the current item. Compare: X / ⇧X Switch Track (passing
  over rejected and missing lanes in displayed order, Blind Listening's included,
  wrapping; disabled when `ComparisonSession.canSwitchPlayback` finds no
  switchable lane other than the active one), ⌘← / ⌘→
  Jump to Beginning / End, plain arrows skip, and Edit ▸ Deselect (⌘D) and
  Esc clear the loop (Esc does nothing without one). Clicking a lane and the number hotkeys select
  rejected lanes too. Both modes use ⌘R for Reject / Clear Rejection,
  ⌥⌘R for Change Repeat Mode (Playback ▸ Repeat), and ⌥⌘A / ⌥⌘P / ⌥⌘L
  for Show/Hide Artwork, Player and Playlist
  (`WorkspaceVisibility.Region.visibilityShortcut`, through
  `MainWindowCommandState.toggleVisibility`, the titlebar toggles' path).
  Playback has Compare Versions (⌘], `PlaylistCommandContext.compare`, one
  multi-version item) and Back to Playlist (⌘[) together above Auto-Align
  Tracks (⇧⌘A). Playlist only: ⌥⌘S Shuffle and ⌘G / ⇧⌘G Group / Ungroup Versions.
  Both modes: ⌥⌘↑ / ⌥⌘↓
  Move Up / Down. The Playback menu ends with Nudge Track (⌘J / ⌘K, ⇧ for
  larger steps) and Reset Offset for the active compare lane; holding Option
  turns it into Reset All Offsets for every lane in the current comparison
  via SwiftUI’s `modifierKeyAlternate(.option)` (macOS 15+). Reset All
  is enabled whenever any lane has a nonzero offset.
  Option-double-clicking an offset field's "ms" does the
  same. The bulk reset applies
  the offsets together via `PlaybackController.setOffsets` and captures
  the comparison edits once.
- One main window serves both modes (A2). With the player and lower region
  visible, it opens 360 pt wide (760 tall with artwork, 412 without) and is
  user-resizable down to `TakesWindowPolicy.minimumSize(for:isComparison:)`:
  260 × 519 with the
  artwork, 260 × 271 without (the compare control bar, its info bar, the
  ruler, one whole lane and the bottom bar; `minimumHeightWithoutArtwork`).
  Only the playlist remembers its height (the width is shared):
  `WorkspaceView.switchModeHeight` stores it on entering compare and
  restores it on leaving (`TakesWindowPolicy.storePlaylistHeight`,
  `WorkspaceView.applyModeHeight`; defaults key `main.a2.height.playlist`).
  The stored height excludes the cover and is normalized to include the
  player. A live resize, a track fit and a clamped artwork toggle in
  expanded playlist mode store it too. Compare sizes the window to the item's
  lanes (`compareFittingHeight` through `frameSettingHeight`, growing or
  shrinking). Launch gives the restored mode its height (`restoreModeHeight`).
  The retired `main.a2.height.compare` key is removed on launch. The
  artwork toggle changes the height by the cover height less 12 pt, clamped
  on screen. Hiding the lower region fits the window to the visible
  artwork or player and preserves the expanded playlist height. The
  player toggle removes or restores the control bar height above the divider.
  The lower region owns the divider, so hiding it hides the divider too.
  The Player and Playlist toggles animate the window with the cover held at
  its height in the final frame (`WorkspaceView.regionResize`), since the
  room reserved below the cover changes before the window reaches its new
  height; the window and content minimums allow both layouts meanwhile.
  The Player slides behind the cover using the Artwork reveal geometry and
  timing. Its exposed height follows the window resize (`PlayerResize`),
  or animates in place when the frame cannot move. The lower region's
  divider follows the exposed edge of the player.
  Track fit, in both modes
  (`TakesWindowPolicy.frameFittingContent`): adding tracks grows a window
  too short to show every row (`playlistFittingHeight`: item rows and
  expanded version rows, with 5 pt above and below; `compareFittingHeight`: one lane per version),
  removing tracks shrinks a window taller than the rest need, and a window
  already tall enough keeps its height; top edge fixed, growth stops at the
  screen's bottom. `WorkspaceView.scheduleContentFit` follows the
  workspace's track count (the playlist's versions, or the compared item's),
  never the runtime's rows, so runtime rebuilds don't resize; it skips mode
  switches, restoration, a hidden lower region, a running artwork resize and full screen, and waits
  30 ms so an import's selection and expansion land first. Its
  frame autosaves as `main.a2`; do not reintroduce per-mode frames (only
  the playlist's height is remembered).
  Playlist and compare crossfade below the shared cover. Toggling artwork
  slides the cover down from the top or back up along the same
  path while the window resizes. The cover and control-bar inset follow
  the window's current height, keeping the transport at a fixed distance
  from the bottom. A screen-clamped resize animates the remaining cover
  travel. Both transitions respect Reduce Motion.
- The cover and visibility toggles live in `WorkspaceView`, above both modes'
  control bars, so entering compare never moves them. While the cover is
  shown, its AppKit hover sensor reveals the toggles and window buttons, with
  a shade behind them over the image. With the cover hidden, the controls stay
  visible, and they stay up while the cover slides in
  (`showsTitlebarControls`). `HoverSensor` matches the pointer whenever its
  tracking area changes, since AppKit reports no entry for a pointer
  already inside. Artwork or Player must stay visible. The toggles share one
  rounded material background and stay visible in the artwork-only layout.
  With Player hidden, hovering over the cover reveals playback controls at
  its bottom in the same material. The overlay uses 32 pt Play/Pause and
  26 pt secondary buttons. Playlist shows Previous, Play/Pause and Next.
  Compare shows Play/Pause and Switch Track. The Playlist toggle controls
  the divider and everything below it in either mode. Hiding it disables
  navigation between modes, including a grouped import opening Compare.
  The View menu offers the same three
  visibility commands. The control bars take their top padding from
  `TakesWindowPolicy.controlBarTopPadding(showsArtwork:)`
  (12 under the cover, 24 under the titlebar). The cover's version comes from
  `CoverVersionRule`: in compare it follows the audible version, and Blind
  Listening Mode immediately shows the Blind Listening artwork. When
  switching between versions with Blind Listening off, the previous cover
  stays up until the next one has loaded (`shownCover`).
- With the cover visible and Reduce Motion off, successful manual playlist
  track changes (Previous/Next) animate after the destination cover resolves.
  Light Catch also animates matching embedded covers. Version covers without
  embedded artwork use the record as a transition endpoint. Playback proceeds
  independently. `TimelineView(.animation)` draws frames within the cover
  during motion and stops at rest. A mid-transition change back to the source
  reverses the effect. Other destinations start from a snapshot of the current
  frame. Carousel retargets its strip of covers and preserves its momentum.
- With no version to show, the cover shows placeholder artwork
  ([docs/placeholder-artwork-spec.md](docs/placeholder-artwork-spec.md)),
  never on a playlist row: with no current track, the empty-state artwork
  (nine designs), and in blind compare, the Blind Listening artwork (three).
  `WorkspaceView.shownCover` retains the resolved cover and derives its
  `ShownCover` kind (`.version`, `.empty`, `.blind`). The empty-state artwork
  is drawn once per launch (`PlaceholderArtwork.emptyStateForThisLaunch`), never the previous
  launch's (`cover.placeholder.emptyState`). The blind artwork is drawn
  each time the cover enters `.blind` (`blindArtwork`), never the previous
  one, and holds while tracks switch. The bitmaps are opaque 2000 px
  JPEGs in `Assets/Assets.xcassets/PlaceholderArtwork`, rendered with
  WebKit from the canvas's artboards (mirrored under their canvas names in
  `scripts/placeholder-artwork/`; the canvas's Final picks page embeds the
  same originals, so the two don't drift) by
  `scripts/make-placeholder-artwork.swift`, offline: it swaps the
  artboards' Google Fonts link for the bundled Inter
  (`scripts/placeholder-artwork/fonts/inter/`) and blocks network requests.
  `CoverPlaceholderView` draws them, and the record, over their own ground
  (`PlaceholderArtwork.ground`).
- Without artwork, the cover and the item rows' thumbnails show a record
  ([docs/a2-record-placeholder-spec.md](docs/a2-record-placeholder-spec.md)):
  bundled bitmaps, a light and a dark variant each, in
  `Assets/Assets.xcassets` (`RecordPlaceholderCover`, a 2000 px JPEG of
  the 360 pt square, ground included; `RecordPlaceholderThumbnail`, a
  68 px PNG with its ground), rendered from the record artboard
  (`scripts/placeholder-artwork/A2-RecordPressing-R4.dc.html`) by
  `scripts/make-placeholder-artwork.swift`, the placeholder artwork's
  pipeline (run it from the repository root after changing the design). Nothing is rendered at runtime: the cover scales
  its one bitmap to the `min(width, height)` square
  (`RecordPlaceholder.coverSquare`) during and after resizes, over a SwiftUI
  `RadialGradient` ground sized to that square whose edge colour fills the
  rest. Every eligible row shares `RecordPlaceholder.thumbnail` through the
  tile's `contentsImage` (`PlaylistThumbnailView.tileImage`: artwork, else
  the record, except the warning state's plain tile); `PlaylistFillView`
  resolves the appearance variant in `updateLayer`, so visible rows swap
  it when the appearance changes.
- Artwork is in-memory only (no disk caches); the readouts carry none. The
  cover loads only the version on display, capped at
  `PlaylistArtworkStore.capacity` decoded images. Playlist item rows show a
  34 pt thumbnail of their key version from a separate bounded cache
  (`thumbnailPixelSize` 68 px, `thumbnailCapacity`, at most
  `maximumConcurrentThumbnailLoads` decodes at once). Decoding sizes come
  from `ArtworkDecodeTarget` (`.cover` 720 px, `.thumbnail` 68 px): Image I/O
  caps the long edge, so a cropped image's long edge grows with its aspect
  ratio until the short edge reaches the target. The cover crops only nearly
  square art (`CoverArtworkLayout.maximumCropAspect`, 1.1) and otherwise
  fits the whole image over a blurred fill of itself; thumbnails always crop
  (extra resolution capped at 4:1). The outline controller
  requests thumbnails only for item rows inside the visible rect
  (`requestVisibleThumbnails`, coalesced per run-loop turn on scroll/resize/
  reload), and each request replaces the queue, so rows scrolled away before
  their turn — and rows AppKit prepares off screen — are never decoded. A
  version whose cover is decoded (or decoding) is scaled from that image
  instead of reading its file again. Finished thumbnails are pushed into the
  visible cell (`onThumbnailLoaded`), never by reloading the table. A key
  version change (a rejection, a reorder) updates the item row's title,
  thumbnail, duration and metadata through the same content path, never a
  table reload.
- Both modes build their control bar from one `ControlBarLayout` (A2 §5):
  the centre group centred with 12 pt gaps; the 30 × 40 pt side buttons each
  centred midway between its window edge and the playlist's Previous · Play
  · Next group (`ControlBarTransportRow`,
  `ControlBarMetrics.sideButtonCenterX`), at the same place in compare even
  though its centre group is narrower; in playlist mode the readout inside
  the 10 pt insets; then the one `ControlBarDivider`. Compare has no readout
  (`ControlBarLayout`'s readout-less init): its bar ends 10 pt under the
  transport row (`ControlBarMetrics.transportRowBottomPadding`), 51 pt
  shorter than the playlist's (79 vs 130 pt with the artwork), and the
  transport row doesn't move between modes. It stretches to any width of
  260 pt or more, with at least 10 pt between each side slot and the window
  edge. Side buttons are plain icons
  (`ControlBarSideButtonStyle`) with no lamp or other indicator: the lit
  glyph is the on state. Their values are
  `TransportAppearance.lightSideButton`/`darkSideButton`
  (`SideButtonAppearance`, tunable in the Appearance Tuner), not the circle
  buttons' secondary fields. The lit glyph is `Theme.sideButtonLitGlyph`
  (#F4F2FF in dark, with three glow layers; the dark off glyph is
  #86868C); the titlebar toggles share that glyph and glow. Repeat's
  glyph names its mode in both modes (`repeat.1` for Repeat One; compare's
  symbols are `ControlBarRepeatSymbol.compare`). Centre buttons are v2.9.0's
  `CircleTransportButtonStyle` (Play 56/22, secondary 40/15). Previous/Next
  are playlist-only. There is one readout frame, v2.9.0's Glass
  (`readoutGlass`); the Teenage Engineering theme and the Retro frame were
  removed, and their stored preferences are simply not read.
- The readout title comes from `ControlBarReadoutTitle.playlist`: the
  playing (or current) version's title tag, else its filename without the
  extension, preserving its capitalization. With no current version, the
  title field shows `READY` in subdued dot-matrix text. Compare shows no
  version title in its control bar or info bar. The active lane indicates the
  audible version, and its artwork appears on the cover when Blind Listening
  Mode is off.
  Long titles scroll (`DotMatrixMarqueeText`). The title field takes
  its width from the line, never from its text (the cells draw in an
  overlay); sized by its cells it could only grow, and a launch-time layout at
  a restored wider frame left the readout wider than the window.
- Compare's info bar (32 pt, between the control bar's divider and the
  ruler, on the well with no line to the ruler) shows `N versions` (`1 version`,
  `CompareInfoBarText`, unchanged when blind) on the left, the elapsed
  time in a 24 pt Glass frame centred in the window
  (`CompareInfoBarRow` gives both sides equal widths), and Done on the
  right. Compare leaves through Done or ⌘[ — both
  `PlaylistCoordinator.backToPlaylist`, which keeps the audible version as
  the current version of the playlist's current track, at the translated
  file time. It is listening state, not a stored choice:
  `PlaylistPlaybackBoundary.capture` writes no key version, so the item row
  may show its key version while the readout and cover show the one
  playing. Zoom's
  on-screen control is in the bottom bar (magnifier − · slider · magnifier
  +, no Fit); ⌘+/⌘−, Zoom to Selection, Zoom to Fit and pinch also zoom.
- Both modes dim their content (control bar, list or lanes, bottom bar)
  while the main window is in the background, with one modifier
  (`windowActivityAppearance`, in `ContentView.swift`); the cover and the
  file-drop highlight stay at full colour. While the window is inactive,
  `InactiveWindowInteractionShield` (one, in `WorkspaceView`) makes a
  click, right-click or other click only activate the window;
  Command-clicks and scrolling pass through to the content.
  Help ▸ Debug ▸ Show Component Names
  tags components in both modes (`componentDebugLabel`); the playlist
  table's rows, being AppKit, use `ComponentDebugBadgeView` via
  `PlaylistRowView.debugLabel`.
- Compare has no track-info column (A2 §8). Below the control bar's divider:
  a 21 pt ruler with a 1 pt bottom border and no top border (v2.9.0's 19 pt
  major and 8 pt minor notches hanging from its bottom, each label's digits
  level with its major notch's top; the grabber may overlap the labels), then lanes edge
  to edge. Every lane has one fixed height (`CompareLaneLayout.laneStep`,
  96 pt: a 95 pt lane and its 1 pt divider); lanes that don't fit scroll, and
  neither the window size nor the version count ever resizes a lane, so
  adding or removing a version never redraws the others. The 14 × 16
  grabber's tip sits on the ruler's bottom edge
  (`CompareLaneLayout.seatBottom`, 22) in an overlay above the section; the
  2 pt line runs through the lanes inside their scroll content. The lanes
  and ruler mask their first point (`TimelineLeadingEdgeMask`), so the 0:00
  marker, guide and notch don't draw a stray line on the window's edge when
  the timeline starts at 0:00.
- Each lane's 21 pt info strip (`LaneStripView`) is its own layer ABOVE the
  lanes' seek/loop gesture surface, with the lane visuals below it. Its
  band (canvas option F, `Theme.laneStripBand`) fills the strip frame's
  full width: white 2.5% in dark (black 3% light), 6% (5.5%) while the
  pointer is anywhere over the strip (a `HoverSensor` across it, reported
  up as `hoveredStripTrackID`), primary 8%/14% on the active lane. The band
  takes no clicks. The badge and offset field sit 8 pt in from each edge.
  The playhead line draws OVER the strips; where it crosses one, a 1.5 pt
  keyline each side (`PlayheadKeyline`, canvas "Over · Outline") repeats
  the strip's surface (window background, well shade, active fill, band,
  loop tint) as solid layers in their own layer view (`PlayheadPart.keylines`),
  moved by the same tween as the line. They rebuild only when
  `PlayheadStripBacking` changes (lane switch, hover, reorder, loop), and
  are left out while lanes are being reordered.
  The loop's edges and resize handles draw over the strips too
  (`LoopOverlayContentView.Layer.edges`, keylines from `LaneStripSurface`);
  its tint and the lane gesture stay beneath (`.selection`). Bottom to top:
  strips, the playhead's keylines, the loop edges' keylines and rods, the
  playhead line, so a keyline cuts through strip text but never through a
  loop edge or the line. Each loop edge's 2 pt rod is centred on its time
  and snapped to whole points (`LoopEdgeGeometry`), as the parked playhead
  line is, so a playhead at either end of the loop covers it exactly. Clicks follow the same order: the line first,
  anywhere in the lanes (`TimelinePlayheadHitPolicy`, 6 pt either side),
  then the loop edges' resize handles, then the strip's controls. The line
  has no SwiftUI hit target, since it moves on Core Animation:
  `PlayheadLayerView.hitTest` claims a left click against the carrier's
  presentation-layer x and passes the drag to the playhead drag handlers.
  The cursor manager (`updateTimelineCursor`, a mouse monitor) sets the
  playhead's hand over the grabber and line, ahead of everything beneath;
  the line moves on Core Animation, so it has no SwiftUI pointer style. The
  loop edges' resize handles set their own (`.pointerStyle(.columnResize)`).
  A playhead drag, or a loop edge drag released outside the lanes, ends by
  running the cursor manager at the release point, so the cursor matches
  what is under the pointer without waiting for it to move.
  The whole strip, all but the offset field, is the drag source for
  reordering and dragging out to Finder; a click there selects the lane.
  `LaneContextMenu` takes right-clicks and Control-clicks anywhere on the lane.
  The offset field takes clicks for editing. Seeking and loop selection
  start on the waveform below the strip. The context menu
  starts with Reject / Clear Rejection for that lane. Don't fold the
  strip into `TrackRowView` or put it under the gesture surface: its controls
  would stop receiving clicks. The
  strip's frame runs 26 pt from the lane's top
  (`CompareLaneLayout.stripFrameHeight`), its contents centred; the
  waveform band starts 5 pt below it, the same inset as below the waveform
  (`waveformVerticalInset`). The offset
  field (`LaneOffsetField`) sizes itself to its number. Typing and arrow-key
  nudges stay in the field editor until Return or focus loss. Escape discards
  the edit. Hovering the field shows an "Offset" label to its left that takes room in
  the row, so a long title truncates rather than running under it. Its hover
  comes from an AppKit tracking area (`HoverSensor`), because SwiftUI hover is
  unreliable over the AppKit text field. Strip titles use
  the version-row rule (`PlaylistRowText.versionName`) and always appear.
  The Metadata tab has Format, Sample Rate, Bitrate, and Track Length settings
  for Compare. Track Length is opt-in. `LaneStripText.format` joins available,
  enabled values with ` • ` for the strip and drag preview. The strip's tooltip
  shows the full title and displayed details when either is truncated. Blind Listening Mode
  shows `Track n`, hides the format, tooltip and offset field, and disables
  Reveal in Finder.
  The full-size drag preview renders the same `TrackRowView` and
  `LaneStripView` at the lane's current width, with a static offset readout
  and the bottom divider. It keeps the pointer's original grab position.
  AppKit draws the complete lane as a single custom image component set
  at pickup. The drag item has a square frame near the grab point for
  Finder's file icon. The drag source leaves the image in place as the
  pointer moves, to avoid cross-fades from reinstating it.
  Neighboring lanes open a gap during reordering. During a lane drag, the
  window places an AppKit receiver for the private reorder type above the
  visible lane list. The gap stays open until `reorderComparisonVersion`
  moves the loaded lanes in place at commit. AppKit animates its existing
  drag item to the accepted slot. At arrival the window holds the image
  over the live lane while it draws. A drop on the source slot is declined
  on release.
  On cancellation the window presents the preview at the release point
  before the drag ends and animates it to the source lane's current position.
  The lane stays hidden until arrival, then draws beneath the preview as
  it fades out. An offscreen return fades at the scroll viewport edge.
  The gap, landing, and return animations respect Reduce Motion.
- A rejected lane (culling §5.4, §9.1) shows the 15 pt grey broken heart
  (`RejectionBadgeView`) in place of its index, a dimmed title and format,
  `LaneHatching` across the whole lane behind its visuals, and the inactive
  waveform colour, active or not; the active tint stays. Blind Listening
  uses the same stripe direction in its masked waveform band. Rejected and
  missing lanes in Blind Listening use only the neutral hatch. Rejecting
  the active lane doesn't switch away from it.
- Compare has no header. Its bottom bar (A2 §7) has Add Version… (⌘O's
  dialog, importing into the captured item), Remove Active Version (File ▸
  Remove Version, Delete), Align (⇧⌘A), Reject (the active lane) and
  zoom. Remove All Versions is ⌘⌫ only. Align shows the quick pass's spinner, tempo analysis's progress
  ring and the two-second outcome flash, and anchors the "Couldn't Align
  Tracks → Analyze Further" popover; in Blind Listening Mode the popover
  lists `Track n`, never file names.
- Both modes build their bottom bar from one `BottomBarLayout` (A2 §7): 30 pt
  including its 1 pt top hairline, 10 pt insets, standard small controls
  (`.controlSize(.small)`). The compare zoom slider contracts from 96 pt
  to fit narrow widths. It sits below the playlist table or the compare lanes and
  shortens their scroll area, never a lane. Every control runs an existing
  command (`OpenFileCommandState`, `PlaylistCommandContext`, the
  controller's align and zoom methods) and follows that command's
  validation (`PlaylistCommandContext`, `CompareBottomBarState`); do not add
  parallel add, remove, organize, align or zoom paths. Remove Active Version
  follows the lane strip's Remove Version: enabled for any active version,
  and removing an item's last version removes the item and returns to the
  playlist.

Performance-architecture invariants (established by the perf effort; breaking
these reintroduces the exact regressions it fixed):

- **Waveform lanes draw synchronously from the peak pyramid every frame**
  (`WaveformLaneView`'s `Canvas` → `LaneWaveformRenderer.waveformPath`, fed by
  `Waveform.reducedLevels`, picking the level nearest ~1 bucket/pixel). Do NOT
  reintroduce async or cached rasterized-image (`NSImage`) waveform rendering —
  that caused blank/stale lanes during zoom and scroll. Off-screen lanes are
  culled via `isRenderable`; waveform data is in-memory only.
- **The readouts do no per-frame work.** Elapsed digits are an isolated
  leaf (`ControlBarElapsedDigits`, in the playlist readout and the compare
  info bar) that re-renders once per displayed second from
  `playingReadoutText`; nothing else in the control bar or the info bar
  reads it or the transport position.
  The LED meter's fill and brighter head, and dark appearance's glow under
  them (pre-blurred images, never live layer shadows), step on discrete
  `CAKeyframeAnimation`s armed per transport anchor event; titles scroll on
  Core Animation only when they overflow. The marquee pauses its layer
  clock when its window resigns key and resumes when it becomes key again.
- **Continuous on-screen motion must use Core Animation, never SwiftUI
  `TimelineView(.animation)` or `withAnimation`** — both burn main-thread CPU
  per frame on macOS. The playhead is CALayer-driven: its grabber and its
  line are two layer views (`PlayheadPart`), each moved by one
  `CABasicAnimation` per transport anchor event; steady playback does zero
  per-frame main-thread work.
- **`PlaybackController` is `@Observable`** (not `ObservableObject`). Live
  transport position is derived from schedule anchors via
  `displayTransportPosition()`; `session.transportPosition` is written only at
  anchor events (play/pause/seek/stop/wrap), never per tick. The visible window
  (`visibleStart`/`visibleSpan`/`laneWindowStart`) lives on the controller and
  is written only on real change (equality-guarded).
- **Keep the track-row / lane-leaf isolation.** `TrackRowView` and
  `LaneStripView` are `Equatable` and must not receive any per-scroll or
  per-zoom value (their `isRejected` and `isMissing` inputs change only on
  a rejection edit or a runtime rebuild) (the bottom bar's zoom slider included: it is its own leaf,
  `CompareZoomControl`, the only bar view that reads `visibleSpan`, and it
  zooms through `setZoomSliderValue`, never `withAnimation`); the
  zoom/scroll-varying lane window flows through `LaneViewportStore` →
  `LaneView` leaves, so scrolling and zooming never
  re-lay-out the lane `VStack`s. Reorder offsets and lifted opacity are applied
  around both (`ReorderPlacement`), never inside them.
- **Loop/repeat wraps are gapless via a pre-queued next iteration**
  (`establishLoopPreQueue` / `handleLoopWrap`, `isLoopPreQueued`): a wrap is
  bookkeeping-only (re-anchor + audibility flip + enqueue the following
  iteration), never a stop/reschedule/play. Any schedule-changing action routes
  through `rescheduleAndStart`, which re-arms the pre-queue. Loop resize while
  playing deliberately does a full reschedule (a one-time interactive cost, not
  per-wrap).

## Test Map

- `PlaylistCoordinatorTests.swift`: traversal, import destinations, organization,
  Undo, missing-file repair/advancement, 100-item/32-version runtime isolation,
  automatic-grouping transactions/cancellation, forced single- and multi-file
  comparison imports, entering compare without
  starting another item, compare opening (and restoring) with missing
  versions as error lanes, consecutive removals preserving the surviving
  comparison runtime, media-player Previous/Next Track, leaving compare
  keeping the audible version current without changing the key, culling
  (Next/Previous/natural advance/Shuffle/Repeat All skipping rejected
  tracks and keeping them out of history, explicit play, Play with no
  current track, rejecting the current track or version without
  interrupting it, Reject targets and title, Undo/Redo of Reject, compare
  switching past rejected lanes and rejecting the active lane in place),
  and workspace/runtime integration.
- `PlaylistRuntimeTests.swift`: runtime replacement, stable IDs, stale imports,
  teardown, preparation failure, and natural-end callbacks.
- `PlaylistWorkspaceStoreTests.swift`: snapshot round trips (rejection flags
  included), recovery protection, schema handling (the schema-1 migration
  moving the stored key version to the front), file references, and
  retained downloads.
- `PlaylistPersistenceControllerTests.swift`: restoration/save gating, failures,
  playback-position opt-in on restore and save, and automatic event-save
  observation rearming.
- `PlaylistWaveformContextTests.swift`: stale waveform rejection across
  activations, finished waveforms kept when the same item re-activates, and
  `WaveformCache` (reuse across stores and items, unfinished and
  stopped-early results left out, the identity following a symlink's
  target, LRU eviction by byte budget).
- `PlaylistWorkspaceTests.swift`: playlist value encoding/validation, stable
  ownership, canonical duplicates, atomic organization operations, the
  key-version rule (first non-rejected, all-rejected fallback, missing key
  stays key), and the rejection flags through reject, move, group, separate
  and coding.
- `PlaylistPlaybackBoundaryTests.swift`: signed position conversion, session
  identity, loop entry, playlist gain isolation, blind-order-safe capture
  (which never stores a key version), and descriptive tags reaching
  comparison tracks.
- `TransportMappingTests.swift`: transport math and range behavior, plus
  loop-wrap anchor math and gapless pre-queue segment mapping.
- `SessionTests.swift`: higher-level state, import behavior, Music/Finder
  selection handling, numeric control stepping, blind listening, the A2 window
  policy (sizes, minimums, artwork-toggle frames, clamping, fitting
  heights and the grow/shrink rules for added and removed tracks, the stored
  playlist height, compare sizing to its lanes on entry, and the debug
  reset frame), missing versions as silent lanes that stay in the switch
  order, compare switching past rejected and missing lanes (`switchTarget`,
  `canSwitchPlayback`, Switch & Repeat degrading to Repeat One, Align's
  `hasMultipleTracks`), the direction and selection of lane hatching, the playlist
  culling visuals (row text styles, the version mark column, the
  thumbnail's dimming and badge, the expanded now-playing split, the
  broken heart's geometry: turns per size, the gap at notch and tip,
  halves that never overlap, the badge ring ending in one point, and the
  Reject button's outline: one heart,
  its crack running from the inner heart's top centre to its point, a
  shorter, blunter point than the filled mark's, the crack narrowing into
  it),
  the beta update preference and Sparkle channel selection,
  persisted window visibility, compact heights, the artwork/player
  invariant, retired control-bar preferences loading as defaults, the
  A2 readout title rule (tag, filename), the compare control bar's height
  and the info bar (its geometry, centring and take-count text), the
  ruler labels' tops level with the major notches, the LED meter's cell count
  (no endcaps), head geometry, unlit opacity and glow, the control bar's side-button placement, the side buttons' appearance defaults, compare's repeat glyph per mode, the cover
  rule (`CoverVersionRule`), resolved-cover ordering, the track change
  animations (matching artwork, reversal timing, Carousel retargeting),
  the A2 playlist row metrics, version names,
  metadata formatting and playlist and compare preferences, the record placeholder (cover-square
  sizing and ground, the thumbnail rule,
  one bitmap per appearance, and the disc, label and lead-in geometry
  measured in the exported cover), the placeholder artwork
  (`PlaceholderArtworkTests`: roles, opaque bitmaps per appearance,
  consecutive picks differing, the per-launch pick recorded, `ShownCover`,
  grounds), the
  thumbnail cache (visible-only queue, concurrency bound, capacity, cover
  reuse, the cover's crop-or-fit rule and decode sizes), the A2 compact compare geometry (ruler and seat, the fixed lane
  height, the waveform band, ruler notches and labels, the playhead's line,
  grabber and keylines; the line taking clicks along its length), the lane strip's text and blind rules, the offset field's
  width, the bottom bars (the playlist summary's count and total, rejected
  tracks left out, both
  bars' enablement, the zoom slider sharing the timeline zoom model, the
  alignment offer's blind names), the settled minimum height, the title
  bar double-click (the setting and the titlebar band), and other
  non-UI logic.
- `StreamingTrackImportTests.swift`: streaming metadata, yt-dlp resolution,
  download/import behavior, checksum parsing, and error handling;
  `YTDLPCancellationTests` drive download cancellation offline (stub
  children for both registration orders and repeated cancels, a stub
  executable for completion, failure and cancelling before launch or
  mid-download).
- `WaveformSourceTests.swift`: waveform generation and the peak pyramid
  (file-anchored pooling vs brute force, pyramid excluded from `Waveform` `==`).
- `AnalysisEngineTests.swift`, `AnalogSourceDSPTests.swift`, and
  `LossyArtifactDSPTests.swift`: the single-file analysis window's DSP.
- `PairAlignmentTests.swift`: sample-accurate pair alignment, residual
  measurement, and relationship classification for the comparative analysis.
  Synthetic signals only — it must not depend on the corpus.
- `ComparativeInferenceTests.swift`: the high-frequency comparison and the
  provenance tiers. Guards the cutoff-scalar defect: two files whose measured
  cutoffs agree but whose spectra diverge must still produce a bandwidth
  finding.
- `LoopingTests.swift`, `TimelineHeaderMarkerTests.swift`, and
  `TrackAlignerTests.swift`: their named subsystems.
- `TrackDropHighlightTests.swift`: drop targeting, Compare's square Finder
  frame, full-lane preview at the grab offset, landing and return after
  scrolling, the playlist outline's
  row-drag autoscroll cap and manual scrolling during a drag, 32-version
  limit alerts for item and version row drops, import command routing,
  row drop resolution (every plan but `.noChange` changes the playlist,
  over every dragged set and proposal; the drops that change nothing), a
  row drag never validating as none, a no-change drop showing nothing,
  declining and keeping the dragged track collapsed, insertion before an
  expanded group's first version, flash timing and cancellation, native
  reorder animation and stacking, empty group removal, Reduce Motion, the window
  drop policy (`WorkspaceDrop`), and row drag items (each file carried once, no
  row subview registered for drags, one image component for the full row and
  stack, and square frames for Finder icons).
- `TrackMetadataMatcherTests.swift` and
  `TrackSimilarityClusteringTests.swift`: title normalization and matching,
  and deterministic grouping. Coordinator integration
  coverage lives in `PlaylistCoordinatorTests.swift`.

## Ongoing Work

- [docs/playlist-upgrade-implementation.md](docs/playlist-upgrade-implementation.md):
  staged playlist feature work, agent ownership, and milestone status. The
  playlist and comparison now share one coordinator/runtime. Automated validation
  passes; blocked manual/external/performance checks are recorded in
  [docs/playlist-upgrade-validation.md](docs/playlist-upgrade-validation.md).
  Read the linked contracts before extending it.

- [docs/culling-spec.md](docs/culling-spec.md): rejecting tracks and
  versions, and the derived key version. Implemented, with the R shortcut
  (§8 question 1) and the summary leaving rejected tracks out (question 2).
  Questions 3–5 (Move to Top, Hide Rejected, Accept flags) and the
  now-playing emphasis in §9.2 are not implemented.
- [docs/performance-plan-status.md](docs/performance-plan-status.md): status
  of the playback/UI performance improvement effort (what's landed, what's
  measured, what's left). Check this before starting new perf work so it
  isn't duplicated or redone.
- [docs/a2-redesign-spec.md](docs/a2-redesign-spec.md): the A2 compact
  cover-column redesign (360 pt window, artwork toggle, glass readout,
  two-line playlist rows, compact compare, bottom bars). All five
  milestones are done: 1 (window shell and artwork), 2 (control bar),
  3 (playlist rows), 4 (compact compare) and 5 (bottom bars). Read it, and
  its §13 decisions, before changing any of them.
  [docs/a2-compare-info-bar-spec.md](docs/a2-compare-info-bar-spec.md)
  (done) replaced compare's readout row with the info bar; it overrides
  §5.2 and §9's back button.
- [docs/comparative-quality-analysis.md](docs/comparative-quality-analysis.md):
  the multi-track "which of these is the better copy?" feature — design,
  milestones, tuning findings, and limitations. Read it before touching
  anything under `Sources/Takes/Analysis/Comparative*` or `PairAlignment.swift`;
  several thresholds there look arbitrary and are not.

## Analysis Invariants

The comparative feature rests on one rule, and breaking it is how it stops
being trustworthy:

- **Fidelity and taste never mix.** `QualityFinding.Dimension.isFidelityBearing`
  decides which differences may influence a ranking (bandwidth, codec
  artifacts, added noise, clipping, provenance) and which are description only
  (loudness, dynamics, tonal balance). Never fold a taste dimension into a
  score, and never rank a pair whose `PairRelationship` says
  `supportsFidelityRanking == false`.
- **Abstention is a real outcome.** `PairRanking` has `equivalent`,
  `undetermined` and `notComparable` for a reason. Do not add a tiebreaker that
  makes the feature always name a winner.
- **Never rank on a derived scalar where the underlying curve is available.**
  Comparative bandwidth differences the two average spectra sub-band by
  sub-band; it does not subtract two `detectedCutoffHz` values, which on dark
  masters report the same number for a gentle rolloff and a hard cliff.
- **A weak measurement must not support a strong conclusion.** Anything keyed
  to `detectedCutoffHz` checks `BandwidthMetrics.confidence` first.
- **Keep the dimensions independent.** `provenanceTier` is about the kind of
  file (lossless / lossy / lossy-in-lossless-clothing), never about encode
  quality — that is what the bandwidth and codec-artifact dimensions measure,
  and ranking on it twice inflates confidence.
- **A metric tuned for single-file judgement is not automatically valid as a
  comparison.** Bitrate and HF-flicker are restricted to same-codec pairs, and
  clipped-run counts need a 4× disparity, because decoding artifacts otherwise
  masquerade as fidelity differences. See the plan's M4–M8 findings.
- **Alignment must stay sample-accurate.** The residual is measured after a
  frequency-domain fractional shift; substituting an interpolation kernel puts
  a floor in the air band, which is where the codec evidence lives.

Verify comparative changes with `scripts/analysis-benchmark.sh
compare-benchmark` (14 pairs, ground truth by construction) alongside the
single-file `scripts/analysis-benchmark.sh` (29 cases). Both need the corpus
generated by `scripts/make-analysis-corpus.sh`.
