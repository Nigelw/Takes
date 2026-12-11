# Playlist row drags

How dragging playlist rows works, and the AppKit and Finder behaviour it
depends on. The code is in `Sources/Takes/PlaylistRowDrag.swift` (drop
resolution, drag state, the preview and the file layout) and
`PlaylistOutlineView.swift` (the table's data source and delegate callbacks,
`PlaylistNSOutlineView.beginDraggingSession` and `showDropFeedback`, and
`PlaylistRowView`'s drawing). The window's drop target is `WorkspaceDrop` in
`WorkspaceView.swift`.

## What a drag carries

A row drag organizes the playlist inside Takes (reorder tracks, group tracks
into another, move versions between tracks, separate versions into tracks
of their own) and carries files out to Finder or another app.

- AppKit makes one dragging item per dragged row. Each carries the row's
  item or version ID under the private `PlaylistItemDrag` type and, when the
  file is there, its file URL.
- A dragged track also carries its other versions' files, as file-only
  dragging items (`PlaylistOutlineController.extraDraggingItems`), so
  dropping a grouped track in Finder copies every version.
- Each file is carried once (`PlaylistRowDrag.removingDuplicateFiles`). A
  track dragged together with its key version's row would otherwise carry
  that file twice, and AppKit's count badge would count it twice.
- In-app drops read the dragged rows AppKit reports
  (`PlaylistRowDrag.nodes`), never the pasteboard.

## What a drag shows

- The grabbed track or version row is captured at its laid-out width and
  height before it dims. The preview includes the row's selection, artwork,
  labels, controls and marks as displayed at pickup. An unselected row has
  a nearly opaque surface behind those contents. For multiple tracks or
  versions, the stack uses the grouped artwork's translucent edge colors.
  The nearest strip is stronger and the farther strips use the fainter shade.
  Each strip shows 3 pt below and to the left. The deduplicated payload
  determines the stack and badge, and the strips narrow once the stack
  reaches 24 pt.
- The grabbed row leads the drag from the start, including a version that
  shares its file with a selected parent. The row and its backing cards
  travel as one custom image component. The outline leaves the session's
  preview in place when AppKit asks the destination to update its images.
- The preview keeps the pointer's original position within the row. The
  source rows stay in place at 30% (`PlaylistRowView.isDragSource`), with
  unselected text and their hover backgrounds hidden. The selection fill
  fades out at pickup. On cancellation, the window animates the preview from
  the release point toward the row's current position and fades at the viewport
  edge if the row is offscreen. The source rows stay dimmed until the preview
  finishes returning. A visible selected preview fades out over the restored
  row, while the other source rows fade their selection fill back in. The
  selection fade and preview return respect Reduce Motion. Hover stays
  suppressed through the return slide.

### Finder

Finder places its file icons using the dragging items' frames. The
grabbed row uses a square in the artwork column as its dragging frame.
The custom preview extends outside the square and keeps the same grab point.

- Every other file gets an image-less square of the same size in a column
  under the grabbed row's square, 64 pt apart (`RowDragFileLayout`). At
  Finder's default 64 pt icon size, that leaves room for two-line names.
- The grabbed row leads the drag (`draggingLeaderIndex`), so the pointer
  can stay on its title or duration outside the square.

## The count badge

A grouped track's drag carries several dragging items, so AppKit shows a
count badge even for one row. AppKit moves that badge when a destination
refuses the drag or changes the drag's formation, and the pointer starts
over the source row, where a drop changes nothing. Keeping the badge still
takes four rules:

1. **The table never refuses its own rows.**
   `PlaylistRowDrop.resolve` returns a plan for every proposal. A drop that
   would change nothing is `.noChange`: a drop on a dragged row, between
   rows where the order stays the same, of versions on their own track's
   row, or of a drag that mixes tracks and versions. It validates as a move,
   keeps AppKit's proposed target, shows no feedback and is declined on
   release, which makes AppKit slide the preview back.
2. **The window's drop target never refuses them.** `WorkspaceDrop`
   registers the private row and lane types (`DropInfo` sees only registered
   types), validates those drags as a move, which shows the plain pointer,
   and declines them on release instead of importing their file URLs.
3. **No view inside a row is a drop target.** `NSImageView` registers for
   image and file drags even when it isn't editable, so one over the artwork
   took row drags from the table and refused them. Row glyphs are
   `PlaylistGlyphView`, which unregisters them.
4. **The formation stays `.none`.** It is set on the session when the drag
   begins and on every `validateDrop`, since the table otherwise switches
   it over a valid drop.

Any new view in the main window that registers for file URLs (an image
view, an editable text field, a text view, a web view) becomes a destination
that refuses row drags and brings the badge movement back.

## Drop feedback

`PlaylistNSOutlineView.showDropFeedback` shows one of three states:

- **Hidden**, for `.noChange`: AppKit's feedback style is `.none` and there
  is no insertion line.
- **On a row**, for grouping into a track or moving versions onto it: the
  style is `.regular`. `PlaylistRowView` draws a purple ring and tinted
  fill for both groups and single tracks.
- **Insertion**, between rows: the style is `.none` and the table draws its
  own line (`PlaylistDropInsertionLine`), starting at the selection inset
  between tracks and with its circle centred in the mark column between
  versions. A version insertion also highlights its parent with the
  same purple ring and fill. The bottom edge of an expanded parent row
  inserts before its first version. The gap after its last version still accepts track reordering.

After AppKit's hover delay, a collapsed target track pauses for another
650 ms, then flashes the selection color twice over the purple fill
during a 320 ms pulse before opening. The ring stays visible. Leaving the
target or releasing the drag before the second flash finishes cancels the
pending expansion. A dragged track that starts collapsed stays collapsed
(`outlineView(_:shouldExpandItem:)`).

Drops that reorder siblings use the same native row animation as Move
Up/Down. The dragged rows and their visible children pass above the
surrounding rows. Undo and Redo use the same animation and keep those rows
in front. The animation respects Reduce Motion. Drops that change group
membership refresh the outline directly.

## Behaviour Apple doesn't document

This design relies on the following, observed on macOS 15:

- AppKit draws image components that fall outside their dragging item's
  frame.
- Component frames are measured from the item's bottom-left corner, even in
  a flipped view.
- A view-based table changes the drag's formation over a valid drop.
- AppKit moves the count badge over a destination that refuses the drag.
- Finder scales its file icons' places from the dragging items' frames.

A macOS or Finder update can change any of them.

## Autoscroll

AppKit chooses the scroll zone and direction. `PlaylistRowDragScroll`
eases the speed as the pointer moves toward the viewport edge and caps the
step by elapsed time. Trackpad and wheel scrolling bypass the cap.
The playlist's 5 pt end padding is part of the scrollable document, so
the viewport has zero content insets.

## Checking by hand

Unit tests cover drop resolution, validation and the preview's geometry, but
they can't drive AppKit's drag loop. After changing drag code, check:

- Drag an item and a version row from their titles and durations. Check that
  each preview keeps its source width, height, and contents. Drag multiple
  selected tracks, then multiple selected versions, and check that both
  previews show the stack. Select an expanded group and both versions,
  then grab its first version. Check that the two-card preview stays
  under the pointer and matches the badge.
- Drag a grouped track over its own row, then just above and below it. The
  badge doesn't move, nothing highlights, and releasing slides the preview
  back. On a selected source, the selection fill fades out on pickup. The row
  stays dimmed until the preview lands, then the preview fades into the live
  selection without a flash.
- Rest over the dragged track's row for two seconds while it is collapsed.
  It stays collapsed.
- Rest over another collapsed group. Its highlight flashes twice before
  the versions appear. Move to the lower edge of the parent row and check that
  the insertion line sits directly under it and the parent stays highlighted.
- Scroll with a row drag until the source goes offscreen, then cancel. Check
  that hover stays off while scrolling and the preview travels from the
  release point toward the source and fades at the viewport edge.
- Drop a track between tracks or a version between siblings. Check that
  the dragged rows pass above other rows.
- Drag two versions over their own track's row. The badge doesn't move.
- Drag over other rows' artwork, then over the cover, the control bar and
  the bottom bar. The badge stays put, and the pointer stays plain outside
  the list. Check the preview stays steady while crossing the outline and
  window boundaries.
- Drag a grouped track to a Finder window and rest there. The file icons
  form one column, with their names readable.
