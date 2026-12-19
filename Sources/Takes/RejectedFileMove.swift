import Darwin
import Foundation

/// Rename beside the source on the same volume. Exclusive renames preserve
/// both files if the destination already exists, including during Undo.
@MainActor
enum RejectedFileMove {
    static let folderName = "Rejected"

    static func isRejectedFolder(_ folder: URL) -> Bool {
        folder.lastPathComponent.caseInsensitiveCompare(folderName) == .orderedSame
    }

    struct Result {
        var urls: [PlaylistVersion.ID: URL] = [:]
        var failures: [ImportFailure] = []
    }

    static func apply(
        to workspace: inout PlaylistWorkspace,
        destination: (PlaylistItem, PlaylistVersion) -> Bool?
    ) -> Result {
        var reservedPaths: Set<String>?
        var result = Result()
        for itemIndex in workspace.items.indices {
            let item = workspace.items[itemIndex]
            for (versionIndex, version) in item.versions.enumerated() {
                guard let rejecting = destination(item, version),
                      rejecting == (version.file.rejectionOriginalURL == nil) else { continue }
                if reservedPaths == nil { reservedPaths = Set(workspace.allVersions.map { $0.file.canonicalURL.path }) }
                do {
                    if let file = try move(version.file, reservedPaths: reservedPaths ?? []) {
                        workspace.items[itemIndex].versions[versionIndex].file = file
                        result.urls[version.id] = file.storedURL
                    }
                } catch {
                    result.failures.append(ImportFailure(url: version.file.storedURL, message: error.localizedDescription))
                }
            }
        }
        return result
    }

    private static func move(_ reference: PlaylistFileReference, reservedPaths: Set<String>) throws -> PlaylistFileReference? {
        let files = FileManager.default
        guard let resolved = PlaylistWorkspaceStore.resolveFileReference(reference).resolvedURL else {
            throw MoveError.unavailable
        }
        let sourceFolder = PlaylistFileReference.canonicalURL(for: resolved.deletingLastPathComponent())
        let source = sourceFolder.appendingPathComponent(resolved.lastPathComponent)
        let type = try files.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType
        if type == .typeSymbolicLink { throw MoveError.symbolicLink }
        guard type == .typeRegular else { throw MoveError.unsupportedFile }

        let original = reference.rejectionOriginalURL
        let isInRejectedFolder = isRejectedFolder(sourceFolder)
        let folder: URL
        let preferred: URL
        if let original {
            // The file left its Rejected folder another way (moved back by
            // hand, or elsewhere): leave it where it is.
            if !isInRejectedFolder {
                return makeFileReference(for: source, from: reference, original: nil)
            }
            folder = sourceFolder
            let name = source.lastPathComponent == reference.rejectionAssignedName
                ? original.lastPathComponent : source.lastPathComponent
            preferred = folder.deletingLastPathComponent().appendingPathComponent(name)
        } else {
            if isInRejectedFolder { return nil }
            folder = sourceFolder.appendingPathComponent(folderName, isDirectory: true)
            preferred = folder.appendingPathComponent(source.lastPathComponent)
        }

        var createdFolder = false
        if original == nil && !files.fileExists(atPath: folder.path) {
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            createdFolder = true
        }

        let destination: URL
        let waveformIdentity = WaveformSource.Identity(url: source)
        do {
            guard try files.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory else {
                throw MoveError.unsupportedFolder
            }
            destination = try rename(source, to: preferred, reserving: reservedPaths)
        } catch {
            if createdFolder { rmdir(folder.path) }
            throw error
        }
        if original != nil { removeEmptyRejectedFolder(folder) }

        if let waveform = WaveformCache.shared.waveform(for: waveformIdentity) {
            WaveformCache.shared.insert(waveform, for: WaveformSource.Identity(url: destination))
        }
        return makeFileReference(for: destination, from: reference, original: original == nil ? source : nil)
    }

    private static func removeEmptyRejectedFolder(_ folder: URL) {
        // Cleanup is best effort. Never recursively remove a folder, even if
        // another file arrives between listing it and the final rmdir.
        guard rmdir(folder.path) != 0, errno == ENOTEMPTY else { return }
        let files = FileManager.default
        let metadata = folder.appendingPathComponent(".DS_Store")
        guard (try? files.contentsOfDirectory(atPath: folder.path)) == [".DS_Store"],
              let attributes = try? files.attributesOfItem(atPath: metadata.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              unlink(metadata.path) == 0 else { return }
        rmdir(folder.path)
    }

    private static func rename(_ source: URL, to preferred: URL, reserving paths: Set<String>) throws -> URL {
        let stem = preferred.deletingPathExtension().lastPathComponent
        let suffix = preferred.pathExtension.isEmpty ? "" : "." + preferred.pathExtension
        var candidate = preferred
        var number = 2
        while true {
            // Missing workspace files also reserve their paths. The exclusive rename
            // handles on-disk collisions even if another process creates a file mid-move.
            if !paths.contains(PlaylistFileReference.canonicalURL(for: candidate).path) {
                if renamex_np(source.path, candidate.path, UInt32(RENAME_EXCL)) == 0 { return candidate }
                let code = errno
                if code != EEXIST { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
            }
            candidate = preferred.deletingLastPathComponent()
                .appendingPathComponent("\(stem) \(number)\(suffix)")
            number += 1
        }
    }

    private static func makeFileReference(
        for url: URL, from reference: PlaylistFileReference, original: URL?
    ) -> PlaylistFileReference {
        var updated = PlaylistWorkspaceStore.makeFileReference(for: url, isWorkspaceOwned: reference.isWorkspaceOwned)
        updated.rejectionOriginalURL = original
        if let original, original.lastPathComponent != url.lastPathComponent {
            updated.rejectionAssignedName = url.lastPathComponent
        }
        return updated
    }

    private enum MoveError: LocalizedError {
        case unavailable, symbolicLink, unsupportedFile, unsupportedFolder

        var errorDescription: String? {
            switch self {
            case .unavailable: "File not found or unreadable."
            case .symbolicLink: "This is a symbolic link. Takes left both the link and the original file in place."
            case .unsupportedFile: "Only regular files can be moved."
            case .unsupportedFolder: "The Rejected folder must be a directory beside the source file."
            }
        }
    }
}
