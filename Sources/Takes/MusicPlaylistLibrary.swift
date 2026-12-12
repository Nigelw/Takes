import Foundation
import OSAKit

struct MusicPlaylistRequest: Identifiable {
    struct Recording {
        let version: PlaylistVersion
        let isRejected: Bool
    }

    enum Scope {
        case all, kept, rejected
    }

    struct ResolvedFiles {
        let urls: [URL]
        let failures: [ImportFailure]
        let keptCount: Int
        let rejectedCount: Int
    }

    let id = UUID()
    let recordings: [Recording]

    var isMixed: Bool {
        recordings.contains(where: \.isRejected) && recordings.contains { !$0.isRejected }
    }

    func versions(in scope: Scope) -> [PlaylistVersion] {
        recordings(in: scope).map(\.version)
    }

    private func recordings(in scope: Scope) -> [Recording] {
        recordings.filter { scope == .all || $0.isRejected == (scope == .rejected) }
    }

    func resolveFiles(in scope: Scope) -> ResolvedFiles {
        var urls: [URL] = []
        var failures: [ImportFailure] = []
        var seen: Set<URL> = []
        var kept: Set<URL> = []
        var rejected: Set<URL> = []
        for recording in recordings(in: scope) {
            switch PlaylistWorkspaceStore.resolveFileReference(recording.version.file) {
            case let .available(url):
                let canonicalURL = PlaylistFileReference.canonicalURL(for: url)
                if seen.insert(canonicalURL).inserted { urls.append(canonicalURL) }
                if recording.isRejected { rejected.insert(canonicalURL) }
                else { kept.insert(canonicalURL) }
            case let .missing(reference):
                failures.append(ImportFailure(url: reference.storedURL, message: "File not found or unreadable."))
            }
        }
        return ResolvedFiles(urls: urls, failures: failures, keptCount: kept.count, rejectedCount: rejected.count)
    }
}

struct MusicPlaylistLibrary: Sendable {
    struct Folder: Identifiable, Sendable {
        let id: String
        let name: String
    }

    struct Playlist: Identifiable, Sendable {
        let id: String
        let name: String
        let folders: [Folder]
    }

    enum MenuItem: Identifiable, Sendable {
        case folder(Folder, [MenuItem])
        case playlist(Playlist)

        var id: String {
            switch self {
            case let .folder(folder, _): folder.id
            case let .playlist(playlist): playlist.id
            }
        }
    }

    enum Destination: Hashable, Sendable {
        case library
        case existing(String)
        case new(String)
    }

    enum Selection: Equatable {
        case library
        case playlist(libraryID: String, playlistID: String)
        case newPlaylist
    }

    struct TransferResult: Sendable {
        var added = 0
        var failures: [ImportFailure] = []
    }

    let id: String
    let playlists: [Playlist]
    let menuItems: [MenuItem]

    init(id: String, playlists: [Playlist]) {
        self.id = id
        self.playlists = playlists
        menuItems = Self.menuItems(for: playlists, depth: 0)
    }

    func initialSelection(restoring selection: Selection?) -> Selection? {
        switch selection {
        case let .playlist(libraryID, playlistID):
            guard libraryID == id, playlists.contains(where: { $0.id == playlistID }) else { return nil }
            return selection
        case .library, .newPlaylist:
            return selection
        case nil:
            return playlists.isEmpty ? .newPlaylist : nil
        }
    }

    private static func menuItems(for playlists: [Playlist], depth: Int) -> [MenuItem] {
        let nested = playlists.filter { $0.folders.count > depth }
        let folders = Dictionary(grouping: nested) { $0.folders[depth].id }
            .values.compactMap { children -> (Folder, [MenuItem])? in
                guard let first = children.first else { return nil }
                return (first.folders[depth], menuItems(for: children, depth: depth + 1))
            }
            .sorted { $0.0.name.localizedStandardCompare($1.0.name) == .orderedAscending }
            .map { MenuItem.folder($0, $1) }
        let entries = playlists.filter { $0.folders.count == depth }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map(MenuItem.playlist)
        return folders + entries
    }

    static func load() async throws -> Self {
        try await Task.detached(priority: .userInitiated) {
            let reply = try MusicPlaylistScript().call("listPlaylists")
            guard let id = reply.atIndex(1)?.stringValue, !id.isEmpty,
                  let rows = reply.atIndex(2) else { throw MusicPlaylistError.invalidReply }
            let playlists = try (0..<rows.numberOfItems).map { index in
                guard let row = rows.atIndex(index + 1),
                      let id = row.atIndex(1)?.stringValue,
                      let name = row.atIndex(2)?.stringValue,
                      let folderRows = row.atIndex(3) else { throw MusicPlaylistError.invalidReply }
                let folders = try (0..<folderRows.numberOfItems).map { folderIndex in
                    guard let folder = folderRows.atIndex(folderIndex + 1),
                          let id = folder.atIndex(1)?.stringValue,
                          let name = folder.atIndex(2)?.stringValue else { throw MusicPlaylistError.invalidReply }
                    return Folder(id: id, name: name)
                }
                return Playlist(id: id, name: name, folders: folders)
            }
            return Self(id: id, playlists: playlists)
        }.value
    }

    func add(_ urls: [URL], to destination: Destination) async throws -> TransferResult {
        try await Task.detached(priority: .userInitiated) {
            let script = try MusicPlaylistScript()
            let playlistID: String?
            switch destination {
            case .library:
                playlistID = nil
            case let .existing(id):
                playlistID = id
            case let .new(name):
                let reply = try script.call("createPlaylist", [self.id, name], writing: true)
                guard let id = reply.stringValue, !id.isEmpty else { throw MusicPlaylistError.invalidReply }
                playlistID = id
            }

            var result = TransferResult()
            for (index, url) in urls.enumerated() {
                do {
                    let reply = try script.call("addTrack", [id, playlistID ?? "", url.path], writing: true)
                    switch reply.atIndex(1)?.stringValue {
                    case "added":
                        result.added += 1
                    case "failed":
                        guard let message = reply.atIndex(2)?.stringValue, !message.isEmpty else {
                            throw MusicPlaylistError.unverifiedChange
                        }
                        result.failures.append(ImportFailure(url: url, message: message))
                    default: throw MusicPlaylistError.unverifiedChange
                    }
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
            set folderPath to {}
            try
                set folderItem to parent of candidate
                repeat while folderItem is not missing value
                    set beginning of folderPath to {persistent ID of folderItem, name of folderItem}
                    set folderItem to parent of folderItem
                end repeat
            end try
            return folderPath
        end tell
    end containingFolders

    on assertLibrary(expectedID)
        tell application id "com.apple.Music"
            if persistent ID of library playlist 1 is not expectedID then ¬
                error "The Music library changed. Reopen Add Tracks to Apple Music and choose a destination again." number 1001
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

    on addTrack(libraryID, playlistID, sourcePath)
        set fileAlias to POSIX file sourcePath as alias
        with timeout of 20 seconds
            my assertLibrary(libraryID)
            tell application id "com.apple.Music"
                if playlistID is not "" then
                    set destination to first user playlist whose persistent ID is playlistID
                    if class of destination is not user playlist or smart of destination or genius of destination or ¬
                        special kind of destination is not none then error "The Music playlist is no longer editable." number 1002
                end if

                try
                    if playlistID is "" then
                        add fileAlias
                    else
                        add fileAlias to destination
                    end if
                on error detail number code
                    if code is in {-1712, -1743, -600, -609} then error detail number code
                    return {"failed", detail}
                end try
                return {"added"}
            end tell
        end timeout
    end addTrack
    """
}
