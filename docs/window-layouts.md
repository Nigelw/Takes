# Window layouts

The main window has two layouts, Showcase and Compact, shared by playlist and
compare. The design is the *Modular Rendered* page of the canvas
<https://claude.ai/artifact/ACWY27QaC8aWg8JT47VSDH>. The boards are dark-only
HTML approximations; where they disagree with this document, this document
wins. Moving Compact's buttons to the titlebar comes from its *Compact, F1
on one line* boards; the rest of that header doesn't.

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

- **Titlebar:** Shuffle or Blind, and Repeat are a pair of titlebar keys (below)
  at the right end, 10 pt from the cover, with 14 pt glyphs in 28 × 22 pt keys.
  They belong to the titlebar, so hiding Controls leaves them.
- **First row:** the title (13 pt bold) over the artist (12 pt), then the mini
  buttons. A title that doesn't fit scrolls, with a fade at its right edge.
- **Second row:** the elapsed time (11 pt), then a 3 pt progress line or the
  minimap across the rest of the width.
- Below 200 pt of width beside the cover, Previous is dropped so the title
  keeps some room.
- Below 175 pt (a 291 pt window with the cover) the titlebar has no room beside
  the layout button, so Shuffle or Blind, and Repeat are hidden. The menus still
  have them.
- Blind Listening Mode shows `Track n`. It shows the artist only when every
  version has the same one, so a differing tag can't reveal the version.
- With Controls hidden, hovering the cover shows Play.

## Minimap

Compare's strip shows the whole timeline: the loop, the playhead, and a box
around the range the lanes show. Zoomed to fit there is no box.

- A click seeks, including on the box.
- Dragging the box scrolls the lanes. Dragging anywhere else seeks.
- The box is at least 6 pt wide.
- The playhead runs on Core Animation between transport anchor events.
  Scrolling and zooming update only the strip.

## Titlebar keys

The layout button and Compact's Shuffle or Blind, and Repeat are pairs of
low-relief keys (`TitlebarKeys`). The design is the canvas's *S5b, tuned* board,
with its paler light mode.

- **Raised:** at rest, or a mode that is off. The glyph is the colour of
  Previous and Next's (`Theme.transportGlyph`), so only a disabled one (35%)
  looks disabled.
- **Pressed:** a well, while the key is held or its menu is open. It doesn't
  glow: a glow always means a mode is on.
- **Lit:** a mode that is on. In dark, a dark well with the side buttons'
  near-white glyph and purple glow. In light, a pale lavender well,
  brightest at the centre, with a purple glyph and glow.
- Two lit keys share one well with a faint line between the glyphs. Two wells
  side by side would each draw an edge there.
- Keys ease between states as the playback buttons do
  (`TransportButtonMotion.press`), and the glyph sinks 0.75 pt while pressed.
  Every face stays in the view tree and fades; swapping them would jump.
- The menu key doesn't ease. SwiftUI's frame clock stops while a menu is open,
  so it would hang and then jump. It comes up when the menu starts to fade,
  read from the menu window's opacity: `popUp` returns, and the menu's delegate
  hears of it, only 0.25 s later.
- Over Showcase's cover the keys are frosted, on the playback controls' glass.

## Layout button and visibility

The button sits beside the window buttons in both layouts. The left segment
switches layout and shows the layout it switches to. The right segment opens a
menu of what to show, with the View menu's shortcuts. Over Showcase's cover it
fades in on hover with the window buttons (0.12 s); elsewhere it always shows.
Over the cover its glass is light or dark with the app's appearance. In full
screen it moves to the left edge, and the window buttons come and go with the
system's titlebar instead of the hover.

| Item | Shortcut | Showcase | Compact |
| --- | --- | --- | --- |
| Artwork | ⌥⌘A | Needs Controls | Needs Controls |
| Controls | ⌥⌘P | The whole bar; needs Artwork | The playback buttons; needs Artwork |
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
5. Check light and dark appearance, over a light and a dark cover, with
   Shuffle and Repeat off, one on, and both on.
6. Press and drag on both halves of the layout button, and on Compact's
   Shuffle, Blind and Repeat. The window should stay put.
7. In Compact with the cover, narrow the window to 260 pt and widen it again:
   Shuffle or Blind, and Repeat hide and come back.
8. Click the menu half without moving the pointer: the menu opens below the
   button and nothing is chosen.
   Choose an item, or click elsewhere: the menu half comes up as the menu goes.
9. Press and hold the other titlebar buttons, then let go: they ease down and
   back up.
   Turning on the second of Shuffle and Repeat joins the wells without a flash.
10. Click another app's window: the layout button dims with the other controls.
