import Foundation
import OSAKit

struct MusicPlaylistRequest: Identifiable {
    let id = UUID()
    let versions: [PlaylistVersion]

    func resolveFiles() -> (urls: [URL], failures: [ImportFailure]) {
        var urls: [URL] = []
        var failures: [ImportFailure] = []
        var seen: Set<URL> = []
        for version in versions {
            switch PlaylistWorkspaceStore.resolveFileReference(version.file) {
            case let .available(url):
                let canonicalURL = PlaylistFileReference.canonicalURL(for: url)
                if seen.insert(canonicalURL).inserted { urls.append(canonicalURL) }
            case let .missing(reference):
                failures.append(ImportFailure(url: reference.storedURL, message: "File not found or unreadable."))
            }
        }
        return (urls, failures)
    }
}

struct MusicPlaylistLibrary: Sendable {
    struct Playlist: Identifiable, Sendable {
        let id: String
        let name: String
        let folder: String

        var displayName: String { folder.isEmpty ? name : "\(folder) / \(name)" }
    }

    enum Destination: Hashable, Sendable {
        case existing(String)
        case new(String)
    }

    struct TransferResult: Sendable {
        var added = 0
        var alreadyPresent = 0
        var failures: [ImportFailure] = []
    }

    let id: String
    let playlists: [Playlist]

    static func load() async throws -> Self {
        try await Task.detached(priority: .userInitiated) {
            let reply = try MusicPlaylistScript().call("listPlaylists")
            guard let id = reply.atIndex(1)?.stringValue, !id.isEmpty,
                  let rows = reply.atIndex(2) else { throw MusicPlaylistError.invalidReply }
            let playlists = try (0..<rows.numberOfItems).map { index in
                guard let row = rows.atIndex(index + 1),
                      let id = row.atIndex(1)?.stringValue,
                      let name = row.atIndex(2)?.stringValue,
                      let folder = row.atIndex(3)?.stringValue else { throw MusicPlaylistError.invalidReply }
                return Playlist(id: id, name: name, folder: folder)
            }
            return Self(id: id, playlists: playlists.sorted {
                $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            })
        }.value
    }

    func add(_ urls: [URL], to destination: Destination) async throws -> TransferResult {
        try await Task.detached(priority: .userInitiated) {
            let script = try MusicPlaylistScript()
            let playlistID: String
            switch destination {
            case let .existing(id):
                playlistID = id
            case let .new(name):
                let reply = try script.call("createPlaylist", [self.id, name], writing: true)
                guard let id = reply.stringValue, !id.isEmpty else { throw MusicPlaylistError.invalidReply }
                playlistID = id
            }

            // Music may copy a file into its Media folder. Remember the library's
            // track ID so another transfer can reuse that entry after the copy.
            let defaults = UserDefaults.standard
            let cacheKey = "MusicPlaylistTrackIDs.\(id)"
            var trackIDs = defaults.dictionary(forKey: cacheKey) as? [String: [String: String]] ?? [:]
            defer { defaults.set(trackIDs, forKey: cacheKey) }

            var result = TransferResult()
            for (index, url) in urls.enumerated() {
                do {
                    let path = url.path
                    let fingerprint = Self.fileFingerprint(url)
                    let rememberedID = fingerprint.flatMap { trackIDs[path]?[$0] } ?? ""
                    let reply = try script.call("addTrack", [id, playlistID, path, rememberedID], writing: true)
                    guard let status = reply.atIndex(1)?.stringValue,
                          let value = reply.atIndex(2)?.stringValue, !value.isEmpty else {
                        throw MusicPlaylistError.unverifiedChange
                    }
                    switch status {
                    case "added":
                        result.added += 1
                    case "present":
                        result.alreadyPresent += 1
                    case "failed":
                        result.failures.append(ImportFailure(url: url, message: value))
                        continue
                    default: throw MusicPlaylistError.unverifiedChange
                    }
                    if let fingerprint { trackIDs[path] = [fingerprint: value] }
                } catch {
                    result.failures.append(ImportFailure(url: url, message: error.localizedDescription))
                    // The app or destination may have disappeared, or a timed-out
                    // write may still complete. Keep the confirmed results.
                    if let musicError = error as? MusicPlaylistError, musicError.stopsTransfer {
                        result.failures += urls.dropFirst(index + 1).map {
                            ImportFailure(url: $0, message: "Transfer stopped before this file was sent.")
                        }
                        break
                    }
                }
            }
            return result
        }.value
    }

    /// A new export can overwrite the original path while Music still has a
    /// copy of the previous recording in its Media folder.
    private static func fileFingerprint(_ url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
        return "\(size):\(modified.timeIntervalSinceReferenceDate)"
    }
}

private enum MusicPlaylistError: LocalizedError {
    case scriptingUnavailable
    case invalidReply
    case unverifiedChange
    case script(Int, String)

    var stopsTransfer: Bool {
        switch self {
        case .script(-43, _): false
        default: true
        }
    }

    var errorDescription: String? {
        switch self {
        case .scriptingUnavailable:
            "AppleScript is unavailable."
        case .invalidReply:
            "Music returned an unexpected response."
        case .unverifiedChange:
            "Music may have applied the change. Check the destination playlist before trying again."
        case .script(-1743, _):
            "Allow Takes to control Music in System Settings → Privacy & Security → Automation."
        case let .script(_, message):
            message
        }
    }
}

struct MusicPlaylistScript {
    private let script: OSAScript

    init(source: String = Self.source) throws {
        guard let language = OSALanguage(forName: "AppleScript"), language.isThreadSafe else {
            throw MusicPlaylistError.scriptingUnavailable
        }
        let instance = OSALanguageInstance(language: language)
        script = OSAScript(source: source, from: nil, languageInstance: instance, using: [])
    }

    func call(_ handler: String, _ arguments: [String] = [], writing: Bool = false) throws -> NSAppleEventDescriptor {
        var errorInfo: NSDictionary?
        if let reply = script.executeHandler(withName: handler, arguments: arguments, error: &errorInfo) {
            return reply
        }
        let code = (errorInfo?[OSAScriptErrorNumber] as? NSNumber)?.intValue ?? 0
        if writing && code == -1712 { throw MusicPlaylistError.unverifiedChange }
        let message = errorInfo?[OSAScriptErrorMessage] as? String ?? "Music did not respond."
        throw MusicPlaylistError.script(code, message)
    }

    static let source = """
    on listPlaylists()
        with timeout of 20 seconds
            tell application id "com.apple.Music"
                set libraryID to persistent ID of library playlist 1
                set playlistRows to {}
                set writablePlaylists to every user playlist whose smart is false and genius is false and special kind is none
                repeat with candidate in writablePlaylists
                    if class of candidate is user playlist then
                        set folderPath to my containingFolders(candidate)
                        set end of playlistRows to {persistent ID of candidate, name of candidate, folderPath}
                    end if
                end repeat
                return {libraryID, playlistRows}
            end tell
        end timeout
    end listPlaylists

    on containingFolders(candidate)
        tell application id "com.apple.Music"
            set folderPath to ""
            try
                set folderItem to parent of candidate
                repeat while folderItem is not missing value
                    if folderPath is "" then
                        set folderPath to name of folderItem
                    else
                        set folderPath to (name of folderItem) & " / " & folderPath
                    end if
                    set folderItem to parent of folderItem
                end repeat
            end try
            return folderPath
        end tell
    end containingFolders

    on assertLibrary(expectedID)
        tell application id "com.apple.Music"
            if persistent ID of library playlist 1 is not expectedID then ¬
                error "The Music library changed. Reopen Add to Music Playlist and choose a destination again." number 1001
        end tell
    end assertLibrary

    on createPlaylist(libraryID, playlistName)
        with timeout of 20 seconds
            my assertLibrary(libraryID)
            tell application id "com.apple.Music"
                set destination to make new user playlist with properties {name:playlistName}
                return persistent ID of destination
            end tell
        end timeout
    end createPlaylist

    on addTrack(libraryID, playlistID, sourcePath, rememberedID)
        set fileAlias to POSIX file sourcePath as alias
        with timeout of 20 seconds
            my assertLibrary(libraryID)
            tell application id "com.apple.Music"
                set mainLibrary to library playlist 1
                set destination to first user playlist whose persistent ID is playlistID
                if class of destination is not user playlist or smart of destination or genius of destination or ¬
                    special kind of destination is not none then error "The Music playlist is no longer editable." number 1002

                set matches to every file track of destination whose location is fileAlias
                if matches is not {} then return {"present", persistent ID of item 1 of matches}

                set libraryTrack to missing value
                if rememberedID is not "" then
                    set matches to every file track of mainLibrary whose persistent ID is rememberedID
                    if matches is not {} then set libraryTrack to item 1 of matches
                end if
                if libraryTrack is missing value then
                    set matches to every file track of mainLibrary whose location is fileAlias
                    if matches is not {} then set libraryTrack to item 1 of matches
                end if

                if libraryTrack is not missing value then
                    set trackID to persistent ID of libraryTrack
                    set databaseID to database ID of libraryTrack
                    if exists (first track of destination whose database ID is databaseID) then return {"present", trackID}
                    try
                        duplicate libraryTrack to destination
                    on error detail number code
                        if exists (first track of destination whose database ID is databaseID) then return {"added", trackID}
                        error detail number code
                    end try
                    return {"added", trackID}
                end if

                try
                    set importedTrack to add fileAlias to destination
                on error detail number code
                    if code is in {-1712, -1743, -600, -609} then error detail number code
                    return {"failed", detail}
                end try
                if class of importedTrack is list then set importedTrack to item 1 of importedTrack
                return {"added", persistent ID of importedTrack}
            end tell
        end timeout
    end addTrack
    """
}
