import AVFoundation
import Foundation
import Testing
@testable import Takes

@MainActor
struct PlaylistPersistenceControllerTests {
    private let settings = AppSettings(defaults: InMemoryAppSettingsDefaults())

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
        let didSave = await persistence.flush()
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
