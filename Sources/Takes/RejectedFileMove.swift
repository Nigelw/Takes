import Darwin
import Foundation

/// Rename beside the source on the same volume. Exclusive renames preserve
/// both files if the destination already exists, including during Undo.
@MainActor
enum RejectedFileMove {
    static let folderName = "Rejected"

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
        guard try files.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType == .typeRegular else {
            throw MoveError.unsupportedFile
        }

        let original = reference.rejectionOriginalURL
        let isInRejectedFolder = sourceFolder.lastPathComponent.caseInsensitiveCompare(folderName) == .orderedSame
        let folder: URL
        let destination: URL
        if original != nil {
            // The file left its Rejected folder another way (moved back by
            // hand, or elsewhere): leave it where it is.
            if !isInRejectedFolder {
                return makeFileReference(for: source, from: reference, original: nil)
            }
            // Restore beside the Rejected folder the file is in now, so a
            // renamed parent folder or a renamed file still restores.
            folder = sourceFolder
            destination = sourceFolder.deletingLastPathComponent().appendingPathComponent(source.lastPathComponent)
        } else {
            if isInRejectedFolder { return nil }
            folder = sourceFolder.appendingPathComponent(folderName, isDirectory: true)
            destination = folder.appendingPathComponent(source.lastPathComponent)
        }

        guard !reservedPaths.contains(PlaylistFileReference.canonicalURL(for: destination).path) else {
            throw MoveError.destinationExists
        }
        var createdFolder = false
        if original == nil && !files.fileExists(atPath: folder.path) {
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            createdFolder = true
        }

        let waveformIdentity = WaveformSource.Identity(url: source)
        do {
            guard try files.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory else {
                throw MoveError.unsupportedFolder
            }
            if renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
                let code = errno
                if code == EEXIST { throw MoveError.destinationExists }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
        } catch {
            if createdFolder { rmdir(folder.path) }
            throw error
        }
        if original != nil { rmdir(folder.path) }

        if let waveform = WaveformCache.shared.waveform(for: waveformIdentity) {
            WaveformCache.shared.insert(waveform, for: WaveformSource.Identity(url: destination))
        }
        return makeFileReference(for: destination, from: reference, original: original == nil ? source : nil)
    }

    private static func makeFileReference(
        for url: URL, from reference: PlaylistFileReference, original: URL?
    ) -> PlaylistFileReference {
        var updated = PlaylistWorkspaceStore.makeFileReference(for: url, isWorkspaceOwned: reference.isWorkspaceOwned)
        updated.rejectionOriginalURL = original
        return updated
    }

    private enum MoveError: LocalizedError {
        case unavailable, unsupportedFile, unsupportedFolder, destinationExists

        var errorDescription: String? {
            switch self {
            case .unavailable: "File not found or unreadable."
            case .unsupportedFile: "Only regular files can be moved."
            case .unsupportedFolder: "The Rejected folder must be a directory beside the source file."
            case .destinationExists: "A file with this name already exists at the destination."
            }
        }
    }
}
