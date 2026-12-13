import Foundation
import OSLog

/// One operation owns one directory until the workspace accepts the download.
struct PlaylistStreamingImporter {
    let id = UUID()
    var directoryURL: URL = PlaylistWorkspaceStore.defaultDownloadsDirectoryURL()
    var resolver: any StreamingTrackResolving = StreamingTrackResolver()
    var manager: any YTDLPManaging = YTDLPManager()

    var destination: URL { directoryURL.appendingPathComponent(id.uuidString, isDirectory: true) }

    func download(
        from rawURL: String,
        statusHandler: @escaping @Sendable (StreamingURLPromptStatus) async -> Void = { _ in }
    ) async throws -> URL {
        guard let source = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              source.scheme != nil else {
            throw StreamingTrackImportError.unsupportedStreamingURL
        }
        try Task.checkCancellation()
        await statusHandler(.preparingDownloader)
        let executable = try await manager.executableURL()
        let match = try await resolver.resolveYouTubeMatch(
            for: source, using: executable, statusHandler: statusHandler
        )
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        do {
            await statusHandler(.downloading(progress: nil))
            let result = try await YTDLPDownloader(binaryURL: executable).download(
                match.url, into: destination, filenameBase: match.downloadFilenameBase
            )
            try Task.checkCancellation()
            await statusHandler(.openingAudio)
            return result
        } catch {
            // Only this uncommitted operation's freshly created directory.
            Self.remove(destination)
            throw error
        }
    }

    @MainActor
    func commit(_ url: URL, submit: (URL) async -> Bool) async throws {
        var accepted = false
        defer { if !accepted { Self.remove(destination) } }
        try Task.checkCancellation()
        accepted = await submit(url)
    }

    private static func remove(_ directory: URL) {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            Logger().error("Could not remove streaming download: \(error.localizedDescription)")
        }
    }

    // Each import owns one UUID directory, including partial downloads and
    // any Rejected subfolder. Protect references even after Locate changes ownership.
    static func sweep(root: URL, references: [PlaylistFileReference], active: Set<UUID>) async {
        await Task.detached(priority: .utility) {
            let files = FileManager.default
            guard files.fileExists(atPath: root.path) else { return }
            do {
                guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { return }
                let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
                let children = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))
                guard !children.isEmpty else { return }
                var retained = active
                for reference in references {
                    let resolved = PlaylistWorkspaceStore.resolveFileReference(reference).resolvedURL
                    for url in [reference.storedURL, reference.rejectionOriginalURL, resolved].compactMap({ $0 }) {
                        for path in [url.standardizedFileURL, PlaylistFileReference.canonicalURL(for: url)] {
                            retained.formUnion(path.pathComponents.compactMap(UUID.init(uuidString:)))
                        }
                    }
                }
                for child in children {
                    guard let id = UUID(uuidString: child.lastPathComponent),
                          !retained.contains(id) else { continue }
                    let values = try child.resourceValues(forKeys: keys)
                    guard values.isDirectory == true, values.isSymbolicLink == false else { continue }
                    remove(child)
                }
            } catch {
                Logger().error("Could not sweep streaming downloads: \(error.localizedDescription)")
            }
        }.value
    }
}
