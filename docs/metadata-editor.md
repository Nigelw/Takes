# MP3 and M4A metadata editor

This specification describes planned behaviour. Implementation and compatibility testing
are pending.

Edit one track or a batch of MP3 and M4A files in Takes. Save changes to the originals so
other players can read them, while preserving audio and untouched metadata.

The [detailed implementation plan](metadata-editor-implementation.md) covers seven phases
with dependencies and acceptance checks. First verify that TagLib preserves untouched
data and Bento4 removes all four purchaser fields on disposable copies. Then build the
save workflow, editor, batch tools and privacy controls before release testing.

## In scope

### Window and navigation

- Open a dedicated, resizable metadata window with tabs and Previous and Next controls
  for single-file editing. Keep playback controls accessible.

- Previous and Next retain edits in memory for each file. Revisiting a track shows its
  draft. Save applies all pending changes together. On close or quit, offer Save, Discard
  or Cancel if edits remain.

- Opening a parent row makes Previous and Next visit key versions in playlist order.
  Opening a version row limits navigation to versions of that item.

### Files and fields

- Support MP3 and M4A (AAC and Apple Lossless). Exclude files with the `.mp4` extension.

- Save metadata changes directly to the original file so other apps can read them.

- Edit title, artist, album, album artist, genre, year, track and disc numbers, composer
  and comments.

- Edit BPM, grouping, sort fields, copyright and ISRC.

- Create, rename, edit and remove custom text fields in a field and value table. Takes
  handles the MP3 and M4A identifiers.

- Edit plain text lyrics. Preserve existing synchronised lyrics unchanged, including when
  replacing or clearing plain text lyrics.

### Selection and batch saves

- Edit one file or a batch of selected files. Apply only the fields the user changes.

- Automatically skip files that cannot be updated safely and continue saving the rest
  without prompting. Afterwards, report how many files were saved and list each skipped
  or failed file with the reason.

- A parent row always targets its key version, even when another version is playing.
  Takes uses the first non-rejected version, or the first version if all are rejected.
  Select individual version rows to edit those files directly.

### Artwork

- View, drag in, paste, replace, remove, export and reorder multiple embedded images.
  Preserve image quality and resolution unless the user requests conversion.

- Support front, back and booklet labels in
  [MP3 ID3 tags](https://mutagen.readthedocs.io/en/latest/api/id3_frames.html#mutagen.id3.PictureType).
  [M4A artwork](https://mutagen.readthedocs.io/en/latest/api/mp4.html#mutagen.mp4.MP4Cover)
  stores a list of images without those roles.

- When applying artwork in a batch, offer exactly two options. **Set as only artwork**
  (default) replaces every existing image in each targeted file. **Add to existing
  artwork** keeps all existing images and adds the new artwork. Leave images untouched
  when editing other fields.

### Metadata engine

- Integrate TagLib directly from the outset through a small Objective-C++ adapter behind
  the native SwiftUI editor.

Use a direct adapter to control format-specific save options. SwiftTagger defaults to
ID3v2.4 and its M4A multiple-image support was unconfirmed. TagLibSwift would introduce
Swift/C++ interoperability and still require lower-level calls for save options.

## Proposed approach

### Editor behaviour

Show mixed values for fields that differ. Count each selected file once and show the file
list before saving.

Before saving batch artwork, show how many existing images the selected action will
remove across the targeted files.

Follow the Analysis window pattern. Open Edit Metadata from the playlist context menu or
⌘I. Keep the target files fixed when the playlist selection changes. Organise fields
under Details, Artwork, Lyrics, Sorting, Additional and Privacy.

Keep drafts by version ID and verify the original file identity and revision before
saving. Locate can replace the file under the same ID. Skip changed targets, report them
and keep their drafts for review.

### File writing and playback

Keep the lightweight import reader. Load extended metadata on demand through a Swift
service. The Objective-C++ adapter should expose only the values and operations Takes
needs. Keep draft state and file replacement in Swift.

Write to a temporary sibling file and verify it independently before replacing the
original. Refresh the file bookmark and cached metadata. Reload affected playback through
the existing coordinator while retaining position and comparison settings. Leave inactive
versions unloaded. Clear only successful drafts.

### Why direct TagLib

[TagLib’s MP3 save API](https://github.com/taglib/taglib/blob/master/taglib/mpeg/mpegfile.h#L181-L212)
lets Takes choose the ID3 version and control tag stripping and duplication. The direct
adapter adds build and maintenance work. Pin the dependency, review distribution
requirements and verify that the existing Xcode archive and signing process produces a
self-contained app. No writer has been tested in Takes yet.

### Licence and distribution

**Statically link TagLib under GPLv3.** Apply
[LGPL 2.1 section 3](https://opensource.org/license/lgpl-2-1) to the copy included in
Takes. Update all applicable LGPL notices as specified. Conversion is irreversible for
that copy.

Before release, verify the pinned source and bundled dependency licences, preserve
credits and applicable licence texts, and confirm the signed app runs without a separate
TagLib installation. Provide matching source, including the converted library and build
scripts, alongside each DMG or give clear download directions next to it under
[GPLv3 section 6(d)](https://opensource.org/license/gpl-3-0). These release checks are
pending.

### Compatibility trial

Change only the title on disposable MP3 (ID3v2.3 and 2.4) and M4A (AAC and ALAC) copies.
Independently compare encoded audio, original tag version, all pictures and their order,
timed lyrics, custom fields and unrelated data. Then exercise each requested edit,
including artwork replacement and append. Reject silent data loss.

## iTunes purchase information

Show purchaser information in the metadata editor. Offer a privacy badge alongside
Artist, Album, Format, Sample Rate and Bitrate in Settings → Metadata → Playlist
Metadata.

**Remove Purchase Information** is one action. For each targeted M4A file, remove every
occurrence of all four known purchaser fields that are present. No individual field
selection is needed. Preserve unrelated metadata and audio. Files with no matches need no
privacy changes.

Removal stays pending through navigation. Only Save applies it to the original alongside
other pending edits. Discard leaves the original unchanged.

### Findings from Scrubber v3

AtomicParsley reads metadata. Bento4 mp4edit performs every removal. Target apID (account
email), ownr (owner name, both standard and com.apple.iTunes freeform), purd (purchase
date) and pinf (purchase information nested inside the AAC sample entry). Preserve
unrelated tags including store and catalogue IDs, Sound Check and gapless playback data.

Inspect `moov/udta/meta/ilst` for `apID`, `purd`, `ownr` and freeform `----` entries with
namespace `com.apple.iTunes` and name `ownr`. Check
`moov/trak/mdia/minf/stbl/stsd/mp4a/pinf` across audio tracks. Preserve `iTunNORM`,
`iTunSMPB` and unrelated freeform entries. The action addresses these known fields only.
It cannot guarantee anonymity.

### Proposed privacy implementation

Test
[Bento4’s atom API](https://github.com/axiomatic-systems/Bento4/blob/master/Source/C%2B%2B/Core/Ap4Atom.h)
for both inspection and removal through the Objective-C++ adapter. Keep TagLib for
ordinary edits. Avoid shipping AtomicParsley if detection matches the script. Do not log
personal values.
Test both owner forms together, repeated fields, multiple tracks and files without
matches. Verify the temporary output for removal of every target and preservation of
audio and unrelated fields before replacing the original. Report no matches separately
from scan failures.

Show Removal pending with an Undo action in the Privacy tab. Stage ordinary edits and
removal together per file. If verification fails, leave that original untouched, retain
its draft, continue the batch and report the failure.

### Licence compatibility

The
[AtomicParsley source](https://github.com/wez/atomicparsley/blob/20240608.083822.1ed9031/src/main.cpp#L4-L11)
and
[Bento4 mp4edit source](https://github.com/axiomatic-systems/Bento4/blob/v1.6.0-641/Source/C%2B%2B/Apps/Mp4Edit/Mp4Edit.cpp#L9-L22)
reviewed during planning permit GPLv3 use. Check the exact components and dependencies
before distribution. Retain notices, licence texts, matching source and build scripts.

### Playlist privacy badge

Follow the existing playlist metadata rules. A parent row shows the badge only when the
field is enabled and the key version contains purchaser information. Changing the key
updates the badge. Playing a different version does not. Never display personal values in
the playlist.

**Privacy Badge is off by default.** Keep detection and removal available in the Privacy
tab regardless of this setting.

For background scanning, the proposal is to inspect files on demand in the Privacy tab.
Only run background M4A scans when the badge is enabled. Cache detection status by file
revision without loading playback sessions. Refresh after verified removal.
