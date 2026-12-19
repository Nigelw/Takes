# Rejected File Move Review

Code review of the "Move rejected files" setting, read at `main` d703e62. The
feature was added in c977e29. The review is from reading the code only:
nothing was built, run, or tested. Line numbers refer to d703e62.

The core is `Sources/Takes/RejectedFileMove.swift`, called from
`toggleRejection` (`PlaylistCoordinator.swift:863`) and
`applyOrganizationUndo` (`PlaylistCoordinator.swift:2179`).

The basic paths look correct: reject, clear, Undo, Redo, partial failures,
and the restore collision. When a move fails, though, the rejection flag
still changes, so the flag and the file's location can disagree. Several
findings below follow from that.

## Likely bugs

### 1. Rejecting a second file with the same name fails (fixed)

Reject and restore both try the preferred name first, then numbered names
such as `Song Mix 2.wav`, `Song Mix 3.wav`, and so on. Missing workspace
files reserve their paths. Each rename is exclusive so it cannot overwrite
another file.

If Takes adds a number on rejection, it saves that name in the optional
`rejectionAssignedName` field. On restore, Takes tries the original name
only if the file still has that assigned name. A Finder rename takes
precedence. Older snapshots lack the field and keep the current filename.

For example, a second bounce rejected as `Song Mix 2.wav` returns as
`Song Mix.wav` if available. If another bounce occupies that path, Takes
tries `Song Mix 2.wav` next. A file renamed to `Rough.wav` in Finder
returns as `Rough.wav` or the next available numbered variant.

### 2. Restoring gets stuck once the file's surroundings change (fixed)

The move back (`RejectedFileMove.swift:54-58`) requires the file to be at
exactly `<original parent>/Rejected/<original name>`. That check fails if:

- the parent folder was renamed or moved in Finder (the bookmark finds the
  file, but `sourceFolder != folder`)
- the file was renamed inside Rejected
- the user moved the file back by hand

The flag clears, the file stays where it is, and `rejectionOriginalURL`
stays set. Re-rejecting skips the move because `rejectionOriginalURL != nil`,
so every later clear fails the same way. The version can't be repaired from
inside the app.

Fixed: when clearing, `RejectedFileMove` no longer compares the file's
location with `rejectionOriginalURL`. A file still in a folder named Rejected
(any case) is restored into that folder's parent using the naming rules above. A
file found anywhere else is left in place and `rejectionOriginalURL` is
cleared. Covered by
`clearingRejectionRestoresAfterTheFileOrItsFolderChanges`.

### 3. A lowercase `rejected` folder probably breaks restoring

`createDirectory` is skipped because `fileExists` is case-insensitive on
APFS, so the file goes into `rejected/`. Bookmark resolution probably
returns the on-disk case, so the check at `RejectedFileMove.swift:56` (a
case-sensitive string comparison of `/A/rejected` with `/A/Rejected`) would
fail and lead to finding 2. Moderate confidence; untested. The fix for
finding 2 removes that comparison, so restoring no longer depends on the
folder's case.

### 4. Failed moves are final (by design)

Reject and Clear Rejection change the flag even if the file move fails.
Takes reports the failure and leaves the file in place. There is no Retry
button or pending move queue. Remounting a volume, reopening Takes or
enabling the setting does not retry a move. Enabling the setting applies
to future rejections and leaves existing rejections alone.

### 5. Moving a version between items doesn't move its file (fixed)

Only `toggleRejection` passes `rejectionDestination`. Dragging or grouping a
version out of a rejected item into a kept item leaves its file in
`Rejected/` while the version shows as kept. A version moved into a rejected
item is never moved to Rejected. Toggling reject and then clear fixes the
state, but it is inconsistent until then.

Fixed: every workspace edit now moves the files of versions whose effective
rejection (item or version flag) changed. Leaving a rejected item restores
the file; entering one moves it to Rejected when the setting is on. Undo and
Redo move it back. Covered by
`movingVersionsBetweenRejectedAndKeptItemsMovesTheirFiles`.

## Overlooked conditions

1. **Apple Music links (open).** Takes passes a file alias to Music’s
   AppleScript `add` command in `MusicPlaylistLibrary.swift`. It does not
   retain the resulting track ID or update Music after a move. A separate
   copy in Music’s Media folder is independent of the source. For files
   referenced in place, [Apple warns that moving the source can prevent
   playback](https://support.apple.com/guide/music/mus3081/mac).
   Whether Music follows Takes’ same-volume renames remains unverified.
2. **Locate and restoration (fixed).** Locate never moves a file. It keeps
   the original URL and any name Takes assigned only when Takes previously
   moved the version and the selected file is directly inside a folder named
   `Rejected` (any case). Clearing rejection then uses the rules in finding 1.
   Other selections stay where the user located them.
3. **Symbolic links (fixed).** The move failure alert identifies the file
   as a symbolic link and explains that both the link and its target stayed
   in place. The rejection flag still changes.
4. **Finder metadata and empty folders (fixed).** After restoring a file,
   Takes removes the Rejected folder if empty or if its only entry is a
   regular file named `.DS_Store`. Any other entry, including a hidden file,
   directory or symbolic link, prevents cleanup. Cleanup failures do not
   affect the restored file or its rejection status.
5. **File I/O on the main actor.** Bookmark resolution, stat, and rename run
   synchronously for every target. A large selection on a network or slow
   external volume freezes the UI.
6. **Playback loading during file moves (reviewed).** A queued refresh
   resolves the current workspace files when it runs. Playlist and Compare
   activation and `replaceRuntimeSession` share the main actor. Although
   the replacement method is async, it has no suspension point between
   receiving the session, opening files and installing the runtime. A later
   move updates the loaded URLs in place. Revisit this if opening files
   becomes asynchronous. `queuedComparisonRefreshOpensMovedFile` covers
   rejection and restoration before a queued Compare refresh runs.

## Manual tests

Existing tests cover the basic move, a Codable round trip, Undo and Redo with
playback active, and collisions in both directions. Manual checks:

- Re-bounce to the same filename, then reject twice (bug 1, now has unit coverage)
- Rename the album folder in Finder, then clear (bug 2, now has a unit test)
- Create a lowercase `rejected` folder first (bug 3)
- Reject while the volume is unmounted. Remount and relaunch. Confirm the file stays put.
- Drag a version out of a rejected group (bug 5, now has a unit test)
- Check Music references using the procedure below.
- Open the Rejected folder in Finder, then clear everything (condition 4)

### Music reference check

Use a disposable local Music library with sync off and temporary audio
outside the Media folder. Record the macOS and Music versions.

1. Disable copying on import. Add a track through Takes and verify the
   Music track’s file location points to the source. Record its persistent ID.
2. Reject in Takes with file moves enabled. Check the same Music entry’s
   location and playback before and after reopening Music. Clear rejection
   and repeat the checks.
3. Start with a different file already in Rejected, add it through Add
   Rejected, then clear rejection. Repeat with a filename collision and
   with Music closed during the move.
4. Test a new import with copying enabled as a control. Confirm Music uses
   its own copy. In each case verify the audio belongs to the expected take,
   especially if a new bounce occupies the previous path.
