# Metadata editor implementation plan

Read the [feature specification](metadata-editor.md) for scope and licensing. Check each
task after verification and record the evidence for each phase before moving on.

Each phase ends with a check that can stop unsafe writes. All tasks below are planned.
Use disposable fixtures with fictional purchase details. Keep private files out of the
repository, logs and screenshots.

## 1. Prove the file operations

- [ ] Pin TagLib and build a static library behind an Objective-C++ adapter. Apply the
      licence decision in the brief. Expose Swift values and errors only. Catch C++
      exceptions at the boundary. Keep the existing import reader and audio engine
      unchanged.

- [ ] Create MP3 fixtures with ID3v2.3, v2.4, mixed ID3v1/v2 and no tags. Include AAC and
      Apple Lossless M4A. Cover multiple pictures, sort fields, Unicode, custom text,
      timed lyrics, unknown tags and duplicate entries. Record original audio packet
      hashes and an independent inventory of tags and artwork.

- [ ] Change only the title. Explicitly control MP3 tag version, duplication and
      stripping. Read the result using an independent parser. Compare encoded audio
      packets, duration, tag versions, image bytes and order, and all untouched values.
      Test a second save for unintended drift.

- [ ] In parallel, test Bento4 against synthetic M4A files with each purchaser field,
      both owner forms together, duplicates, multiple tracks and no matches. Compare
      detections with Scrubber v3’s intended targets. Verify unrelated freeform entries
      survive. Use AtomicParsley only as a reference during evaluation.

**Pass when** both formats survive the title edit and the privacy trial removes all known
targets without collateral changes. Document unsupported cases. If a library loses data,
isolate the failing operation and block it for affected files. Resolve gaps in agreed
features before release. Decide whether Bento4 alone covers privacy before packaging it.

## 2. Build the metadata service

- [ ] Depends on phase 1 for each writer. Add a Swift service for inspection, preparing
      changes, verifying a staged file and committing it. Perform file work off the main
      actor with bounded concurrency. Load extended tags only for editor targets.

- [ ] Map both formats to the agreed fields. Preserve missing values, track and disc
      totals, multi-value data and custom namespaces. Distinguish unchanged, set and
      clear. Treat mixed as a display state. Detect custom field collisions before
      renaming. Keep raw structures available to the adapter so writing a single field
      never rebuilds the file from visible fields alone.

**Pass when** each field can be set, replaced and cleared on supported fixtures without
changing unrelated tags. Clearing plain lyrics leaves timed lyrics intact. A no-op
produces no write. Unsupported mappings return a specific error.

## 3. Save and refresh one file safely

- [ ] Depends on phase 2. Capture the version ID, resolved file identity and revision.
      Coordinate access, check write permissions and stage a unique copy beside the
      original. Apply ordinary edits first and purchaser removal last. Verify the final
      copy, then recheck the source before atomic replacement. Preserve applicable file
      permissions and extended attributes. Clean up temporary files on failure.

- [ ] Update PlaylistCoordinator and PlaylistWorkspaceStore by stable version ID. Renew
      bookmarks and cached metadata, invalidate artwork and privacy status, and preserve
      item membership and Undo history. Do not let workspace Undo restore stale file
      references. If replacement succeeds but refresh fails, report that distinction and
      retry refresh without writing again.

- [ ] For an affected active session, use replaceRuntimeSession(_:context:) and the
      existing playback boundary. Preserve the current version, file position, play or
      pause state, loop, gain and offsets. Leave inactive versions unloaded. Never
      reactivate a session the user has since left.

**Pass when** read-only, missing, externally edited, relocated, malformed, truncated,
out-of-space and failed verification cases leave the source intact. Test save during
Playlist and Compare playback, paused playback, navigation, Undo and relaunch. Confirm no
duplicate imports or extra audio engines.

## 4. Deliver the single-file editor

- [ ] Depends on phase 3. Open one resizable window from the playlist menu and ⌘I. Start
      with a title edit from selection through verified save and playlist refresh. Then
      add Details, Sorting, Lyrics and Additional. Keep text editing and shortcuts
      focus-safe.

- [ ] Build MetadataEditorSession around a fixed navigation list and drafts by version
      ID. Resolve parent rows to key versions and child rows to siblings. Never redirect
      pending edits when playback, rejection, order or selection changes. Revalidate
      targets after Locate. Offer Save, Discard and Cancel before losing drafts on close,
      retarget or quit. Coordinate quit with workspace flushing in TakesApp.

**Pass when** navigating A → B → A restores each draft without disk writes. Save commits
all pending files. Discard leaves files unchanged. Cancel keeps the window and drafts.
Test a non-key playing version and an all-rejected item.

## 5. Add batches and artwork

- [ ] Depends on phase 4. Deduplicate overlapping parent and child selections by file
      identity. Show affected files and mixed values. Apply only changed fields. Continue
      after skips and failures. Report counts and per-file reasons, keeping unsuccessful
      drafts available for retry.

- [ ] Add Artwork with drag, paste, replace, export, delete and reorder. Preserve
      original bytes where possible and support MP3 picture roles. Offer exactly Set as
      only artwork (default) and Add to existing artwork for batch changes. Preview how
      many images will be removed.

**Pass when** a mixed MP3/M4A album edit preserves unique titles and track numbers. Test
both artwork actions with zero, one and several existing pictures. An unavailable file
stays untouched. Retrying failures does not append artwork twice to successful files.

## 6. Add privacy controls and playlist status

- [ ] Depends on the privacy trial and phases 3–5. Add the Privacy tab for eligible M4A
      files. Stage one reversible action for apID, purd, both ownr representations and
      nested pinf. Verify the combined output before committing any changes for that
      file. Distinguish no matches, scan failure, removal pending and verified removal.

- [ ] Add Privacy Badge to TrackMetadataField.playlistFields and Settings → Metadata →
      Playlist Metadata. Leave the default set unchanged. With the badge off, scan only
      on demand in the editor. When enabled, prioritise visible key versions and cache
      status by revision. Discard stale scan results. PlaylistOutlineView should read
      cached status without file I/O during drawing.

**Pass when** disabling or resetting the setting stops background scans. A non-key match
never marks the parent. Changing the key updates the badge. Playing a sibling does not.
Undoing pending removal leaves the file unchanged. A combined artwork and privacy save
preserves audio, store IDs, Sound Check and gapless data. No purchaser values appear in
logs.

## 7. Verify the release

- [ ] Run the full Takes test suite with fresh DerivedData under /private/tmp following
      AGENTS.md. Use a separate Debug build for manual checks. Extend coordinator,
      runtime, workspace store and persistence suites. Test old snapshots and failed
      recovery. Check keyboard focus, large selections, scrolling and playback with
      scanning on and off.

- [ ] Verify a Release archive on a Mac without Homebrew dependencies. Check linked
      libraries, signing and launch. Review the pinned licences, notices, source bundle
      and reproducible build instructions against the distributed binaries. Update
      feature and release documentation. Keep publishing separate from implementation.

**Ready when** every agreed operation passes its fixture and UI checks, no original is
replaced after a failed verification, and the app runs without separately installed
metadata tools. Record any unresolved compatibility limits before release.
