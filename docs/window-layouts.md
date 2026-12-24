# Window layouts

The main window has two layouts, Showcase and Compact, shared by playlist and
compare. The design is the *Modular Rendered* page of the canvas
<https://claude.ai/artifact/ACWY27QaC8aWg8JT47VSDH>. The boards are dark-only
HTML approximations; where they disagree with this document, this document
wins.

## Showcase

The A2 arrangement: the full-width cover, the transport row, and the glass
readout. The control bar is the same height in both modes, so the content
below doesn't move when switching between them.

- **Readout, 44 pt:** the title on its own line (13 pt dot-matrix), and 5 pt
  below it a 12 pt line with the elapsed time (10 pt digits) beside the
  progress meter, or compare's minimap. Margins are 7 pt.
- In compare the title is the audible version's, or `Track n` in Blind
  Listening Mode.
- Shuffle or Blind, and Repeat sit midway between the window edge and the
  playlist's Previous · Play · Next group, and never more than 50 pt from the
  group, their distance in a 360 pt window.
- Heights with the divider: 133 pt under the cover and 145 pt under the
  titlebar.

## Compact

One 96 pt header with the cover flush in its top-right corner, 96 pt square,
then the divider.

- **First row:** the title (13 pt bold) over the artist (12 pt), then the mini
  buttons. A title that doesn't fit scrolls, with a fade at its right edge.
- **Second row:** the elapsed time (11 pt), a 3 pt progress line or the
  minimap, then Shuffle or Blind, and Repeat (16 pt glyphs).
- Below 200 pt of width beside the cover, Previous is dropped so the title
  keeps some room.
- Blind Listening Mode shows `Track n`. It shows the artist only when every
  version has the same one, so a differing tag can't reveal the version.
- With the buttons hidden, hovering the cover shows Play.

## Minimap

Compare's strip shows the whole timeline: the loop, the playhead, and a box
around the range the lanes show. Zoomed to fit there is no box.

- A click seeks, including on the box.
- Dragging the box scrolls the lanes. Dragging anywhere else seeks.
- The box is at least 6 pt wide.
- The playhead runs on Core Animation between transport anchor events.
  Scrolling and zooming update only the strip.

## Layout button and visibility

The button sits beside the window buttons in both layouts. The left segment
switches layout and shows the layout it switches to. The right segment opens a
menu of what to show, with the View menu's shortcuts. Over Showcase's cover it
fades in on hover with the window buttons (0.12 s); elsewhere it always shows.
Over the cover it has the same glass as the playback controls there, light or
dark with the app's appearance. In full screen it moves to the left edge, and
the window buttons come and go with the system's titlebar instead of the hover.

| Item | Shortcut | Showcase | Compact |
| --- | --- | --- | --- |
| Artwork | ⌥⌘A | Needs Controls | Needs Controls |
| Controls | ⌥⌘P | The whole bar; needs Artwork | The buttons; needs Artwork |
| Playlist | ⌥⌘L | Any time | Any time |

"Needs" means the item can't be toggled while the other one is hidden, so
the artwork or the controls always stay on screen. `WorkspaceVisibility` holds
these rules. Playlist keeps its name in compare, where it is the waveforms.
Switching layout keeps what is shown and hidden.

## Window size

- Switching layout changes the window by what the cover and bar gain or lose.
  The space below the divider and the top edge stay the same, unless the
  window would run off the bottom of the screen.
- The cover, the bar and the crossfade follow the window's height
  (`LayoutMorph`). In full screen they animate in place. A hidden cover stays
  outside the window throughout.
- Compact's header never changes height, so hiding its parts doesn't resize
  the window.
- The least room below the divider is 176 pt: compare's info bar (28), the
  ruler (22), one lane (96) and the bottom bar (30). The minimum heights are
  569 pt for Showcase at 260 pt wide, 321 pt without the cover, and 273 pt for
  Compact.
- The playlist's remembered height is stored as Showcase's without the cover,
  so it carries over between layouts.

## Compare's info bar

28 pt, on the ruler's background with no line between them: a grey Playlist
button that goes back, and the version count at the right.

## Manual checks

1. Switch layouts with the button and from the View menu, in both modes,
   while playing. The cover should move without flashing and the playlist or
   lanes keep their height.
2. Switch near the bottom of the screen and in full screen.
   Enter and leave full screen with ⌃⌘F, and move the pointer to the top of
   the screen: the window buttons should show.
3. Zoom compare, drag the minimap's box, and check that the lanes follow and
   the playhead keeps moving.
4. Toggle every menu item in both layouts, at 260 pt and at a wide width.
5. Check light and dark appearance, over a light and a dark cover.
6. Press and drag on both halves of the layout button. The window should stay
   put.
