import AVFoundation
import Foundation
import Testing
@testable import Takes

@MainActor
struct PlaylistPersistenceControllerTests {
    private let settings = AppSettings(defaults: InMemoryAppSettingsDefaults())

    @Test(arguments: [false, true])
    func downloadedFileSurvivesOnlyAcceptedImports(accepted: Bool) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let importer = PlaylistStreamingImporter(directoryURL: root)
        try files.createDirectory(at: importer.destination, withIntermediateDirectories: true)
        let url = importer.destination.appendingPathComponent("audio.m4a")
        try Data().write(to: url)
        try await importer.commit(url) { _ in accepted }
        #expect(files.fileExists(atPath: importer.destination.path) == accepted)
    }

    @Test func onlyLifecycleBoundariesReclaimDownloads() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let store = PlaylistWorkspaceStore(rootURL: root)
        let downloads = try store.ensureWorkspaceOwnedDownloadsDirectory()
        let kept = downloads.appendingPathComponent(UUID().uuidString)
        let abandoned = downloads.appendingPathComponent(UUID().uuidString)
        let unrelated = downloads.appendingPathComponent("Other")
        for directory in [kept, abandoned, unrelated] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let link = downloads.appendingPathComponent(UUID().uuidString)
        try files.createSymbolicLink(at: link, withDestinationURL: unrelated)
        try Data().write(to: abandoned.appendingPathComponent("audio.m4a.part"))
        let audio = kept.appendingPathComponent("audio.m4a")
        try Data().write(to: audio)
        let version = PlaylistVersion(
            file: PlaylistFileReference(storedURL: audio, isWorkspaceOwned: true),
            metadata: PlaylistMetadata(duration: 2, sampleRate: 44100, channelCount: 1)
        )
        let item = PlaylistItem(title: "Stream", versions: [version])
        try await store.save(PlaylistWorkspace(items: [item]))
        let coordinator = PlaylistCoordinator()
        let persistence = PlaylistPersistenceController(coordinator: coordinator, store: store, settings: settings)
        await persistence.start()
        #expect(!files.fileExists(atPath: abandoned.path))
        #expect(files.fileExists(atPath: audio.path))
        let undo = UndoManager()
        #expect(coordinator.removeItem(item.id, undoManager: undo))
        #expect(await persistence.flush())
        #expect(files.fileExists(atPath: audio.path))
        #expect(await persistence.flushForTermination())
        #expect(!files.fileExists(atPath: kept.path))
        #expect(files.fileExists(atPath: unrelated.path))
        #expect(files.fileExists(atPath: link.path))
    }

    @Test(arguments: [false, true])
    func recoveryAndInterruptedWritesPreserveDownloads(corruptPrimary: Bool) async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let store = PlaylistWorkspaceStore(rootURL: root)
        let downloads = try store.ensureWorkspaceOwnedDownloadsDirectory()
        let directory = downloads.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try await store.save(PlaylistWorkspace())
        let primary = try Data(contentsOf: store.snapshotURL)
        if !corruptPrimary {
            let version = PlaylistVersion(
                file: PlaylistFileReference(storedURL: directory.appendingPathComponent("song.m4a")),
                metadata: PlaylistMetadata(duration: 2, sampleRate: 44100, channelCount: 1)
            )
            try await store.save(PlaylistWorkspace(items: [PlaylistItem(title: "Track", versions: [version])]))
        }
        try (corruptPrimary ? Data() : primary).write(to: store.snapshotURL)
        let persistence = PlaylistPersistenceController(coordinator: PlaylistCoordinator(), store: store, settings: settings)
        await persistence.start()
        #expect(files.fileExists(atPath: directory.path))
        #expect(await persistence.flushForTermination())
        #expect(files.fileExists(atPath: directory.path) == corruptPrimary)
    }

    @Test func workspaceEditsSaveAutomaticallyAndObservationRearms() async throws {
        let store = RecordingWorkspaceStore()
        let coordinator = PlaylistCoordinator()
        let persistence = PlaylistPersistenceController(coordinator: coordinator, store: store, settings: settings)
        await persistence.start()

        coordinator.setPlaylistRepeatMode(.all)
        for _ in 0..<100 {
            if store.saved.last?.playlistRepeatMode == .all { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(store.saved.last?.playlistRepeatMode == .all)

        coordinator.setShuffleEnabled(true)
        for _ in 0..<100 {
            if store.saved.last?.isShuffleEnabled == true { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(store.saved.last?.isShuffleEnabled == true)
        #expect(store.saved.last?.playlistRepeatMode == .all)
        #expect(store.saved.count == 2)
    }

    @Test func absentSnapshotEnablesEventSaves() async {
        let store = RecordingWorkspaceStore()
        let coordinator = PlaylistCoordinator()
        let persistence = PlaylistPersistenceController(coordinator: coordinator, store: store, settings: settings)
        await persistence.start()
        await persistence.flush()
        #expect(persistence.restorationComplete)
        #expect(persistence.savesEnabled)
        #expect(store.saved.count == 1)
        #expect(store.saved.first == PlaylistWorkspace())
    }

    @Test func failedRestoreNeverWritesEmptyWorkspace() async {
        let store = RecordingWorkspaceStore()
        store.failLoad = true
        let persistence = PlaylistPersistenceController(coordinator: PlaylistCoordinator(), store: store, settings: settings)
        await persistence.start()
        await persistence.flush()
        #expect(persistence.restorationComplete)
        #expect(!persistence.savesEnabled)
        #expect(persistence.errorMessage != nil)
        #expect(store.saved.isEmpty)
    }

    @Test func fallbackRecoveryWaitsForExplicitAcceptance() async {
        let store = RecordingWorkspaceStore()
        store.result = .recovered(PlaylistWorkspace(), warning: "Recovered copy")
        let persistence = PlaylistPersistenceController(coordinator: PlaylistCoordinator(), store: store, settings: settings)
        await persistence.start()
        await persistence.flush()
        #expect(!persistence.savesEnabled)
        #expect(persistence.errorMessage == "Recovered copy")
        #expect(store.saved.isEmpty)
    }

    @Test func failedFlushReportsFailureToTerminationCaller() async {
        let store = RecordingWorkspaceStore()
        let persistence = PlaylistPersistenceController(coordinator: PlaylistCoordinator(), store: store, settings: settings)
        await persistence.start()
        store.failSave = true
        let didSave = await persistence.flushForTermination()
        #expect(!didSave)
        #expect(persistence.errorMessage != nil)
        #expect(store.saved.isEmpty)
    }

    @Test(arguments: [false, true])
    func playbackPositionPreferenceAppliesToRestorationAndSaves(rememberPosition: Bool) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200))
        buffer.frameLength = buffer.frameCapacity
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let version = PlaylistVersion(
            file: PlaylistFileReference(storedURL: url),
            metadata: PlaylistMetadata(duration: 2, sampleRate: format.sampleRate, channelCount: format.channelCount)
        )
        let item = PlaylistItem(title: "Track", versions: [version])
        let store = RecordingWorkspaceStore()
        store.result = .restored(PlaylistWorkspace(
            items: [item],
            listeningState: PlaylistListeningState(itemID: item.id, versionID: version.id, filePosition: 1)
        ))
        settings.remembersPlaybackPosition = rememberPosition
        let coordinator = PlaylistCoordinator()
        let persistence = PlaylistPersistenceController(coordinator: coordinator, store: store, settings: settings)

        await persistence.start()

        #expect(coordinator.currentItemID == item.id)
        #expect(coordinator.currentVersionID == version.id)
        #expect(coordinator.controller.session.transportPosition == (rememberPosition ? 1 : 0))
        #expect(!coordinator.isPlaying)

        coordinator.seek(to: 1.5)
        #expect(await persistence.flush())
        #expect(store.saved.last?.listeningState == PlaylistListeningState(
            itemID: item.id, versionID: version.id, filePosition: rememberPosition ? 1.5 : 0
        ))
        #expect(coordinator.controller.session.transportPosition == 1.5)
    }
}

@MainActor
private final class RecordingWorkspaceStore: PlaylistWorkspacePersisting {
    var result: PlaylistWorkspaceRestoreResult = .absent
    var failLoad = false
    var failSave = false
    var saved: [PlaylistWorkspace] = []
    func load() async throws -> PlaylistWorkspaceRestoreResult {
        if failLoad { throw PlaylistWorkspaceStoreError.automaticSaveBlocked }
        return result
    }
    func save(_ workspace: PlaylistWorkspace) async throws {
        if failSave { throw PlaylistWorkspaceStoreError.automaticSaveBlocked }
        saved.append(workspace)
    }
}
