# Playlist row drags

How dragging playlist rows works, and the AppKit and Finder behaviour it
depends on. The code is in `Sources/Takes/PlaylistRowDrag.swift` (drop
resolution, drag state, the card and the file layout) and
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

- One card for the grabbed row (`PlaylistDragCard`): the item row's
  thumbnail, title and metadata, without the chevron or duration, at most
  240 pt wide. Track and version rows make the same card. With more rows
  dragged, up to two cards stack below and right of it (`CardStack`, the
  grouped thumbnail's rule). The other rows' items carry no image.
- The card is drawn in Core Graphics, because a view snapshot misses the
  thumbnail's layer content and Core Image filter. It shares the row
  thumbnail's geometry, colours, badge cutout and greyscale filter
  (`PlaylistThumbnailView.desaturationFilter`).
- A version's own artwork may not be decoded yet (rows load key versions
  only). The drag requests it ahead of the visible rows and redraws the card
  when it arrives (`refreshDragCard`).
- The dragged rows stay in place at 30% (`PlaylistRowView.isDragSource`),
  with no selection or hover background and unselected text.

### Finder

Finder draws a file icon in place of each dragging item's image when the
pointer rests over it, placing each icon by scaling from its item's frame.
To keep those icons readable:

- The card is three image components: the card itself
  (`PlaylistDragCard.cardComponentKey`), the thumbnail square as `.icon`, and
  the text as `.label`. As one image, the whole card was the icon and
  Finder's file icon was cropped to the card's shape.
- The card's dragging frame is the thumbnail square alone; the card and
  label hang outside it. A card-sized frame put the card's file icon out of
  line with the others.
- Every other file gets an image-less square of the same size in a column
  under the card, 64 pt apart (`RowDragFileLayout`, laid out by
  `PlaylistRowDrag.layOut`). At Finder's default 64 pt icons, that leaves
  room for two-line names. Without it, the icons piled up, left gaps or
  strayed from the column.
- The card is the session's `draggingLeaderIndex`, since the pointer may
  be over its title rather than its frame.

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
   release, which makes AppKit slide the card back.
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
  style is `.regular`, and `PlaylistRowView` draws the same ring around a
  group’s selection fill or a single track’s tinted fill. The row draws
  this feedback only while the style isn't `.none`.
- **Insertion**, between rows: the style is `.none` and the table draws its
  own line (`PlaylistDropInsertionLine`), starting at the selection inset
  between tracks and with its circle centred in the mark column between
  versions. The bottom edge of an expanded parent row inserts before its
  first version. The gap after its last version still accepts track reordering.

After AppKit's hover delay, a collapsed target track pauses for another
650 ms, then blinks its selection fill off and back on twice over 320 ms
before opening. The ring stays visible through both blinks. Leaving the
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

## Checking by hand

Unit tests cover drop resolution, validation and the card's geometry, but
they can't drive AppKit's drag loop. After changing drag code, check:

- Drag a grouped track over its own row, then just above and below it. The
  badge doesn't move, nothing highlights, and releasing slides the card
  back.
- Rest over the dragged track's row for two seconds while it is collapsed.
  It stays collapsed.
- Rest over another collapsed group. Its highlight flashes twice before
  the versions appear. Move to the lower edge of the parent row and check that
  the insertion line sits directly under it.
- Drop a track between tracks or a version between siblings. Check that
  the dragged rows pass above other rows.
- Drag two versions over their own track's row. The badge doesn't move.
- Drag over other rows' artwork, then over the cover, the control bar and
  the bottom bar. The badge stays put, and the pointer stays plain outside
  the list.
- Drag a grouped track to a Finder window and rest there. The file icons
  form one column, with their names readable.
