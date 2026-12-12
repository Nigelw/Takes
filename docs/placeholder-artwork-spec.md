# Cover placeholder artwork: empty state and Blind Listening

What the cover shows when there is no version to show. The record
([a2-record-placeholder-spec.md](a2-record-placeholder-spec.md)) still marks
a version without embedded artwork; this adds two sets of pictures:

- **Empty state:** no current track, such as on a launch with nothing to
  restore, or after removing the current track or every track.
- **Blind Listening:** compare with Blind Listening Mode on, where the cover
  must not reveal the audible version.

They show only on the cover, never as a playlist thumbnail, so each has a
single 2000 px cover bitmap and no simplified version.

## 1. The designs

The "Final picks" page of the Custom Artwork canvas,
https://claude.ai/artifact/CpGmexUJTpGKghUc5Yb8jP. Each pick there is a thin
artboard that embeds its original from the Explorations page
(`<dc-import>`), so the two can't drift apart. Each original draws its
360 pt cover in dark and light. The originals are mirrored verbatim in
`scripts/placeholder-artwork/` under their canvas file names and are the
source of truth: the bitmaps are renders of them, not redrawings. After
changing one on the canvas, copy it over the mirror and re-run the script.

| Role | Artboard (file) | Case | Image set |
|---|---|---|---|
| Empty | Round 8 · Empty 29d · Turntable after Lights off, exploded blueprint (`R8-Empty-TurntableExploded`) | `emptyTurntableBlueprint` | `PlaceholderEmptyTurntableBlueprint` |
| Empty | Round 8 · Empty 11 · Cassette, the tape, window and screws redrawn (`R8-Empty-Cassette`) | `emptyCassette` | `PlaceholderEmptyCassette` |
| Empty | Round 3 · Empty 6 · Half out (`R3-Empty-HalfOut`) | `emptyHalfOut` | `PlaceholderEmptyHalfOut` |
| Empty | Round 4 · Empty 4 · Inner sleeve, thin paper (`R4-Empty-Sleeve`) | `emptySleeve` | `PlaceholderEmptySleeve` |
| Empty | Round 6 · Empty 21 · MiniDisc, to the patent drawings (`R6-Empty-MiniDisc`) | `emptyMiniDisc` | `PlaceholderEmptyMiniDisc` |
| Empty | Round 6 · Empty 23 · MiniDisc blueprint, to the patent drawings (`R6-Empty-MiniDiscBlueprint`) | `emptyMiniDiscBlueprint` | `PlaceholderEmptyMiniDiscBlueprint` |
| Empty | Round 5 · Empty 24 · Cassette, exploded blueprint (`R5-Empty-CassetteBlueprint`) | `emptyCassetteBlueprint` | `PlaceholderEmptyCassetteBlueprint` |
| Empty | Round 7 · Empty 27f · iPod, Takes in Chicago, redrawn from the 2001 photographs (`R7-Empty-iPodTakesChicago2`) | `emptyIPod` | `PlaceholderEmptyIPod` |
| Empty | Round 7 · Empty 26b · iPod, exploded blueprint, the drive open (`R7-Empty-iPodBlueprintOpen`) | `emptyIPodBlueprint` | `PlaceholderEmptyIPodBlueprint` |
| Blind | Round 8 · Blind 20b · Lights off, the tonearm redrawn (`R8-Blind-LightsOff`) | `blindLightsOff` | `PlaceholderBlindLightsOff` |
| Blind | Round 4 · Blind 21 · Test pressing, redacted (`R4-Blind-TestPressing`) | `blindTestPressing` | `PlaceholderBlindTestPressing` |
| Blind | Round 4 · Blind 1 · Takes stamp (`R4-Blind-WhiteLabel`) | `blindWhiteLabel` | `PlaceholderBlindWhiteLabel` |

## 2. Bitmaps

`scripts/make-placeholder-artwork.swift` lifts each artboard's
`<div class="cover …">` and its stylesheet into a page per appearance,
renders it with WebKit at 2000 × 2000 px (two pixels per point on Retina
through a 1000 pt cover, as tall as a 14-inch MacBook Pro's 982 pt
display), and writes
`Assets/Assets.xcassets/PlaceholderArtwork/<set>.imageset` with a light and
a dark variant. Run it from the repository root after changing an artboard:

```bash
swift scripts/make-placeholder-artwork.swift [artboard …]
```

With artboard names (e.g. `R6-Empty-MiniDisc`), it renders only those.
`--pages DIR` writes the standalone cover pages the script renders, for
opening the same input in another browser.

- Test pressing and Takes stamp draw the same cover in both appearances;
  when the two renders match, the script writes one bitmap for both.
- The covers paint their own ground, so the bitmaps are opaque and ship as
  JPEG at quality 0.9 (about 400 KB each; a PNG is close to 3 MB). The
  script refuses a render with transparent pixels.
- Rendering is offline and reproducible. The artboards link Inter from
  Google Fonts; the script swaps each link for the same faces from
  `scripts/placeholder-artwork/fonts/inter/` (the variable-font subsets
  Google Fonts serves for a multi-weight request, with `OFL.txt`), one
  `@font-face` per subset for each weight the link declares, and blocks
  every http(s) request. Renders with the bundled font are byte-identical
  to renders with Google's. SVG noise uses fixed seeds.
- The record ([a2-record-placeholder-spec.md](a2-record-placeholder-spec.md)
  §5) goes through the same script: its artboard, `A2-RecordPressing-R4`, adds a
  `.thumb` picture beside the cover, and the script's `Output` list gives
  each picture its size, format and image set.
- The canvas shows the artboards in Chromium (the Claude desktop app is
  Electron). Against headless Chrome at the same size, WebKit's renders
  differ by 1–3 levels of 255 on average: anti-aliasing, glyph rasterizing
  and the detail of SVG noise. SVG filters can differ visibly: WebKit
  barely roughens Test pressing's marker strokes (`feDisplacementMap`),
  which Chromium does.

## 3. Display

`ArtworkCoverView` takes a `CoverPlaceholder` for when it has no image:
`.record` or `.artwork(PlaceholderArtwork)`. Every placeholder draws the
same way (`CoverPlaceholderView`): the bitmap scaled to the
`min(width, height)` square over its ground, drawn live and sized to that
square, whose edge colour fills the rest of the cover. Each artwork's ground
is its artboard's `.cover` background (`PlaceholderArtwork.ground`):

- most use the record's ground (`CoverGround.standard`);
- Lights off: radial at (10%, 92%), `#17130F` / `#0E0E10` 45% / `#060607`
  dark, `#2E2824` / `#24242A` 45% / `#18181C` light;
- Test pressing and Takes stamp: flat `#0B0B0D`.

Accessibility labels: "No Track" (empty state), "Artwork Hidden" (Blind
Listening), "No Artwork" (the record).

## 4. Which picture, and when it changes

`WorkspaceView` keeps `shownCover` (`ShownCover`): `.version(id)`, `.empty`
or `.blind`, set from `coverVersion` with the existing rule that a version's
cover waits until its artwork resolves. With no `coverVersion`, blind
compare gives `.blind` and anything else `.empty`.

- **Empty state:** one artwork per launch,
  `PlaceholderArtwork.emptyStateForThisLaunch`, drawn the first time the
  empty state shows. It is never the previous launch's artwork (stored
  under `cover.placeholder.emptyState`) and stays for the whole session.
- **Blind Listening:** a new artwork each time the cover enters `.blind`:
  turning Blind Listening on, or entering compare on an item that has it on.
  It is never the previous blind artwork, and switching tracks or lanes
  doesn't change it.

Both draws use `PlaceholderArtwork.pick(_:after:)`: a uniform choice among
the role's artworks other than the previous one.
