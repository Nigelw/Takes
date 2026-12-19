import AVFoundation
import Foundation
import Testing
@testable import Takes

struct PlaylistCoordinatorTests {
    @MainActor
    @Test func synchronousFollowUpEditDoesNotCancelRequiredRuntimeRefresh() async throws {
        let firstURL = try makeTemporaryAudioFile(name: "removed-runtime.wav")
        let secondURL = try makeTemporaryAudioFile(name: "successor-runtime.wav")
        defer {
            try? FileManager.default.removeItem(at: firstURL.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: secondURL.deletingLastPathComponent())
        }
        let loader = CoordinatorTestAudioLoader(tracks: [
            firstURL: makeLoadedTrack(for: firstURL),
            secondURL: makeLoadedTrack(for: secondURL)
        ])
        let coordinator = PlaylistCoordinator(loader: loader)
        let imported = await coordinator.importFiles([firstURL, secondURL], destination: .playlist)
        let firstItemID = try #require(imported.first)
        let secondItemID = try #require(imported.last)
        let firstVersionID = try #require(coordinator.workspace.items.first?.keyVersion?.id)
        let secondVersionID = try #require(coordinator.workspace.items.last?.keyVersion?.id)
        await coordinator.playItem(id: firstItemID)

        #expect(coordinator.removeItem(firstItemID))
        #expect(coordinator.renameItem(secondItemID, to: "Renamed successor"))
        for _ in 0..<100 {
            if coordinator.controller.session.activeTrackID == secondVersionID { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(coordinator.workspace.items.map(\.id) == [secondItemID])
        #expect(coordinator.currentItemID == secondItemID)
        #expect(coordinator.currentVersionID == secondVersionID)
        #expect(coordinator.controller.session.activeTrackID == secondVersionID)
        #expect(coordinator.controller.session.activeTrackID != firstVersionID)
        #expect(coordinator.controller.runtimeTrackCount == 1)
        #expect(!coordinator.isPlaying)
    }

    @MainActor
    @Test func clearUndoRedoRestoresPausedRuntimeAndFilePosition() async throws {
        let url = try makeTemporaryAudioFile(name: "undo-runtime.wav")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let loader = CoordinatorTestAudioLoader(tracks: [url: makeLoadedTrack(for: url)])
        let coordinator = PlaylistCoordinator(loader: loader)
        let imported = await coordinator.importFiles([url], destination: .playlist)
        let itemID = try #require(imported.first)
        await coordinator.playItem(id: itemID)
        coordinator.pause()
        coordinator.seek(to: 1)
        let versionID = coordinator.currentVersionID
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        #expect(coordinator.clearPlaylist(undoManager: undo))
        undo.endUndoGrouping()
        #expect(coordinator.controller.runtimeTrackCount == 0)

        undo.undo()
        for _ in 0..<100 {
            if coordinator.controller.runtimeTrackCount == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.controller.runtimeTrackCount == 1)
        #expect(coordinator.controller.session.activeTrackID == versionID)
        #expect(coordinator.controller.session.transportPosition == 1)
        #expect(!coordinator.isPlaying)
        #expect(coordinator.errorMessage == nil)

        undo.redo()
        #expect(coordinator.workspace.items.isEmpty)
        #expect(coordinator.controller.runtimeTrackCount == 0)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func organizationPreservesShuffleProgressWhenMembershipIsUnchanged() {
        let ids = [UUID(), UUID(), UUID()]
        var traversal = PlaylistTraversal(itemIDs: ids, shuffleEnabled: true, shuffleProvider: { $0 })
        traversal.reset(currentID: ids[0])
        #expect(traversal.next(from: ids[0]) == ids[1])
        // Renaming or reordering the same items must preserve the cycle.
        traversal.updateItemIDs(ids)
        traversal.updateItemIDs([ids[2], ids[0], ids[1]])
        #expect(traversal.next(from: ids[1]) == ids[2])
        #expect(traversal.next(from: ids[2]) == nil)
    }

    @Test func removingItemPreservesRepeatedHistoryOccurrence() {
        let ids = [UUID(), UUID(), UUID()]
        var traversal = PlaylistTraversal(
            itemIDs: ids, shuffleEnabled: true, repeatMode: .all, shuffleProvider: { $0 }
        )
        traversal.reset(currentID: ids[0])
        #expect(traversal.next(from: ids[0]) == ids[1])
        #expect(traversal.next(from: ids[1]) == ids[2])
        #expect(traversal.next(from: ids[2]) == ids[0])
        traversal.updateItemIDs([ids[0], ids[2]])
        #expect(traversal.previous(from: ids[0]) == ids[2])
    }

    @Test
    func traversalSupportsSequentialRepeatAndManualNext() {
        let first = UUID()
        let second = UUID()
        let third = UUID()

        var sequential = PlaylistTraversal(
            itemIDs: [first, second, third],
            repeatMode: .off,
            shuffleProvider: { $0 }
        )
        sequential.reset(currentID: first)
        #expect(sequential.next(from: first) == second)
        #expect(sequential.next(from: second) == third)
        #expect(sequential.next(from: third) == nil)

        var repeatOne = PlaylistTraversal(
            itemIDs: [first, second],
            repeatMode: .one,
            shuffleProvider: { $0 }
        )
        repeatOne.reset(currentID: first)
        #expect(repeatOne.next(from: first, atNaturalEnd: true) == first)
        #expect(repeatOne.next(from: first) == second)

        var repeatAll = PlaylistTraversal(
            itemIDs: [first, second],
            repeatMode: .all,
            shuffleProvider: { $0 }
        )
        repeatAll.reset(currentID: first)
        #expect(repeatAll.next(from: first) == second)
        #expect(repeatAll.next(from: second, atNaturalEnd: true) == first)
    }

    @Test func disablingShuffleUsesUpdatedOrderAfterGoingBackThroughHistory() {
        let ids = [UUID(), UUID(), UUID()]
        var traversal = PlaylistTraversal(itemIDs: ids, shuffleEnabled: true, shuffleProvider: { $0 })
        traversal.reset(currentID: ids[0])
        #expect(traversal.next(from: ids[0]) == ids[1])
        #expect(traversal.previous(from: ids[1]) == ids[0])
        traversal.updateItemIDs([ids[0], ids[2], ids[1]])
        traversal.setShuffleEnabled(false)
        #expect(traversal.next(from: ids[0]) == ids[2])
    }

    @Test
    func shuffleVisitsEachItemOnceAndPreviousFollowsItsHistory() {
        let first = UUID()
        let second = UUID()
        let third = UUID()
        var traversal = PlaylistTraversal(
            itemIDs: [first, second, third],
            shuffleEnabled: true,
            repeatMode: .off,
            shuffleProvider: { ids in [ids[2], ids[0], ids[1]] }
        )
        traversal.reset()

        let visited = [
            traversal.next(from: nil),
            traversal.next(from: third),
            traversal.next(from: first)
        ]
        #expect(visited.compactMap { $0 } == [third, first, second])
        #expect(Set(visited.compactMap { $0 }) == Set([first, second, third]))
        #expect(traversal.next(from: second) == nil)
        #expect(traversal.previous(from: second) == first)
        #expect(traversal.previous(from: first) == third)
    }

    @MainActor
    @Test
    func importUsesMetadataAndHasNoWorkspaceItemLimit() async {
        let urls = (0..<40).map { index in
            URL(fileURLWithPath: "/tmp/coordinator-import-\(index).wav")
        }
        let tracks = Dictionary(uniqueKeysWithValues: urls.enumerated().map { index, url in
            (
                url,
                LoadedTrack(
                    url: url,
                    displayName: url.lastPathComponent,
                    fileFormatDescription: "WAV",
                    duration: 2,
                    sampleRate: 48_000,
                    channelCount: 2,
                    bitRate: 256_000,
                    title: "Title \(index)",
                    artist: "Artist \(index)",
                    album: "Album \(index)"
                )
            )
        })
        let coordinator = PlaylistCoordinator(
            loader: CoordinatorTestAudioLoader(tracks: tracks)
        )

        let imported = await coordinator.importFiles(urls, destination: .playlist)

        #expect(imported.count == urls.count)
        #expect(coordinator.workspace.items.count == urls.count)
        #expect(coordinator.workspace.items.first?.title == "Title 0")
        #expect(coordinator.workspace.items.first?.versions.first?.metadata.artist == "Artist 0")
        #expect(coordinator.workspace.items.last?.versions.first?.metadata.album == "Album 39")
    }

    @MainActor
    @Test
    func hundredItemWorkspaceLoadsOnlyCurrentItemAndThirtyTwoVersionComparison() async throws {
        let urls = try (0...PlaylistWorkspace.maximumVersionsPerItem).map { index in
            try makeTemporaryAudioFile(name: "scale-\(index).wav", duration: 0.05)
        }
        defer {
            for url in urls {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            }
        }
        let tracks = Dictionary(uniqueKeysWithValues: urls.map { url in
            (url, makeLoadedTrack(for: url, duration: 0.05))
        })
        let versions = urls.map { url in
            PlaylistVersion(
                file: PlaylistWorkspaceStore.makeFileReference(for: url),
                metadata: PlaylistMetadata(
                    title: url.deletingPathExtension().lastPathComponent,
                    duration: 0.05,
                    sampleRate: 44_100,
                    channelCount: 1,
                    fileFormatDescription: "WAV",
                    displayName: url.lastPathComponent
                )
            )
        }
        let comparisonItem = PlaylistItem(
            title: "32 versions",
            versions: Array(versions.prefix(PlaylistWorkspace.maximumVersionsPerItem))
        )
        let comparisonVersionID = try #require(comparisonItem.keyVersion?.id)
        let playlistVersion = try #require(versions.last)
        let playlistItem = PlaylistItem(title: "Playlist item", versions: [playlistVersion])
        let missingItems = (0..<98).map { index in
            PlaylistItem(title: "Inactive \(index)", versions: [makeVersion("inactive-\(index).wav")])
        }
        let workspace = PlaylistWorkspace(items: [comparisonItem, playlistItem] + missingItems)
        let coordinator = PlaylistCoordinator(
            workspace: workspace,
            loader: CoordinatorTestAudioLoader(tracks: tracks)
        )

        await coordinator.playItem(id: playlistItem.id)
        coordinator.pause()
        #expect(coordinator.workspace.items.count == 100)
        #expect(coordinator.controller.runtimeTrackCount == 1)
        #expect(coordinator.controller.session.tracks.map(\.id) == [playlistVersion.id])

        await coordinator.enterComparison(itemID: comparisonItem.id)
        #expect(coordinator.controller.runtimeTrackCount == PlaylistWorkspace.maximumVersionsPerItem)
        #expect(Set(coordinator.controller.session.tracks.map(\.id)) == Set(comparisonItem.versions.map(\.id)))
        #expect(coordinator.runtimeContext?.itemID == comparisonItem.id)

        await coordinator.backToPlaylist()
        #expect(coordinator.controller.runtimeTrackCount == 1)
        #expect(coordinator.controller.session.tracks.map(\.id) == [comparisonVersionID])
        #expect(!coordinator.isPlaying)
    }

    @MainActor
    @Test
    func naturalEndSkipsMissingItemAndContinuesWithNextPlayableItem() async throws {
        let firstURL = try makeTemporaryAudioFile(name: "natural-first.wav", duration: 0.05)
        let thirdURL = try makeTemporaryAudioFile(name: "natural-third.wav", duration: 2)
        defer {
            try? FileManager.default.removeItem(at: firstURL.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: thirdURL.deletingLastPathComponent())
        }
        let firstVersion = PlaylistVersion(
            file: PlaylistWorkspaceStore.makeFileReference(for: firstURL),
            metadata: PlaylistMetadata(
                title: "First", duration: 0.05, sampleRate: 44_100, channelCount: 1,
                fileFormatDescription: "WAV", displayName: firstURL.lastPathComponent
            )
        )
        let missingVersion = makeVersion("missing-middle.wav")
        let thirdVersion = PlaylistVersion(
            file: PlaylistWorkspaceStore.makeFileReference(for: thirdURL),
            metadata: PlaylistMetadata(
                title: "Third", duration: 2, sampleRate: 44_100, channelCount: 1,
                fileFormatDescription: "WAV", displayName: thirdURL.lastPathComponent
            )
        )
        let first = PlaylistItem(title: "First", versions: [firstVersion])
        let missing = PlaylistItem(title: "Missing", versions: [missingVersion])
        let third = PlaylistItem(title: "Third", versions: [thirdVersion])
        let loader = CoordinatorTestAudioLoader(tracks: [
            firstURL: makeLoadedTrack(for: firstURL, duration: 0.05),
            thirdURL: makeLoadedTrack(for: thirdURL)
        ])
        let coordinator = PlaylistCoordinator(
            workspace: PlaylistWorkspace(items: [first, missing, third]),
            loader: loader
        )
        defer { coordinator.pause() }

        await coordinator.playItem(id: first.id)
        for _ in 0..<200 {
            if coordinator.currentItemID == third.id { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(coordinator.workspace.items.map(\.id) == [first.id, missing.id, third.id])
        #expect(coordinator.currentItemID == third.id)
        #expect(coordinator.currentVersionID == thirdVersion.id)
        #expect(coordinator.controller.session.activeTrackID == thirdVersion.id)
        #expect(coordinator.controller.runtimeTrackCount == 1)
        #expect(coordinator.isPlaying)
        #expect(coordinator.errorMessage == nil)
        #expect(coordinator.fileIssues[missingVersion.id]?.error == .failedToOpenFile(missingVersion.file.storedURL))
    }

    @MainActor
    @Test
    func capturedItemDestinationDoesNotRerouteAfterDeletion() async {
        let destinationID = UUID()
        let destination = PlaylistItem(
            id: destinationID,
            title: "Destination",
            versions: [makeVersion("destination.wav")]
        )
        let importedURL = URL(fileURLWithPath: "/tmp/coordinator-delayed.wav")
        let gate = CoordinatorLoadGate()
        let loader = CoordinatorTestAudioLoader(
            tracks: [importedURL: makeLoadedTrack(for: importedURL)],
            gate: gate
        )
        let coordinator = PlaylistCoordinator(
            workspace: PlaylistWorkspace(items: [destination]),
            loader: loader
        )
        let importTask = Task { @MainActor in
            await coordinator.importFiles(
                [importedURL],
                destination: .item(destinationID)
            )
        }

        await gate.waitUntilStarted()
        #expect(coordinator.removeItem(destinationID))
        await gate.release()
        let importedIDs = await importTask.value

        #expect(importedIDs.isEmpty)
        #expect(coordinator.workspace.items.isEmpty)
        #expect(coordinator.errorMessage?.contains("was not found") == true)
    }

    @MainActor
    @Test
    func organizationMutationsAreAtomicAndVersionReorderUsesStableIDs() {
        let first = makeVersion("first.wav")
        let second = makeVersion("second.wav")
        let item = PlaylistItem(
            title: "Song",
            versions: [first, second]
        )
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [item]))
        let before = coordinator.workspace

        #expect(!coordinator.removeVersions([first.id, UUID()]))
        #expect(coordinator.workspace == before)
        #expect(coordinator.errorMessage != nil)

        #expect(coordinator.reorderVersion(second.id, before: first.id))
        #expect(coordinator.workspace.items[0].versions.map(\.id) == [second.id, first.id])
    }

    @MainActor
    @Test
    func addingToAFullComparisonShowsTheLimitAndKeepsItsVersions() async throws {
        let limit = PlaylistWorkspace.maximumVersionsPerItem
        let item = PlaylistItem(title: "Full", versions: (0..<limit).map { makeVersion("full-\($0).wav") })
        let before = PlaylistWorkspace(items: [item])
        let url = try makeTemporaryAudioFile(name: "overflow.wav", duration: 0.05)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let coordinator = PlaylistCoordinator(
            workspace: before,
            loader: CoordinatorTestAudioLoader(tracks: [url: makeLoadedTrack(for: url, duration: 0.05)])
        )
        await coordinator.enterComparison(itemID: item.id)
        let comparison = coordinator.snapshotForPersistence()
        let context = coordinator.runtimeContext

        let imported = await coordinator.importFiles([url], destination: coordinator.captureImportDestination())

        #expect(imported.isEmpty)
        #expect(coordinator.mode == .comparison(itemID: item.id))
        #expect(coordinator.snapshotForPersistence() == comparison)
        #expect(coordinator.runtimeContext == context)
        #expect(coordinator.versionLimitAlert == .comparison(limit: limit))
        coordinator.dismissVersionLimitAlert()
        #expect(coordinator.versionLimitAlert == nil)
    }

    @MainActor
    @Test func mixedGroupOverLimitLeavesEveryItemAndUndoUnchanged() {
        let destination = PlaylistItem(title: "Destination", versions: (0..<31).map { makeVersion("dest-\($0).wav") })
        let first = makeVersion("loose-one.wav")
        let second = makeVersion("loose-two.wav")
        let source = PlaylistItem(title: "Source", versions: [first, second])
        let before = PlaylistWorkspace(items: [destination, source])
        let coordinator = PlaylistCoordinator(workspace: before)
        let undo = UndoManager()
        let result = coordinator.groupItems([destination.id], looseVersionIDs: [first.id, second.id], undoManager: undo)
        #expect(result == nil)
        #expect(coordinator.workspace == before)
        #expect(!undo.canUndo)
        #expect(coordinator.errorMessage != nil)
        #expect(coordinator.versionLimitAlert == .group(limit: PlaylistWorkspace.maximumVersionsPerItem))
    }

    @MainActor
    @Test func moveCommandsFollowTheCurrentSelectionAndRespectEachRowsSiblings() {
        let a = PlaylistItem(title: "A", versions: ["a", "b", "c"].map { makeVersion("\($0).wav") })
        let b = PlaylistItem(title: "B", versions: [makeVersion("d.wav")])
        let c = PlaylistItem(title: "C", versions: [makeVersion("e.wav")])
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [a, b, c]))
        let presentation = PlaylistPresentationState()
        let undo = UndoManager()
        undo.groupsByEvent = false
        let context = PlaylistCommandContext(coordinator: coordinator, presentation: presentation, undoManager: undo)

        #expect(!PlaylistOrganizationAvailability(context).canMoveUp)
        let moved: Set<PlaylistRowID> = [.item(b.id), .item(c.id), .version(a.versions[1].id)]
        presentation.selection = moved
        #expect(PlaylistOrganizationAvailability(context).canMoveUp)
        undo.beginUndoGrouping()
        context.moveSelection(.up)
        undo.endUndoGrouping()
        #expect(coordinator.workspace.items.map(\.id) == [b.id, c.id, a.id])
        #expect(coordinator.workspace.items.last?.versions.map(\.id) ==
                [a.versions[1].id, a.versions[0].id, a.versions[2].id])
        // Reordering versions moves the derived key with the order.
        #expect(coordinator.workspace.items.last?.keyVersion?.id == a.versions[1].id)
        #expect(!PlaylistOrganizationAvailability(context).canMoveUp)
        #expect(PlaylistOrganizationAvailability(context).canMoveDown)
        #expect(coordinator.rowMoveRevision == 1)
        #expect(coordinator.movedPlaylistRows == moved)
        presentation.selection = []
        undo.undo()
        #expect(coordinator.workspace.items == [a, b, c])
        #expect(coordinator.rowMoveRevision == 2)
        #expect(coordinator.movedPlaylistRows == moved)
        undo.redo()
        #expect(coordinator.workspace.items.map(\.id) == [b.id, c.id, a.id])
        #expect(coordinator.workspace.items.last?.keyVersion?.id == a.versions[1].id)
        #expect(coordinator.rowMoveRevision == 3)
        #expect(coordinator.movedPlaylistRows == moved)
    }

    @MainActor
    @Test(arguments: [false, true])
    func compareMoveFollowsTheActiveLaneAndKeepsTheRuntime(blind: Bool) async throws {
        let urls = try ["move-a.wav", "move-b.wav"].map { try makeTemporaryAudioFile(name: $0) }
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        let versions = urls.map { makePlaylistVersion(url: $0, title: $0.lastPathComponent) }
        let item = PlaylistItem(title: "Pair", versions: versions)
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [item]))
        await coordinator.enterComparison(itemID: item.id)
        if blind {
            coordinator.controller.setBlindListeningMode(true) { Array($0.reversed()) }
        }
        coordinator.play()
        defer { coordinator.pause() }
        let context = coordinator.runtimeContext
        let activeID = coordinator.controller.session.activeTrackID
        let displayedOrder = coordinator.controller.session.tracks.map(\.id)

        #expect(!coordinator.canMoveActiveComparisonVersion(.up))
        #expect(coordinator.canMoveActiveComparisonVersion(.down))
        coordinator.moveActiveComparisonVersion(.down, undoManager: nil)

        #expect(coordinator.controller.session.tracks.map(\.id) == Array(displayedOrder.reversed()))
        #expect(coordinator.controller.session.activeTrackID == activeID)
        #expect(coordinator.runtimeContext == context)
        #expect(coordinator.isPlaying)
        #expect(coordinator.canMoveActiveComparisonVersion(.up))
        #expect(!coordinator.canMoveActiveComparisonVersion(.down))
        #expect(coordinator.workspace.items.first?.versions.map(\.id) ==
                (blind ? versions.map(\.id) : Array(versions.map(\.id).reversed())))
    }

    @MainActor
    @Test(arguments: [false, true])
    func comparisonDragReordersTheLoadedLanesAtCommit(blind: Bool) async throws {
        let urls = try ["drag-a.wav", "drag-b.wav", "drag-c.wav"].map { try makeTemporaryAudioFile(name: $0) }
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        let versions = urls.map { makePlaylistVersion(url: $0, title: $0.lastPathComponent) }
        let ids = versions.map(\.id)
        let item = PlaylistItem(title: "Compare", versions: versions)
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [item]))
        let controller = coordinator.controller
        await coordinator.enterComparison(itemID: item.id)
        if blind { controller.setBlindListeningMode(true) { Array($0.reversed()) } }
        coordinator.seek(to: 1)
        let context = try #require(coordinator.runtimeContext)
        let activeVersion = controller.session.activeTrackID
        let position = coordinator.snapshotForPersistence().listeningState?.filePosition
        let displayed = controller.session.tracks.map(\.id)

        #expect(coordinator.reorderComparisonVersion(displayed[0], before: displayed[2]))
        #expect(controller.session.tracks.map(\.id) == [displayed[1], displayed[0], displayed[2]])
        #expect(coordinator.workspace.items[0].versions.map(\.id) ==
                (blind ? [ids[2], ids[0], ids[1]] : [ids[1], ids[0], ids[2]]))
        #expect(coordinator.runtimeContext == context)
        #expect(controller.runtimeContext == context)
        #expect(controller.session.activeTrackID == activeVersion)
        #expect(coordinator.snapshotForPersistence().listeningState?.filePosition == position)
    }

    @MainActor
    @Test func compareRemovesVersionsWithoutClearingTheSurvivingRuntime() async throws {
        let urls = try (0..<4).map { try makeTemporaryAudioFile(name: "compare-remove-\($0).wav", duration: 6) }
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        let versions = urls.map { makePlaylistVersion(url: $0, title: $0.lastPathComponent, duration: 6) }
        let ids = versions.map(\.id)
        let item = PlaylistItem(title: "Compare", versions: versions)
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [item]))
        let controller = coordinator.controller
        await coordinator.enterComparison(itemID: item.id)
        let context = try #require(coordinator.runtimeContext)
        coordinator.play()
        defer { coordinator.pause() }
        try #require(coordinator.isPlaying)

        #expect(coordinator.removeVersion(ids[3]))
        #expect(controller.session.tracks.map(\.id) == Array(ids.prefix(3)))
        #expect(coordinator.isPlaying)
        #expect(coordinator.activeComparisonVersionID == ids[0])

        // The same entry point as repeated Delete presses, with no yield
        // between commands. Each press can see the next active lane.
        let first = try #require(coordinator.activeComparisonVersionID)
        #expect(coordinator.removeVersion(first))
        #expect(controller.session.tracks.map(\.id) == Array(ids[1...2]))
        #expect(controller.session.isPlayable)
        #expect(!coordinator.isPlaying)
        #expect(coordinator.activeComparisonVersionID == ids[1])
        #expect(controller.displayTransportPosition() == 0)
        coordinator.setOffset(ids[2], seconds: 0.25)
        let second = try #require(coordinator.activeComparisonVersionID)
        #expect(coordinator.removeVersion(second))
        #expect(controller.session.tracks.map(\.id) == [ids[2]])
        #expect(controller.session.isPlayable)
        #expect(coordinator.currentVersionID == ids[2])
        #expect(controller.displayTransportPosition() == 0.25)
        #expect(coordinator.runtimeTrackCount == 1)
        #expect(controller.runtimeContext == context)
        #expect(coordinator.runtimeContext == context)
        #expect(coordinator.mode == .comparison(itemID: item.id))

        #expect(coordinator.removeVersion(ids[2]))
        #expect(coordinator.mode == .playlist)
        #expect(controller.session.tracks.isEmpty)
    }

    @MainActor
    @Test func separateCommandsSelectResultingTracksInPlace() {
        let versions = ["first", "second", "third", "fourth", "fifth"].map { makeVersion("\($0).wav") }
        let item = PlaylistItem(title: "Song", versions: versions)
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [item]))
        let presentation = PlaylistPresentationState()
        let context = PlaylistCommandContext(coordinator: coordinator, presentation: presentation, undoManager: nil)
        presentation.expanded = [item.id]

        presentation.selection = [.version(versions[1].id)]
        #expect(context.canSeparate)
        context.separate()
        let partial = coordinator.workspace.items
        #expect(partial.map { $0.versions.map(\.id) } ==
                [[versions[0].id, versions[2].id, versions[3].id, versions[4].id], [versions[1].id]])
        #expect(presentation.selection == [.item(partial[1].id)])
        #expect(!context.canSeparate)

        presentation.selection = [.version(versions[2].id), .version(versions[4].id)]
        context.separate()
        let multiple = coordinator.workspace.items
        #expect(multiple.map { $0.versions.map(\.id) } ==
                [[versions[0].id, versions[3].id], [versions[2].id], [versions[4].id], [versions[1].id]])
        #expect(presentation.selection == [.item(multiple[1].id), .item(multiple[2].id)])

        presentation.selection = [.item(item.id), .version(versions[3].id)]
        context.separate()
        let complete = coordinator.workspace.items
        #expect(complete.map { $0.versions.map(\.id) } ==
                [[versions[0].id], [versions[3].id], [versions[2].id], [versions[4].id], [versions[1].id]])
        #expect(presentation.selection == [.item(complete[0].id), .item(complete[1].id)])
        #expect(!context.canSeparate)
    }

    @MainActor
    @Test func groupUsesTheSelectedTrackAndOnlyTheSelectedLooseVersionsAndCollapsesTheGroup() {
        let target = PlaylistItem(title: "Target", versions: ["a", "b"].map { makeVersion("\($0).wav") })
        let source = PlaylistItem(title: "Source", versions: ["c", "d"].map { makeVersion("\($0).wav") })
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [target, source]))
        let presentation = PlaylistPresentationState()
        let context = PlaylistCommandContext(coordinator: coordinator, presentation: presentation, undoManager: nil)

        presentation.expanded = [target.id, source.id]
        presentation.selection = [.item(target.id), .version(target.versions[1].id)]
        #expect(!context.canGroup)
        presentation.selection.insert(.version(source.versions[0].id))
        #expect(context.canGroup)
        context.group()

        #expect(coordinator.workspace.items.map(\.id) == [target.id, source.id])
        #expect(coordinator.workspace.items[0].versions == target.versions + [source.versions[0]])
        #expect(coordinator.workspace.items[1].versions == [source.versions[1]])
        #expect(presentation.selection == [.item(target.id)])
        #expect(presentation.expanded == [source.id])
        #expect(!context.canGroup)
    }

    @MainActor
    @Test func dragSeparationAndPlacementUndoTogether() throws {
        let versions = ["a", "b", "c"].map { makeVersion("\($0).wav") }
        let source = PlaylistItem(title: "Source", versions: versions)
        let before = PlaylistWorkspace(items: [source])
        let coordinator = PlaylistCoordinator(workspace: before)
        let undo = UndoManager()
        let ids = [versions[1].id, versions[0].id]
        #expect(coordinator.separateVersions(ids, placement: .beforeItem(UUID()), undoManager: undo) == nil)
        #expect(coordinator.workspace == before)
        #expect(!undo.canUndo)
        let created = try #require(coordinator.separateVersions(ids, placement: .beforeItem(source.id), undoManager: undo))
        #expect(coordinator.workspace.items.map(\.id) == created + [source.id])
        #expect(coordinator.workspace.items.flatMap { $0.versions.map(\.id) } == ids + [versions[2].id])
        undo.undo()
        #expect(coordinator.workspace == before)
        #expect(!undo.canUndo)
    }

    @MainActor
    @Test
    func undoAndRedoRestoreWorkspaceSnapshots() {
        let item = PlaylistItem(title: "Original", versions: [makeVersion("undo.wav")])
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [item]))
        let undoManager = UndoManager()

        #expect(coordinator.renameItem(item.id, to: "Renamed", undoManager: undoManager))
        #expect(coordinator.workspace.items[0].title == "Renamed")
        undoManager.undo()
        #expect(coordinator.workspace.items[0].title == "Original")
        undoManager.redo()
        #expect(coordinator.workspace.items[0].title == "Renamed")
    }

    @MainActor
    @Test
    func locatingFileRetainsVersionIdentityAndClearsDownloadOwnership() async {
        let versionID = UUID()
        let missingURL = URL(fileURLWithPath: "/tmp/coordinator-missing.wav")
        let replacementURL = URL(fileURLWithPath: "/tmp/coordinator-replacement.wav")
        let version = PlaylistVersion(
            id: versionID,
            file: PlaylistFileReference(
                storedURL: missingURL,
                isWorkspaceOwned: true
            ),
            metadata: PlaylistMetadata(
                duration: 1,
                sampleRate: 44_100,
                channelCount: 1,
                fileFormatDescription: "WAV",
                displayName: "missing.wav"
            )
        )
        let item = PlaylistItem(id: UUID(), title: "Song", versions: [version])
        let loader = CoordinatorTestAudioLoader(
            tracks: [replacementURL: makeLoadedTrack(for: replacementURL, title: "Repaired")]
        )
        let coordinator = PlaylistCoordinator(
            workspace: PlaylistWorkspace(items: [item]),
            loader: loader
        )

        await coordinator.locateFile(versionID: versionID, url: replacementURL)

        let repaired = coordinator.workspace.allVersions.first { $0.id == versionID }
        #expect(repaired?.id == versionID)
        #expect(repaired?.file.storedURL == replacementURL)
        #expect(repaired?.file.isWorkspaceOwned == false)
        #expect(repaired?.metadata.title == "Repaired")
        #expect(coordinator.errorMessage == nil)
    }

    @MainActor
    @Test
    func leavingCompareKeepsTheAudibleVersionCurrentWithoutChangingTheKey() async throws {
        let firstURL = try makeTemporaryAudioFile(name: "coordinator-first.wav")
        let secondURL = try makeTemporaryAudioFile(name: "coordinator-second.wav")
        defer {
            try? FileManager.default.removeItem(at: firstURL.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: secondURL.deletingLastPathComponent())
        }

        let firstID = UUID()
        let secondID = UUID()
        let firstTrack = makeLoadedTrack(for: firstURL)
        let secondTrack = makeLoadedTrack(for: secondURL)
        let firstVersion = PlaylistVersion(
            id: firstID,
            file: PlaylistWorkspaceStore.makeFileReference(for: firstURL),
            metadata: PlaylistMetadata(
                title: "First",
                duration: firstTrack.duration,
                sampleRate: firstTrack.sampleRate,
                channelCount: firstTrack.channelCount,
                fileFormatDescription: firstTrack.fileFormatDescription,
                displayName: firstTrack.displayName
            )
        )
        let secondVersion = PlaylistVersion(
            id: secondID,
            file: PlaylistWorkspaceStore.makeFileReference(for: secondURL),
            metadata: PlaylistMetadata(
                title: "Second",
                duration: secondTrack.duration,
                sampleRate: secondTrack.sampleRate,
                channelCount: secondTrack.channelCount,
                fileFormatDescription: secondTrack.fileFormatDescription,
                displayName: secondTrack.displayName
            )
        )
        let item = PlaylistItem(
            id: UUID(),
            title: "Song",
            versions: [firstVersion, secondVersion],
            comparison: PlaylistComparisonConfiguration(
                repeatMode: .one,
                loopRegion: LoopRegion(start: 0.5, end: 1.5),
                isBlindListeningModeEnabled: true,
                visibleStart: 0.25,
                visibleSpan: 1.25
            )
        )
        let loader = CoordinatorTestAudioLoader(
            tracks: [firstURL: firstTrack, secondURL: secondTrack]
        )
        let controller = PlaybackController(loader: loader)
        let coordinator = PlaylistCoordinator(
            workspace: PlaylistWorkspace(items: [item]),
            controller: controller,
            loader: loader
        )

        await coordinator.playItem(id: item.id, versionID: firstID)
        #expect(coordinator.mode == .playlist)
        #expect(controller.session.activeTrackID == firstID)
        #expect(coordinator.isPlaying)

        coordinator.pause()
        coordinator.seek(to: 1)
        await coordinator.enterComparison(itemID: item.id)
        #expect(coordinator.mode == .comparison(itemID: item.id))
        #expect(controller.session.isBlindListeningModeEnabled)
        #expect(controller.session.loopRegion == LoopRegion(start: 0.5, end: 1.5))
        #expect(controller.visibleStart == 0.25)
        #expect(controller.visibleSpan == 1.25)
        #expect(controller.session.activeTrackID == firstID)
        controller.selectActiveTrack(secondID)
        await coordinator.backToPlaylist()
        #expect(coordinator.mode == .playlist)
        // The audible version stays the current version, at its file time,
        // but is not stored as the key: the key is still the first version.
        #expect(controller.session.activeTrackID == secondID)
        #expect(coordinator.currentVersionID == secondID)
        #expect(coordinator.workspace.listeningState?.versionID == secondID)
        #expect(coordinator.workspace.items[0].versions.map(\.id) == [firstID, secondID])
        #expect(coordinator.workspace.items[0].keyVersion?.id == firstID)

        // Resuming keeps the current version; playing the track from its
        // row plays the key.
        coordinator.play()
        #expect(controller.session.activeTrackID == secondID)
        coordinator.pause()
        await coordinator.playItem(id: item.id)
        #expect(controller.session.activeTrackID == firstID)
        coordinator.pause()
    }

    @MainActor
    @Test func playingAVersionRowRestartsItWithoutChangingTheKeyVersion() async throws {
        let firstURL = try makeTemporaryAudioFile(name: "key.wav")
        let secondURL = try makeTemporaryAudioFile(name: "alternate.wav")
        defer {
            try? FileManager.default.removeItem(at: firstURL.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: secondURL.deletingLastPathComponent())
        }
        let key = makePlaylistVersion(url: firstURL, title: "Key")
        let alternate = makePlaylistVersion(url: secondURL, title: "Alternate")
        let item = PlaylistItem(title: "Track", versions: [key, alternate])
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [item]))
        defer { coordinator.pause() }

        await coordinator.playItem(id: item.id, versionID: alternate.id, fromBeginning: true)
        coordinator.pause()
        coordinator.seek(to: 1)
        #expect(coordinator.controller.session.transportPosition == 1)

        await coordinator.playItem(id: item.id, versionID: alternate.id, fromBeginning: true)
        #expect(coordinator.isPlaying)
        #expect(coordinator.currentVersionID == alternate.id)
        #expect(coordinator.workspace.listeningState?.filePosition ?? 1 < 0.5)
        #expect(coordinator.workspace.items.first?.keyVersion?.id == key.id)

        await coordinator.playItem(id: item.id)
        #expect(coordinator.currentVersionID == key.id)
    }

    @MainActor
    @Test
    func restoreKeepsMissingWorkspaceAndDoesNotCreateRuntimeTracks() async throws {
        let version = makeVersion("restore-missing.wav")
        let itemID = UUID()
        let workspace = PlaylistWorkspace(
            items: [PlaylistItem(id: itemID, title: "Restore", versions: [version])],
            listeningState: PlaylistListeningState(
                itemID: itemID,
                versionID: version.id
            )
        )
        let coordinator = PlaylistCoordinator()

        try await coordinator.restoreWorkspace(workspace)

        #expect(coordinator.workspace == workspace)
        #expect(coordinator.runtimeTrackCount == 0)
        #expect(coordinator.controller.session.tracks.isEmpty)
        #expect(coordinator.errorMessage == nil)
        #expect(coordinator.fileIssues[version.id]?.error == .failedToOpenFile(version.file.storedURL))
    }

    @MainActor
    @Test
    func snapshotForPersistenceDoesNotChangeWorkspaceWithoutRuntime() {
        let version = makeVersion("snapshot.wav")
        let item = PlaylistItem(title: "Snapshot", versions: [version])
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [item]))
        let before = coordinator.workspace

        let snapshot = coordinator.snapshotForPersistence()

        #expect(snapshot == before)
        #expect(coordinator.workspace == before)
    }

    @MainActor
    @Test
    func forcedComparisonImportGroupsDroppedFilesAndOpensCompare() async throws {
        let firstURL = try makeTemporaryAudioFile(name: "first.wav")
        defer { try? FileManager.default.removeItem(at: firstURL.deletingLastPathComponent()) }
        let secondURL = try makeTemporaryAudioFile(name: "second.wav")
        defer { try? FileManager.default.removeItem(at: secondURL.deletingLastPathComponent()) }
        let existing = PlaylistItem(title: "Existing", versions: [makeVersion("existing.wav")])
        let coordinator = PlaylistCoordinator(
            workspace: PlaylistWorkspace(items: [existing]),
            loader: CoordinatorTestAudioLoader(tracks: [
                firstURL: makeLoadedTrack(for: firstURL, title: "First Song"),
                secondURL: makeLoadedTrack(for: secondURL, title: "Unrelated Song")
            ])
        )

        let imported = await coordinator.importFiles(
            [secondURL, firstURL], destination: .newComparison, automaticGroupingMode: .off
        )

        let itemID = try #require(imported.first)
        #expect(coordinator.workspace.items.map(\.id) == [existing.id, itemID])
        #expect(coordinator.workspace.items.last?.versions.map(\.metadata.title) == ["Unrelated Song", "First Song"])
        #expect(coordinator.mode == .comparison(itemID: itemID))
        #expect(coordinator.runtimeTrackCount == 2)
        #expect(!coordinator.isPlaying)
    }

    @MainActor
    @Test
    func forcedComparisonImportOpensOneFileAndAcceptsMoreVersions() async throws {
        let firstURL = try makeTemporaryAudioFile(name: "single.wav")
        defer { try? FileManager.default.removeItem(at: firstURL.deletingLastPathComponent()) }
        let secondURL = try makeTemporaryAudioFile(name: "additional.wav")
        defer { try? FileManager.default.removeItem(at: secondURL.deletingLastPathComponent()) }
        let coordinator = PlaylistCoordinator()

        let imported = await coordinator.importFiles([firstURL], destination: .newComparison)
        let itemID = try #require(imported.first)
        #expect(coordinator.mode == .comparison(itemID: itemID))
        #expect(coordinator.runtimeTrackCount == 1)

        let appended = await coordinator.importFiles([secondURL])
        #expect(appended == [itemID])
        #expect(coordinator.workspace.items.map(\.versions.count) == [2])
        try await waitFor { coordinator.runtimeTrackCount == 2 }
    }

    @MainActor
    @Test
    func automaticImportGroupsTwoPairsAndUndoesAsOneTransaction() async {
        let urls = ["song-a-master.wav", "song-a-mp3.wav", "song-b-master.wav", "song-b-mp3.wav"]
            .map { URL(fileURLWithPath: "/tmp/\(UUID().uuidString)-\($0)") }
        let titles = ["Song A", "Song A (Remastered 2020)", "Song B", "Song B (Stereo Mix)"]
        let tracks = Dictionary(uniqueKeysWithValues: urls.enumerated().map { index, url in
            (url, makeLoadedTrack(for: url, title: titles[index], artist: "Artist"))
        })
        let coordinator = PlaylistCoordinator(loader: CoordinatorTestAudioLoader(tracks: tracks))
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        undoManager.beginUndoGrouping()

        let imported = await coordinator.importFiles(
            urls,
            destination: .playlist,
            automaticGroupingMode: .automatic,
            undoManager: undoManager
        )
        undoManager.endUndoGrouping()

        #expect(imported.count == 2)
        #expect(coordinator.workspace.items.map(\.versions.count) == [2, 2])
        undoManager.undo()
        #expect(coordinator.workspace.items.isEmpty)
    }

    @MainActor
    @Test
    func separateAlbumImportsUseTheSameGroupingRules() async {
        let urls = ["album-one-a.wav", "album-one-b.wav", "album-two-b.wav", "album-two-a.wav"]
            .map { URL(fileURLWithPath: "/tmp/\(UUID().uuidString)-\($0)") }
        let titles = ["Song A", "Song B", "Song B (Remastered)", "Song A (Stereo Mix)"]
        let tracks = Dictionary(uniqueKeysWithValues: urls.enumerated().map { index, url in
            (url, makeLoadedTrack(for: url, title: titles[index], artist: "Artist"))
        })
        let coordinator = PlaylistCoordinator(loader: CoordinatorTestAudioLoader(tracks: tracks))

        _ = await coordinator.importFiles(
            Array(urls[0...1]), destination: .playlist,
            automaticGroupingMode: .automatic
        )
        _ = await coordinator.importFiles(
            Array(urls[2...3]), destination: .playlist,
            automaticGroupingMode: .automatic
        )

        #expect(coordinator.workspace.items.count == 2)
        #expect(coordinator.workspace.items.map(\.versions.count) == [2, 2])
        #expect(coordinator.workspace.items[0].versions.map(\.metadata.title) == ["Song A", "Song A (Stereo Mix)"])
        #expect(coordinator.workspace.items[1].versions.map(\.metadata.title) == ["Song B", "Song B (Remastered)"])
    }

    @MainActor
    @Test
    func automaticImportCanBeDisabled() async {
        let firstURL = URL(fileURLWithPath: "/tmp/\(UUID().uuidString)-mix.wav")
        let secondURL = URL(fileURLWithPath: "/tmp/\(UUID().uuidString)-edit.wav")
        let tracks = [
            firstURL: makeLoadedTrack(for: firstURL, title: "Example Song", artist: "Artist"),
            secondURL: makeLoadedTrack(for: secondURL, title: "Example Song", artist: "Artist")
        ]
        let disabled = PlaylistCoordinator(loader: CoordinatorTestAudioLoader(tracks: tracks))
        let automatic = PlaylistCoordinator(loader: CoordinatorTestAudioLoader(tracks: tracks))

        await disabled.importFiles(
            [firstURL, secondURL], destination: .playlist,
            automaticGroupingMode: .off
        )
        await automatic.importFiles(
            [firstURL, secondURL], destination: .playlist,
            automaticGroupingMode: .automatic
        )

        #expect(disabled.workspace.items.map(\.versions.count) == [1, 1])
        #expect(automatic.workspace.items.map(\.versions.count) == [2])
    }

    @MainActor
    @Test
    func filenameFallbackGroupsUntaggedTracks() async {
        let directory = "/tmp/\(UUID().uuidString)"
        let urls = [
            URL(fileURLWithPath: "\(directory)/01 - Artist - Example Song (Remastered 2020).wav"),
            URL(fileURLWithPath: "\(directory)/Artist - Example Song.mp3")
        ]
        let coordinator = PlaylistCoordinator(
            loader: CoordinatorTestAudioLoader(
                tracks: Dictionary(uniqueKeysWithValues: urls.map { ($0, makeLoadedTrack(for: $0)) })
            )
        )

        let imported = await coordinator.importFiles(
            urls, destination: .playlist,
            automaticGroupingMode: .automatic
        )

        #expect(imported.count == 1)
        #expect(coordinator.workspace.items.map(\.versions.count) == [2])
    }

    @MainActor
    @Test
    func uniqueExistingMatchAppendsWithoutInterruptingThePlaylist() async throws {
        let existingURL = try makeTemporaryAudioFile(name: "existing-master.wav")
        let unrelatedURL = try makeTemporaryAudioFile(name: "unrelated.wav")
        let incomingURL = try makeTemporaryAudioFile(name: "existing-mp3.wav")
        defer {
            try? FileManager.default.removeItem(at: existingURL.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: unrelatedURL.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: incomingURL.deletingLastPathComponent())
        }
        let existingVersion = makePlaylistVersion(url: existingURL, title: "Existing", artist: "Artist")
        let unrelatedVersion = makePlaylistVersion(url: unrelatedURL, title: "Unrelated", artist: "Artist")
        let target = PlaylistItem(title: "Existing", versions: [existingVersion])
        let unrelated = PlaylistItem(title: "Unrelated", versions: [unrelatedVersion])
        let tracks = [
            existingURL: makeLoadedTrack(for: existingURL, title: "Existing", artist: "Artist"),
            unrelatedURL: makeLoadedTrack(for: unrelatedURL, title: "Unrelated", artist: "Artist"),
            incomingURL: makeLoadedTrack(
                for: incomingURL, title: "Existing (Live 2019.11.12 Colosseum)", artist: "Another Artist", duration: 120
            )
        ]
        let coordinator = PlaylistCoordinator(
            workspace: PlaylistWorkspace(items: [target, unrelated]),
            loader: CoordinatorTestAudioLoader(tracks: tracks)
        )
        defer { coordinator.pause() }

        let imported = await coordinator.importFiles(
            [incomingURL], destination: .playlist,
            automaticGroupingMode: .automatic
        )

        #expect(imported == [target.id])
        #expect(coordinator.workspace.items[0].versions.count == 2)
        #expect(coordinator.workspace.items[1].versions.count == 1)
        #expect(coordinator.mode == .playlist)
        #expect(coordinator.controller.runtimeTrackCount == 0)
    }

    @MainActor
    @Test(arguments: [false, true])
    func singleGroupedItemInAnEmptyPlaylistOpensComparison(alignOnOpen: Bool) async throws {
        let firstURL = try makeTemporaryAudioFile(name: "single-group-first.wav")
        let secondURL = try makeTemporaryAudioFile(name: "single-group-second.wav")
        defer {
            try? FileManager.default.removeItem(at: firstURL.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: secondURL.deletingLastPathComponent())
        }
        let loader = CoordinatorTestAudioLoader(tracks: [
            firstURL: makeLoadedTrack(for: firstURL, title: "Single Group", artist: "Artist"),
            secondURL: makeLoadedTrack(for: secondURL, title: "Single Group (Stereo Mix)", artist: "Artist")
        ])
        let coordinator = PlaylistCoordinator(loader: loader)
        let settings = AppSettings(defaults: InMemoryAppSettingsDefaults())
        settings.alignTracksOnOpen = alignOnOpen
        coordinator.controller.settings = settings
        defer { coordinator.pause() }

        let imported = await coordinator.importFiles(
            [firstURL, secondURL], destination: .playlist,
            automaticGroupingMode: .automatic
        )

        let itemID = try #require(imported.first)
        #expect(imported.count == 1)
        #expect(coordinator.mode == .comparison(itemID: itemID))
        #expect(coordinator.controller.runtimeTrackCount == 2)
        #expect((coordinator.controller.isAligning || coordinator.controller.alignmentOutcome != nil) == alignOnOpen)
    }

    @MainActor
    @Test
    func hiddenPlaylistBlocksModeNavigationAndImportAutoEntry() async throws {
        let firstURL = try makeTemporaryAudioFile(name: "hidden-playlist-first.wav")
        let secondURL = try makeTemporaryAudioFile(name: "hidden-playlist-second.wav")
        defer {
            try? FileManager.default.removeItem(at: firstURL.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: secondURL.deletingLastPathComponent())
        }
        let loader = CoordinatorTestAudioLoader(tracks: [
            firstURL: makeLoadedTrack(for: firstURL, title: "Single Group", artist: "Artist"),
            secondURL: makeLoadedTrack(for: secondURL, title: "Single Group (Stereo Mix)", artist: "Artist")
        ])
        let coordinator = PlaylistCoordinator(loader: loader)
        let settings = AppSettings(defaults: InMemoryAppSettingsDefaults())
        coordinator.controller.settings = settings
        settings.windowVisibility.toggle(.playlist)

        let imported = await coordinator.importFiles([firstURL, secondURL], destination: .playlist)
        let itemID = try #require(imported.first)
        #expect(coordinator.workspace.items.first?.versions.count == 2)
        #expect(coordinator.mode == .playlist)
        await coordinator.enterComparison(itemID: itemID)
        #expect(coordinator.mode == .playlist)

        settings.windowVisibility.toggle(.playlist)
        await coordinator.enterComparison(itemID: itemID)
        #expect(coordinator.mode == .comparison(itemID: itemID))

        settings.windowVisibility.toggle(.playlist)
        let context = coordinator.runtimeContext
        await coordinator.backToPlaylist()
        #expect(coordinator.mode == .comparison(itemID: itemID))
        #expect(coordinator.runtimeContext == context)

        settings.windowVisibility.toggle(.playlist)
        await coordinator.backToPlaylist()
        #expect(coordinator.mode == .playlist)
    }

    @MainActor
    @Test
    func comparingAGroupWithAMissingFileKeepsPlayback() async throws {
        let url = try makeTemporaryAudioFile(name: "playing.wav")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let version = makePlaylistVersion(url: url, title: "Playing")
        let playing = PlaylistItem(title: "Playing", versions: [version])
        let missing = PlaylistItem(title: "Missing", versions: [makeVersion("missing.wav")])
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [missing, playing]))
        await coordinator.playItem(id: playing.id)
        try #require(coordinator.isPlaying)
        defer { coordinator.pause() }

        let group = coordinator.groupItems([missing.id, playing.id])
        #expect(group == missing.id)
        try await waitFor { coordinator.runtimeContext?.itemID == missing.id }
        await coordinator.enterComparison(itemID: missing.id)
        // Compare opens; the missing version is a silent lane, and the
        // playing version stays audible.
        #expect(coordinator.mode == .comparison(itemID: missing.id))
        #expect(coordinator.runtimeContext?.itemID == missing.id)
        #expect(coordinator.controller.session.activeTrackID == version.id)
        #expect(coordinator.controller.session.tracks.map(\.loadedTrack.isMissing) == [true, false])
        #expect(coordinator.controller.runtimeTrackCount == 1)
        #expect(coordinator.isPlaying)
        #expect(coordinator.errorMessage == nil)
    }

    @MainActor
    @Test
    func cancellingDuringMetadataLoadingPreventsTheAtomicCommit() async {
        let urls = ["cancel-a.wav", "cancel-b.wav"].map {
            URL(fileURLWithPath: "/tmp/\(UUID().uuidString)-\($0)")
        }
        let gate = CoordinatorLoadGate()
        let coordinator = PlaylistCoordinator(
            loader: CoordinatorTestAudioLoader(
                tracks: Dictionary(uniqueKeysWithValues: urls.map { ($0, makeLoadedTrack(for: $0)) }),
                gate: gate
            )
        )
        let task = Task { @MainActor in
            await coordinator.importFiles(
                urls, destination: .playlist,
                automaticGroupingMode: .automatic
            )
        }

        await gate.waitUntilStarted()
        coordinator.cancelCurrentImports()
        await gate.release()
        let imported = await task.value

        #expect(imported.isEmpty)
        #expect(coordinator.workspace.items.isEmpty)
        #expect(!coordinator.isLoading)
    }

    @MainActor
    @Test
    func playlistImportJoiningActiveComparisonRefreshesItsRuntime() async throws {
        let firstURL = try makeTemporaryAudioFile(name: "active-first.wav")
        let secondURL = try makeTemporaryAudioFile(name: "active-second.wav")
        let incomingURL = try makeTemporaryAudioFile(name: "active-incoming.wav")
        defer {
            try? FileManager.default.removeItem(at: firstURL.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: secondURL.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: incomingURL.deletingLastPathComponent())
        }
        let first = makePlaylistVersion(url: firstURL, title: "Active", artist: "Artist")
        let second = makePlaylistVersion(url: secondURL, title: "Active", artist: "Artist")
        let item = PlaylistItem(title: "Active", versions: [first, second])
        let tracks = [
            firstURL: makeLoadedTrack(for: firstURL, title: "Active", artist: "Artist"),
            secondURL: makeLoadedTrack(for: secondURL, title: "Active (Remastered)", artist: "Artist"),
            incomingURL: makeLoadedTrack(for: incomingURL, title: "Active (Stereo Mix)", artist: "Artist")
        ]
        let loader = CoordinatorTestAudioLoader(tracks: tracks)
        let coordinator = PlaylistCoordinator(
            workspace: PlaylistWorkspace(items: [item]),
            controller: PlaybackController(loader: loader),
            loader: loader
        )
        defer { coordinator.pause() }
        await coordinator.enterComparison(itemID: item.id)
        #expect(coordinator.controller.runtimeTrackCount == 2)

        await coordinator.importFiles(
            [incomingURL], destination: .playlist,
            automaticGroupingMode: .automatic
        )
        for _ in 0..<100 {
            if coordinator.controller.runtimeTrackCount == 3 { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(coordinator.mode == .comparison(itemID: item.id))
        #expect(coordinator.workspace.items[0].versions.count == 3)
        #expect(coordinator.controller.runtimeTrackCount == 3)
    }

    /// A2 §9: entering compare never starts an item. Another item's playback
    /// stops; the item already playing keeps playing.
    @MainActor
    @Test
    func enteringComparisonStartsNoOtherItemButKeepsTheSameItemPlaying() async throws {
        let urls = try ["playing.wav", "compare-a.wav", "compare-b.wav"].map { try makeTemporaryAudioFile(name: $0) }
        defer { for url in urls { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
        let playingItem = PlaylistItem(title: "Playing", versions: [makePlaylistVersion(url: urls[0], title: "Playing")])
        let compareItem = PlaylistItem(
            title: "Compare",
            versions: [makePlaylistVersion(url: urls[1], title: "Compare"), makePlaylistVersion(url: urls[2], title: "Compare")]
        )
        let loader = CoordinatorTestAudioLoader(tracks: Dictionary(uniqueKeysWithValues: urls.map { ($0, makeLoadedTrack(for: $0)) }))
        let coordinator = PlaylistCoordinator(
            workspace: PlaylistWorkspace(items: [playingItem, compareItem]),
            controller: PlaybackController(loader: loader),
            loader: loader
        )
        defer { coordinator.pause() }

        await coordinator.playItem(id: playingItem.id)
        #expect(coordinator.isPlaying)
        await coordinator.enterComparison(itemID: compareItem.id)
        #expect(coordinator.mode == .comparison(itemID: compareItem.id))
        #expect(!coordinator.isPlaying)

        await coordinator.backToPlaylist()
        await coordinator.playItem(id: compareItem.id)
        #expect(coordinator.isPlaying)
        await coordinator.enterComparison(itemID: compareItem.id)
        #expect(coordinator.mode == .comparison(itemID: compareItem.id))
        #expect(coordinator.isPlaying)
    }

    @MainActor
    @Test func missingComparisonFileRestoresCompareWithAnErrorLane() async throws {
        let version = makeVersion("unavailable.wav")
        let item = PlaylistItem(title: "Unavailable", versions: [version])
        let saved = PlaylistWorkspace(items: [item], activeView: .comparison(itemID: item.id),
                                      listeningState: .init(itemID: item.id, versionID: version.id, filePosition: 1))
        let coordinator = PlaylistCoordinator()
        try await coordinator.restoreWorkspace(saved)
        #expect(coordinator.mode == .comparison(itemID: item.id))
        #expect(coordinator.controller.session.tracks.map(\.loadedTrack.isMissing) == [true])
        #expect(coordinator.controller.runtimeTrackCount == 0)
        // Nothing to play until the file is located.
        #expect(!coordinator.canPlay)
        #expect(!coordinator.controller.session.isPlayable)
        #expect(coordinator.errorMessage == nil)
    }

    @MainActor
    @Test func resetAllComparisonOffsetsPersistsOnlyTheCurrentItemsOffsets() async throws {
        let url = try makeTemporaryAudioFile(name: "offset-reset.wav")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var available = makePlaylistVersion(url: url, title: "Available")
        available.offsetSeconds = -0.25
        var missing = makeVersion("missing.wav")
        missing.offsetSeconds = 0.5
        var unrelated = makeVersion("unrelated.wav")
        unrelated.offsetSeconds = 0.75
        let item = PlaylistItem(title: "Compare", versions: [available, missing])
        let otherItem = PlaylistItem(title: "Other", versions: [unrelated])
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [item, otherItem]))
        await coordinator.enterComparison(itemID: item.id)
        let runtime = coordinator.runtimeContext
        #expect(coordinator.controller.session.tracks.map(\.loadedTrack.offsetSeconds) == [-0.25, 0.5])

        coordinator.resetAllComparisonOffsets()

        #expect(coordinator.controller.session.tracks.map(\.loadedTrack.offsetSeconds) == [0, 0])
        #expect(coordinator.controller.session.activeTrackID == available.id)
        #expect(coordinator.runtimeContext == runtime)
        #expect(coordinator.workspace.items[0].versions.map(\.offsetSeconds) == [0, 0])
        #expect(coordinator.workspace.items[1].versions.map(\.offsetSeconds) == [0.75])
    }

    @MainActor
    @Test func backLeavesComparisonWhenItsFileDisappears() async throws {
        let url = try makeTemporaryAudioFile(name: "back.wav")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let version = makePlaylistVersion(url: url, title: "Back")
        let item = PlaylistItem(title: "Back", versions: [version])
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [item]))
        await coordinator.enterComparison(itemID: item.id)
        coordinator.seek(to: 1)
        try FileManager.default.removeItem(at: url)
        await coordinator.backToPlaylist()
        #expect(coordinator.workspace.activeView == .playlist)
        #expect(coordinator.mode == .playlist)
        #expect(coordinator.runtimeContext == nil)
        #expect(coordinator.workspace.listeningState?.filePosition == 1)
        #expect(coordinator.errorMessage == nil)
        #expect(coordinator.fileIssues[version.id]?.error == .failedToOpenFile(version.file.storedURL))
    }

    @MainActor
    @Test func removalWithMissingSuccessorDetachesPlayingFile() async throws {
        let url = try makeTemporaryAudioFile(name: "remove.wav")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let item = PlaylistItem(title: "Remove", versions: [makePlaylistVersion(url: url, title: "Remove")])
        let successor = PlaylistItem(title: "Missing", versions: [makeVersion("missing.wav")])
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [item, successor]))
        await coordinator.playItem(id: item.id)
        #expect(coordinator.isPlaying)
        #expect(coordinator.removeItem(item.id))
        #expect(!coordinator.isPlaying)
        let version = successor.versions[0]
        try await waitFor { coordinator.fileIssues[version.id] != nil }
        #expect(coordinator.errorMessage == nil)
        #expect(coordinator.fileIssues[version.id]?.error == .failedToOpenFile(version.file.storedURL))
        #expect(coordinator.currentItemID == successor.id)
        #expect(coordinator.runtimeContext == nil)
        #expect(coordinator.controller.runtimeTrackCount == 0)
    }

    @MainActor
    @Test func reorderUsesLiveKeyboardOffsetForAudibleFileTime() async throws {
        let first = try makeTemporaryAudioFile(name: "first.wav")
        let second = try makeTemporaryAudioFile(name: "second.wav")
        defer {
            try? FileManager.default.removeItem(at: first.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: second.deletingLastPathComponent())
        }
        let versions = [makePlaylistVersion(url: first, title: "A"), makePlaylistVersion(url: second, title: "B")]
        let item = PlaylistItem(title: "Pair", versions: versions)
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [item]))
        await coordinator.enterComparison(itemID: item.id)
        coordinator.seek(to: 1)
        coordinator.controller.nudgeActiveTrackOffset(direction: 1, largeStep: true)
        let expected = coordinator.snapshotForPersistence().listeningState?.filePosition
        let context = coordinator.runtimeContext
        #expect(coordinator.reorderVersion(versions[1].id, before: versions[0].id))
        for _ in 0..<100 where coordinator.runtimeContext == context { await Task.yield() }
        #expect(coordinator.runtimeContext != context)
        #expect(coordinator.snapshotForPersistence().listeningState?.filePosition == expected)
    }

    @MainActor
    @Test func organizationUndoPreservesLaterNavigationPositionAndLocate() async throws {
        let first = try makeTemporaryAudioFile(name: "repaired.wav")
        let second = try makeTemporaryAudioFile(name: "playing.wav")
        defer {
            try? FileManager.default.removeItem(at: first.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: second.deletingLastPathComponent())
        }
        let missing = makeVersion("missing.wav")
        let original = PlaylistItem(title: "Original", versions: [missing])
        let playing = PlaylistItem(title: "Playing", versions: [makePlaylistVersion(url: second, title: "B")])
        let loader = CoordinatorTestAudioLoader(tracks: [first: makeLoadedTrack(for: first)])
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [original, playing]), loader: loader)
        defer { coordinator.pause() }
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        #expect(coordinator.renameItem(original.id, to: "Changed", undoManager: undo))
        undo.endUndoGrouping()
        await coordinator.locateFile(versionID: missing.id, url: first)
        await coordinator.enterComparison(itemID: playing.id)
        coordinator.seek(to: 1)
        coordinator.play()
        let context = coordinator.runtimeContext
        undo.undo()
        #expect(coordinator.workspace.items.first?.title == "Original")
        #expect(coordinator.workspace.items.first?.versions.first?.file.storedURL == first)
        #expect(coordinator.mode == .comparison(itemID: playing.id))
        #expect(coordinator.currentVersionID == playing.keyVersion?.id)
        #expect(coordinator.runtimeContext == context)
        #expect(coordinator.isPlaying)
        #expect(coordinator.controller.displayTransportPosition() >= 1)
    }

    @MainActor
    @Test func groupUndoFollowsAuditionedVersionBackToItsOwner() async throws {
        let first = try makeTemporaryAudioFile(name: "one.wav")
        let second = try makeTemporaryAudioFile(name: "two.wav")
        defer {
            try? FileManager.default.removeItem(at: first.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: second.deletingLastPathComponent())
        }
        let original = PlaylistItem(title: "One", versions: [makePlaylistVersion(url: first, title: "A")])
        let moved = makePlaylistVersion(url: second, title: "B")
        let other = PlaylistItem(title: "Two", versions: [moved])
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [original, other]))
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        let grouped = coordinator.groupItems([original.id, other.id], undoManager: undo)
        let group = try #require(grouped)
        undo.endUndoGrouping()
        await coordinator.enterComparison(itemID: group)
        coordinator.controller.selectActiveTrack(moved.id)
        coordinator.seek(to: 1)
        undo.undo()
        for _ in 0..<100 where coordinator.runtimeContext?.itemID != other.id { await Task.yield() }
        #expect(coordinator.mode == .comparison(itemID: other.id))
        #expect(coordinator.runtimeContext?.itemID == other.id)
        #expect(coordinator.controller.session.activeTrackID == moved.id)
        #expect(coordinator.controller.session.transportPosition == 1)
        undo.redo()
        for _ in 0..<100 where coordinator.runtimeContext?.itemID != group { await Task.yield() }
        #expect(coordinator.mode == .comparison(itemID: group))
        #expect(coordinator.runtimeContext?.itemID == group)
        #expect(coordinator.controller.session.activeTrackID == moved.id)
        #expect(coordinator.controller.session.transportPosition == 1)
    }

    private func makeVersion(_ name: String, id: UUID = UUID()) -> PlaylistVersion {
        PlaylistVersion(
            id: id,
            file: PlaylistFileReference(
                storedURL: URL(fileURLWithPath: "/tmp/\(UUID().uuidString)-\(name)")
            ),
            metadata: PlaylistMetadata(
                title: name.replacingOccurrences(of: ".wav", with: ""),
                duration: 2,
                sampleRate: 44_100,
                channelCount: 1,
                fileFormatDescription: "WAV",
                displayName: name
            )
        )
    }

    @MainActor
    @Test
    func previousAndNextTrackBehaveLikeAMediaPlayer() async throws {
        let urls = try ["a.wav", "b.wav"].map { try makeTemporaryAudioFile(name: $0, duration: 6) }
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        let items = urls.enumerated().map { index, url in
            PlaylistItem(title: "\(index)", versions: [makePlaylistVersion(url: url, title: "\(index)", duration: 6)])
        }
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: items))
        await coordinator.playItem(id: items[1].id)
        coordinator.pause()
        #expect(coordinator.canPrevious && coordinator.canNext)

        // Past the first few seconds, Previous restarts the track.
        coordinator.seek(to: 4)
        coordinator.previous()
        #expect(coordinator.currentItemID == items[1].id)
        #expect(coordinator.controller.displayTransportPosition() == 0)
        #expect(coordinator.artworkNavigation == nil)

        // At its start, Previous goes to the track above, in list order.
        coordinator.previous()
        try await waitFor { coordinator.currentItemID == items[0].id && coordinator.runtimeContext?.itemID == items[0].id }
        #expect(coordinator.artworkNavigation?.versionID == items[0].keyVersion?.id)
        #expect(coordinator.artworkNavigation?.direction == .previous)

        // At the first track, Previous restarts it.
        coordinator.seek(to: 1)
        coordinator.previous()
        #expect(coordinator.currentItemID == items[0].id)
        #expect(coordinator.controller.displayTransportPosition() == 0)

        // Next past the last track (Repeat off) returns to the first, paused.
        coordinator.next()
        try await waitFor { coordinator.currentItemID == items[1].id && coordinator.runtimeContext?.itemID == items[1].id }
        #expect(coordinator.artworkNavigation?.versionID == items[1].keyVersion?.id)
        #expect(coordinator.artworkNavigation?.direction == .next)
        await coordinator.playItem(id: items[1].id)
        coordinator.next()
        try await waitFor { coordinator.currentItemID == items[0].id && coordinator.runtimeContext?.itemID == items[0].id }
        #expect(!coordinator.isPlaying)
        #expect(coordinator.artworkNavigation?.direction == .next)
        await coordinator.playItem(id: items[1].id)
        #expect(coordinator.artworkNavigation == nil)
        coordinator.pause()
    }

    @MainActor
    @Test func trackNavigationFollowsPlaylistOrderAfterImportAndReorder() async throws {
        let urls = try ["first.wav", "second.wav", "added.wav"].map { try makeTemporaryAudioFile(name: $0) }
        let first = PlaylistItem(title: "First", versions: [makePlaylistVersion(url: urls[0], title: "First")])
        let second = PlaylistItem(title: "Second", versions: [makePlaylistVersion(url: urls[1], title: "Second")])
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [first, second]))
        defer {
            coordinator.pause()
            urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }
        }
        await coordinator.playItem(id: first.id)
        coordinator.pause()
        coordinator.next()
        try await waitFor { coordinator.currentItemID == second.id }

        let imported = await coordinator.importFiles([urls[2]], destination: .playlist, automaticGroupingMode: .off)
        let added = try #require(imported.first)
        #expect(coordinator.reorderItems([first.id, added, second.id]))
        #expect(coordinator.currentItemID == second.id)

        coordinator.previous()
        try await waitFor { coordinator.currentItemID == added }
        coordinator.next()
        try await waitFor { coordinator.currentItemID == second.id }
        #expect(!coordinator.isPlaying)
    }

    @MainActor
    @Test func manualTrackNavigationSkipsMissingAndDamagedFilesInBothDirections() async throws {
        let urls = try ["first.wav", "damaged.wav", "last.wav"].map { try makeTemporaryAudioFile(name: $0, duration: 6) }
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        try Data("not audio".utf8).write(to: urls[1])
        let first = PlaylistItem(title: "First", versions: [makePlaylistVersion(url: urls[0], title: "First", duration: 6)])
        let missing = PlaylistItem(title: "Missing", versions: [makeVersion("skip-missing.wav")])
        let damaged = makePlaylistVersion(url: urls[1], title: "Damaged", duration: 6)
        let last = PlaylistItem(title: "Last", versions: [makePlaylistVersion(url: urls[2], title: "Last", duration: 6)])
        let tail = PlaylistItem(title: "Tail", versions: [makeVersion("skip-tail.wav")])
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [
            first, missing, PlaylistItem(title: "Damaged", versions: [damaged]), last, tail
        ]))
        defer { coordinator.pause() }

        await coordinator.playItem(id: first.id)
        coordinator.next()
        try await waitFor { coordinator.currentItemID == last.id }
        #expect(coordinator.isPlaying)
        #expect(coordinator.fileIssues[missing.versions[0].id] != nil)
        #expect(coordinator.fileIssues[damaged.id]?.error.fileURL?.lastPathComponent == "damaged.wav")

        await coordinator.playItem(id: last.id, fromBeginning: true)
        coordinator.pause()
        coordinator.previous()
        try await waitFor { coordinator.currentItemID == first.id }
        #expect(!coordinator.isPlaying)

        await coordinator.playItem(id: last.id)
        coordinator.next()
        try await waitFor { coordinator.currentItemID == first.id }
        #expect(!coordinator.isPlaying)
        #expect(coordinator.fileIssues[tail.versions[0].id] != nil)
        #expect(coordinator.errorMessage == nil)
    }

    @MainActor
    @Test func repeatAllExhaustsAnUnavailablePlaylistSilently() async throws {
        let versions = [makeVersion("unavailable-a.wav"), makeVersion("unavailable-b.wav")]
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(
            items: versions.map { PlaylistItem(title: "Unavailable", versions: [$0]) },
            playlistRepeatMode: .all
        ))
        coordinator.next()
        try await waitFor { coordinator.fileIssues.count == versions.count }
        #expect(coordinator.currentItemID == nil)
        #expect(!coordinator.isPlaying)
        #expect(coordinator.errorMessage == nil)
    }

    // MARK: Culling

    @MainActor
    private func makeCullingPlaylist(
        _ names: [String], rejected: Set<Int>, duration: TimeInterval = 6,
        repeatMode: PlaylistRepeatMode = .off
    ) throws -> (PlaylistCoordinator, [PlaylistItem], [URL]) {
        let urls = try names.map { try makeTemporaryAudioFile(name: "cull-\($0).wav", duration: duration) }
        let items = names.enumerated().map { index, name in
            PlaylistItem(
                title: name, versions: [makePlaylistVersion(url: urls[index], title: name, duration: duration)],
                isRejected: rejected.contains(index)
            )
        }
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: items, playlistRepeatMode: repeatMode))
        return (coordinator, items, urls)
    }

    @MainActor
    @Test func nextAndPreviousSkipRejectedTracksAndKeepThemOutOfHistory() async throws {
        let (coordinator, items, urls) = try makeCullingPlaylist(["a", "b", "c", "d"], rejected: [1, 3])
        defer {
            coordinator.pause()
            urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }
        }
        await coordinator.playItem(id: items[0].id)

        coordinator.next()
        try await waitFor { coordinator.currentItemID == items[2].id && coordinator.runtimeContext?.itemID == items[2].id }
        #expect(coordinator.isPlaying)
        #expect(!coordinator.listeningHistory.contains(items[1].id))

        // Previous (within the restart threshold) walks back past B.
        coordinator.previous()
        try await waitFor { coordinator.currentItemID == items[0].id && coordinator.runtimeContext?.itemID == items[0].id }
        #expect(!coordinator.listeningHistory.contains(items[1].id))

        // Next past the last track returns to the first track that isn't
        // rejected, paused; the rejected last track is passed over.
        coordinator.next()
        try await waitFor { coordinator.currentItemID == items[2].id && coordinator.runtimeContext?.itemID == items[2].id }
        coordinator.next()
        try await waitFor { coordinator.currentItemID == items[0].id && coordinator.runtimeContext?.itemID == items[0].id }
        #expect(!coordinator.isPlaying)
        #expect(!coordinator.listeningHistory.contains(items[3].id))
    }

    @MainActor
    @Test func previousInListOrderSkipsRejectedTracks() async throws {
        let (coordinator, items, urls) = try makeCullingPlaylist(["a", "b", "c"], rejected: [1])
        defer {
            coordinator.pause()
            urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }
        }
        // Start on C with no history, so Previous goes by list order.
        await coordinator.playItem(id: items[2].id)
        coordinator.previous()
        try await waitFor { coordinator.currentItemID == items[0].id && coordinator.runtimeContext?.itemID == items[0].id }
        #expect(coordinator.listeningHistory == [items[0].id])
    }

    @MainActor
    @Test func repeatAllWrapsPastRejectedTracks() async throws {
        let (coordinator, items, urls) = try makeCullingPlaylist(["a", "b", "c", "d"], rejected: [0, 3], repeatMode: .all)
        defer {
            coordinator.pause()
            urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }
        }
        await coordinator.playItem(id: items[2].id)
        coordinator.next()
        try await waitFor { coordinator.currentItemID == items[1].id && coordinator.runtimeContext?.itemID == items[1].id }
        #expect(coordinator.isPlaying)
        #expect(!coordinator.listeningHistory.contains(items[3].id))
        #expect(!coordinator.listeningHistory.contains(items[0].id))
    }

    @MainActor
    @Test func shuffleNeverLandsOnARejectedTrack() async throws {
        let (coordinator, items, urls) = try makeCullingPlaylist(["a", "b", "c", "d", "e"], rejected: [1, 3], repeatMode: .all)
        defer {
            coordinator.pause()
            urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }
        }
        coordinator.setShuffleEnabled(true)
        await coordinator.playItem(id: items[0].id)
        let rejected: Set<UUID> = [items[1].id, items[3].id]
        for _ in 0..<6 {
            let context = coordinator.runtimeContext
            coordinator.next()
            try await waitFor { coordinator.runtimeContext != context && coordinator.runtimeContext?.itemID == coordinator.currentItemID }
            #expect(coordinator.currentItemID != nil)
            #expect(!rejected.contains(coordinator.currentItemID ?? UUID()))
        }
        #expect(coordinator.listeningHistory.allSatisfy { !rejected.contains($0) })
    }

    @MainActor
    @Test func playingNextAndPreviousReuseTheRunningEngine() async throws {
        let (coordinator, items, urls) = try makeCullingPlaylist(["a", "b"], rejected: [])
        defer {
            coordinator.controller.stop()
            urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }
        }
        await coordinator.playItem(id: items[0].id)
        coordinator.next()
        try await waitFor { coordinator.currentItemID == items[1].id }
        coordinator.previous()
        try await waitFor { coordinator.currentItemID == items[0].id }
        #expect(coordinator.isPlaying)
        #expect(coordinator.controller.engineStartCount == 1)
    }

    @MainActor
    @Test func naturalAdvanceSkipsRejectedTracksAndEndsWhenOnlyRejectedRemain() async throws {
        let short = try makeTemporaryAudioFile(name: "cull-short.wav", duration: 0.05)
        let urls = try ["rejected.wav", "kept.wav", "tail.wav"].map { try makeTemporaryAudioFile(name: "cull-\($0)", duration: 2) }
        defer { ([short] + urls).forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        let first = PlaylistItem(title: "Short", versions: [makePlaylistVersion(url: short, title: "Short", duration: 0.05)])
        let rejected = PlaylistItem(
            title: "Rejected", versions: [makePlaylistVersion(url: urls[0], title: "Rejected")], isRejected: true
        )
        let kept = PlaylistItem(title: "Kept", versions: [makePlaylistVersion(url: urls[1], title: "Kept")])
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [first, rejected, kept]))
        defer { coordinator.pause() }

        await coordinator.playItem(id: first.id)
        try await waitFor { coordinator.currentItemID == kept.id }
        #expect(coordinator.isPlaying)
        #expect(!coordinator.listeningHistory.contains(rejected.id))

        #expect(coordinator.controller.engineStartCount == 1)

        // Every remaining track rejected: playback ends at the last one heard.
        let tail = PlaylistItem(
            title: "Tail", versions: [makePlaylistVersion(url: urls[2], title: "Tail")], isRejected: true
        )
        let ending = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [first, tail]))
        defer { ending.pause() }
        await ending.playItem(id: first.id)
        try await waitFor { !ending.isPlaying }
        try await Task.sleep(for: .milliseconds(100))
        #expect(ending.currentItemID == first.id)
        #expect(!ending.isPlaying)
        #expect(!ending.controller.isEngineRunning)
    }

    @MainActor
    @Test func explicitPlayIgnoresTheFlagAndNavigationContinuesFromThere() async throws {
        let (coordinator, items, urls) = try makeCullingPlaylist(["a", "b", "c"], rejected: [1])
        defer {
            coordinator.pause()
            urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }
        }
        await coordinator.playItem(id: items[1].id)
        #expect(coordinator.currentItemID == items[1].id)
        #expect(coordinator.isPlaying)

        coordinator.next()
        try await waitFor { coordinator.currentItemID == items[2].id && coordinator.runtimeContext?.itemID == items[2].id }

        // A rejected version row plays from the beginning too.
        let urlsB = try ["v1.wav", "v2.wav"].map { try makeTemporaryAudioFile(name: "cull-\($0)") }
        defer { urlsB.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        var rejectedVersion = makePlaylistVersion(url: urlsB[0], title: "Rejected take")
        rejectedVersion.isRejected = true
        let item = PlaylistItem(title: "Takes", versions: [rejectedVersion, makePlaylistVersion(url: urlsB[1], title: "Key")])
        let versions = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [item]))
        defer { versions.pause() }
        await versions.playItem(id: item.id)
        #expect(versions.currentVersionID == item.versions[1].id)
        await versions.playItem(id: item.id, versionID: rejectedVersion.id, fromBeginning: true)
        #expect(versions.currentVersionID == rejectedVersion.id)
        #expect(versions.isPlaying)
    }

    @MainActor
    @Test func playWithNoCurrentTrackStartsTheFirstTrackThatIsNotRejected() async throws {
        let (coordinator, items, urls) = try makeCullingPlaylist(["a", "b"], rejected: [0])
        defer {
            coordinator.pause()
            urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }
        }
        #expect(coordinator.currentItemID == nil)
        #expect(coordinator.canPlay)
        coordinator.play()
        try await waitFor { coordinator.currentItemID == items[1].id && coordinator.isPlaying }

        let (allRejected, _, moreURLs) = try makeCullingPlaylist(["c"], rejected: [0])
        defer { moreURLs.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        #expect(!allRejected.canPlay)
    }

    @MainActor
    @Test func rejectingTheCurrentTrackOrVersionKeepsItPlaying() async throws {
        let (coordinator, items, urls) = try makeCullingPlaylist(["a", "b"], rejected: [])
        defer {
            coordinator.pause()
            urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }
        }
        await coordinator.playItem(id: items[0].id)
        let context = coordinator.runtimeContext
        let presentation = PlaylistPresentationState()
        presentation.selection = [.item(items[0].id)]
        let command = PlaylistCommandContext(coordinator: coordinator, presentation: presentation, undoManager: nil)
        #expect(!command.rejectionClears)
        command.toggleRejection()

        #expect(coordinator.workspace.items[0].isRejected)
        #expect(presentation.selection == [.item(items[0].id)])
        try await Task.sleep(for: .milliseconds(50))
        #expect(coordinator.isPlaying)
        #expect(coordinator.runtimeContext == context)
        #expect(coordinator.currentItemID == items[0].id)
        #expect(command.rejectionClears)

        // The version flag doesn't interrupt the current version either.
        #expect(coordinator.toggleRejection(versionIDs: [items[0].versions[0].id], undoManager: nil))
        try await Task.sleep(for: .milliseconds(50))
        #expect(coordinator.runtimeContext == context)
        #expect(coordinator.isPlaying)

        // Previous within the restart threshold still restarts it.
        coordinator.seek(to: 1)
        coordinator.previous()
        #expect(coordinator.currentItemID == items[0].id)
        #expect(coordinator.controller.displayTransportPosition() < 1)
    }

    @MainActor
    @Test func rejectTargetsFollowTheSelectionAndAMixedSetRejectsAll() {
        let a = PlaylistItem(title: "A", versions: ["a1", "a2"].map { makeVersion("\($0).wav") })
        let b = PlaylistItem(title: "B", versions: [makeVersion("b.wav")], isRejected: true)
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [a, b]))
        let presentation = PlaylistPresentationState()
        let context = PlaylistCommandContext(coordinator: coordinator, presentation: presentation, undoManager: nil)
        #expect(!PlaylistOrganizationAvailability(context).canReject)

        // A selected item row targets the track only, not its versions.
        presentation.selection = [.item(a.id), .item(b.id)]
        #expect(PlaylistOrganizationAvailability(context).canReject)
        #expect(PlaylistOrganizationAvailability(context).rejectionTitle == "Reject")
        context.toggleRejection()
        #expect(coordinator.workspace.items.map(\.isRejected) == [true, true])
        #expect(coordinator.workspace.allVersions.allSatisfy { !$0.isRejected })
        #expect(PlaylistOrganizationAvailability(context).rejectionTitle == "Clear Rejection")
        context.toggleRejection()
        #expect(coordinator.workspace.items.map(\.isRejected) == [false, false])

        // Selected version rows target those versions.
        presentation.selection = [.version(a.versions[1].id)]
        context.toggleRejection()
        #expect(coordinator.workspace.items[0].versions.map(\.isRejected) == [false, true])
        #expect(!coordinator.workspace.items[0].isRejected)

        // A context menu opened on an unselected row targets that row alone.
        let clicked = PlaylistCommandContext(
            coordinator: coordinator, presentation: presentation, undoManager: nil, rows: [.item(b.id)]
        )
        clicked.toggleRejection()
        #expect(coordinator.workspace.items[1].isRejected)
        #expect(coordinator.workspace.items[0].versions.map(\.isRejected) == [false, true])
    }

    @MainActor
    @Test func selectRejectedAndKeptTracksUseTrackFlagsRegardlessOfExpansion() {
        var rejectedVersion = makeVersion("kept-track-version.wav")
        rejectedVersion.isRejected = true
        let kept = PlaylistItem(title: "Kept", versions: [rejectedVersion, makeVersion("kept-track-other.wav")])
        let group = PlaylistItem(title: "Group", versions: [makeVersion("group-1.wav"), makeVersion("group-2.wav")])
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [kept, group]))
        let presentation = PlaylistPresentationState()
        presentation.expanded = [kept.id]
        presentation.selection = [.version(rejectedVersion.id)]
        let command = PlaylistCommandContext(coordinator: coordinator, presentation: presentation, undoManager: nil)

        #expect(!command.canSelectTracks(rejected: true))
        #expect(!command.canSelectTracks(rejected: false))
        command.selectTracks(rejected: true)
        command.selectTracks(rejected: false)
        #expect(presentation.selection == [.version(rejectedVersion.id)])

        #expect(coordinator.toggleRejection(itemIDs: [group.id], undoManager: nil))
        #expect(command.canSelectTracks(rejected: true))
        #expect(command.canSelectTracks(rejected: false))
        command.selectTracks(rejected: true)
        #expect(presentation.selection == [.item(group.id)])
        #expect(presentation.expanded == [kept.id])

        presentation.expanded.insert(group.id)
        command.selectTracks(rejected: true)
        #expect(presentation.selection == [.item(group.id)])
        command.selectTracks(rejected: false)
        #expect(presentation.selection == [.item(kept.id)])
        #expect(presentation.expanded == [kept.id, group.id])

        #expect(coordinator.toggleRejection(itemIDs: [kept.id], undoManager: nil))
        #expect(!command.canSelectTracks(rejected: false))
        command.selectTracks(rejected: true)
        #expect(presentation.selection == [.item(kept.id), .item(group.id)])
    }

    @MainActor
    @Test func musicPlaylistRequestCapturesAllKeptAndRejectedRecordingsInOrder() {
        let first = makeVersion("first.wav")
        var rejected = makeVersion("rejected.wav")
        rejected.isRejected = true
        let last = makeVersion("last.wav")
        let grouped = PlaylistItem(title: "Grouped", versions: [first, rejected, last])
        var otherRejected = makeVersion("other-rejected.wav")
        otherRejected.isRejected = true
        let other = PlaylistItem(title: "Other", versions: [makeVersion("other.wav"), otherRejected])
        let rejectedTrack = PlaylistItem(title: "Rejected track", versions: [makeVersion("rejected-track.wav")], isRejected: true)
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [grouped, other, rejectedTrack]))
        let presentation = PlaylistPresentationState()
        presentation.expanded = [grouped.id, other.id]
        let command = PlaylistCommandContext(coordinator: coordinator, presentation: presentation, undoManager: nil)

        #expect(PlaylistOrganizationAvailability(command).canAddToMusicPlaylist)
        command.addToMusicPlaylist()
        #expect(presentation.musicPlaylistRequest?.versions(in: .all) == [first, last, other.versions[0]] + rejectedTrack.versions)
        #expect(presentation.musicPlaylistRequest?.isMixed == true)
        #expect(presentation.selection.isEmpty)
        presentation.musicPlaylistRequest = nil

        let contextMenu = PlaylistCommandContext(coordinator: coordinator, presentation: presentation,
                                                 undoManager: nil, rows: [.version(otherRejected.id)])
        contextMenu.addToMusicPlaylist()
        #expect(presentation.musicPlaylistRequest?.versions(in: .all) == [otherRejected])
        presentation.musicPlaylistRequest = nil

        presentation.selection = [.item(grouped.id)]
        #expect(PlaylistOrganizationAvailability(command).canAddToMusicPlaylist)
        command.addToMusicPlaylist()
        #expect(presentation.musicPlaylistRequest?.isMixed == false)
        #expect(presentation.musicPlaylistRequest?.versions(in: .all) == [first, last])
        presentation.musicPlaylistRequest = nil

        presentation.selection = [.item(rejectedTrack.id)]
        #expect(PlaylistOrganizationAvailability(command).canAddToMusicPlaylist)
        command.addToMusicPlaylist()
        #expect(presentation.musicPlaylistRequest?.isMixed == false)
        #expect(presentation.musicPlaylistRequest?.versions(in: .all) == rejectedTrack.versions)
        presentation.musicPlaylistRequest = nil

        presentation.selection = [.version(otherRejected.id), .item(grouped.id), .version(rejected.id), .item(rejectedTrack.id)]
        #expect(PlaylistOrganizationAvailability(command).canAddToMusicPlaylist)
        command.addToMusicPlaylist()
        presentation.selection = []
        let request = presentation.musicPlaylistRequest
        #expect(request?.isMixed == true)
        #expect(request?.versions(in: .all) == [first, last, otherRejected] + rejectedTrack.versions)
        #expect(request?.versions(in: .kept) == [first, last])
        #expect(request?.versions(in: .rejected) == [otherRejected] + rejectedTrack.versions)
    }

    @MainActor
    @Test func rejectionMovesFilesBesideEachOriginalAndRestoresOnlyClearedVersions() throws {
        let urls = try ["a.wav", "b.wav"].map { try makeTemporaryAudioFile(name: $0) }
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        let sources = urls.map(PlaylistFileReference.canonicalURL(for:))
        let rejectedFolders = sources.map { $0.deletingLastPathComponent().appendingPathComponent("Rejected") }
        let rejected = zip(rejectedFolders, sources).map { $0.appendingPathComponent($1.lastPathComponent) }
        let versions = sources.map { PlaylistVersion(file: .init(storedURL: $0), metadata: .init()) }
        let group = PlaylistItem(title: "Group", versions: versions)
        let defaults = InMemoryAppSettingsDefaults()
        let settings = AppSettings(defaults: defaults)
        let coordinator = PlaylistCoordinator(workspace: .init(items: [group]), settings: settings)
        let files = FileManager.default

        #expect(!settings.movesRejectedFiles)
        coordinator.toggleRejection(itemIDs: [group.id], undoManager: nil)
        #expect(sources.allSatisfy { files.fileExists(atPath: $0.path) })
        coordinator.toggleRejection(itemIDs: [group.id], undoManager: nil)
        settings.movesRejectedFiles = true
        #expect(AppSettings(defaults: defaults).movesRejectedFiles)
        coordinator.toggleRejection(itemIDs: [group.id], undoManager: nil)
        #expect(coordinator.workspace.allVersions.map(\.file.storedURL.path) == rejected.map(\.path))
        #expect(rejected.allSatisfy { files.fileExists(atPath: $0.path) })
        #expect(sources.allSatisfy { !files.fileExists(atPath: $0.path) })
        coordinator.toggleRejection(versionIDs: [versions[0].id], undoManager: nil)

        let data = try JSONEncoder().encode(coordinator.workspace)
        let restored = try JSONDecoder().decode(PlaylistWorkspace.self, from: data)
        settings.restoreDefaults()
        #expect(!settings.movesRejectedFiles)
        let reopened = PlaylistCoordinator(workspace: restored, settings: settings)
        reopened.toggleRejection(itemIDs: [group.id], undoManager: nil)
        #expect(files.fileExists(atPath: rejected[0].path))
        #expect(files.fileExists(atPath: sources[1].path))
        #expect(!files.fileExists(atPath: rejectedFolders[1].path))
        reopened.toggleRejection(versionIDs: [versions[0].id], undoManager: nil)
        #expect(files.fileExists(atPath: sources[0].path))
        #expect(!files.fileExists(atPath: rejectedFolders[0].path))
        #expect(reopened.workspace.allVersions.allSatisfy { $0.file.rejectionOriginalURL == nil })
    }

    @MainActor
    @Test(arguments: [true, false])
    func queuedComparisonRefreshOpensMovedFile(rejecting: Bool) async throws {
        let first = try makeTemporaryAudioFile(name: "first.wav")
        defer { try? FileManager.default.removeItem(at: first.deletingLastPathComponent()) }
        let source = PlaylistFileReference.canonicalURL(for: try makeTemporaryAudioFile(name: "second.wav"))
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        let item = PlaylistItem(title: "First", versions: [makePlaylistVersion(url: first, title: "First")])
        let incoming = makePlaylistVersion(url: source, title: "Second")
        let other = PlaylistItem(title: "Second", versions: [incoming])
        let settings = AppSettings(defaults: InMemoryAppSettingsDefaults())
        settings.movesRejectedFiles = true
        let coordinator = PlaylistCoordinator(workspace: .init(items: [item, other]), settings: settings)
        if !rejecting { coordinator.toggleRejection(versionIDs: [incoming.id], undoManager: nil) }
        await coordinator.enterComparison(itemID: item.id)
        #expect(coordinator.controller.session.tracks.count == 1)

        // Move the file before the queued refresh gets a turn on the main actor.
        try #require(coordinator.moveVersions([incoming.id], to: item.id, before: nil, undoManager: nil))
        coordinator.toggleRejection(versionIDs: [incoming.id], undoManager: nil)
        let rejected = source.deletingLastPathComponent().appendingPathComponent("Rejected/second.wav")
        #expect(!FileManager.default.fileExists(atPath: (rejecting ? source : rejected).path))
        try await waitFor { coordinator.controller.session.tracks.count == 2 }
        let track = try #require(coordinator.controller.session.tracks.first { $0.id == incoming.id })
        let expected = rejecting ? rejected : source
        #expect(FileManager.default.fileExists(atPath: track.loadedTrack.url.path))
        #expect(PlaylistFileReference.canonicalURL(for: track.loadedTrack.url) == PlaylistFileReference.canonicalURL(for: expected))
        #expect(track.loadedTrack.isRejected == rejecting)
        #expect(!track.loadedTrack.isMissing)
        #expect(coordinator.errorMessage == nil)
    }

    @MainActor
    @Test func rejectionFileMoveUndoAndRedoKeepTheActiveAudioRuntime() async throws {
        let url = try makeTemporaryAudioFile(name: "active-reject.wav", duration: 3)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let source = PlaylistFileReference.canonicalURL(for: url)
        let rejected = source.deletingLastPathComponent().appendingPathComponent("Rejected/active-reject.wav")
        let version = PlaylistVersion(file: .init(storedURL: source), metadata: .init(duration: 3, sampleRate: 44_100, channelCount: 1))
        let item = PlaylistItem(title: "Track", versions: [version])
        let settings = AppSettings(defaults: InMemoryAppSettingsDefaults())
        settings.movesRejectedFiles = true
        let coordinator = PlaylistCoordinator(workspace: .init(items: [item]), settings: settings)
        defer { coordinator.pause() }
        await coordinator.playItem(id: item.id)
        let context = try #require(coordinator.runtimeContext)
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        coordinator.toggleRejection(itemIDs: [item.id], undoManager: undo)
        undo.endUndoGrouping()
        #expect(coordinator.controller.session.tracks.first?.loadedTrack.url.path == rejected.path)
        settings.movesRejectedFiles = false
        undo.undo()
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(coordinator.controller.session.tracks.first?.loadedTrack.url.path == source.path)
        undo.redo()
        #expect(FileManager.default.fileExists(atPath: rejected.path))
        #expect(coordinator.controller.session.tracks.first?.loadedTrack.url.path == rejected.path)
        #expect(coordinator.runtimeContext == context)
        #expect(coordinator.isPlaying)
    }

    @MainActor
    @Test(arguments: ["metadata", "audio", "hidden", "link", "directory"])
    func restoringLastFileRemovesOnlyFinderMetadata(contents: String) throws {
        let files = FileManager.default
        let source = try makeTemporaryAudioFile(name: "track.wav")
        let parent = source.deletingLastPathComponent()
        defer { try? files.removeItem(at: parent) }
        let version = makePlaylistVersion(url: source, title: "Track")
        let item = PlaylistItem(title: "Track", versions: [version])
        let settings = AppSettings(defaults: InMemoryAppSettingsDefaults())
        settings.movesRejectedFiles = true
        let coordinator = PlaylistCoordinator(workspace: .init(items: [item]), settings: settings)
        coordinator.toggleRejection(itemIDs: [item.id], undoManager: nil)

        let folder = parent.appendingPathComponent("Rejected")
        let metadata = folder.appendingPathComponent(".DS_Store")
        let bytes = Data("preserve".utf8)
        switch contents {
        case "link": try files.createSymbolicLink(at: metadata, withDestinationURL: source)
        case "directory": try files.createDirectory(at: metadata, withIntermediateDirectories: false)
        default:
            try bytes.write(to: metadata)
            if contents == "audio" { try bytes.write(to: folder.appendingPathComponent("other.wav")) }
            if contents == "hidden" { try bytes.write(to: folder.appendingPathComponent(".hidden")) }
        }
        let before = try files.contentsOfDirectory(atPath: folder.path).filter { $0 != "track.wav" }
        coordinator.toggleRejection(itemIDs: [item.id], undoManager: nil)
        #expect(coordinator.rejectedFileMoveFailures.isEmpty)
        #expect(files.fileExists(atPath: source.path))
        if contents == "metadata" {
            #expect(!files.fileExists(atPath: folder.path))
        } else {
            #expect(try files.contentsOfDirectory(atPath: folder.path).sorted() == before.sorted())
        }
    }

    @MainActor
    @Test func rejectingSymbolicLinkExplainsWhyNeitherFileMoved() throws {
        let files = FileManager.default
        let source = try makeTemporaryAudioFile(name: "original.wav")
        let folder = source.deletingLastPathComponent()
        defer { try? files.removeItem(at: folder) }
        let link = folder.appendingPathComponent("link.wav")
        try files.createSymbolicLink(at: link, withDestinationURL: source)
        let version = makePlaylistVersion(url: link, title: "Link")
        let item = PlaylistItem(title: "Link", versions: [version])
        let settings = AppSettings(defaults: InMemoryAppSettingsDefaults())
        settings.movesRejectedFiles = true
        let coordinator = PlaylistCoordinator(workspace: .init(items: [item]), settings: settings)

        coordinator.toggleRejection(versionIDs: [version.id], undoManager: nil)

        let failure = try #require(coordinator.rejectedFileMoveFailures.first)
        #expect(failure.fileName == link.lastPathComponent)
        #expect(failure.message.contains("symbolic link"))
        #expect(coordinator.workspace.allVersions.first?.isRejected == true)
        #expect(coordinator.workspace.allVersions.first?.file == version.file)
        #expect(try files.destinationOfSymbolicLink(atPath: link.path) == source.path)
        #expect(files.fileExists(atPath: source.path))
        #expect(!files.fileExists(atPath: folder.appendingPathComponent("Rejected").path))
    }

    @MainActor
    @Test func rejectionRestoreCollisionPreservesBothFilesWithUniqueName() throws {
        let url = try makeTemporaryAudioFile(name: "collision.wav")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let source = PlaylistFileReference.canonicalURL(for: url)
        let version = PlaylistVersion(file: .init(storedURL: source), metadata: .init())
        let item = PlaylistItem(title: "Track", versions: [version])
        let settings = AppSettings(defaults: InMemoryAppSettingsDefaults())
        settings.movesRejectedFiles = true
        let coordinator = PlaylistCoordinator(workspace: .init(items: [item]), settings: settings)
        let originalBytes = try Data(contentsOf: source)
        coordinator.toggleRejection(itemIDs: [item.id], undoManager: nil)
        let moved = try #require(coordinator.workspace.allVersions.first?.file)
        let occupied = Data("another file".utf8)
        try occupied.write(to: source)
        coordinator.toggleRejection(itemIDs: [item.id], undoManager: nil)
        #expect(try Data(contentsOf: source) == occupied)
        let restored = try #require(coordinator.workspace.allVersions.first?.file)
        #expect(restored.storedURL == source.deletingLastPathComponent().appendingPathComponent("collision 2.wav"))
        #expect(try Data(contentsOf: restored.storedURL) == originalBytes)
        #expect(!FileManager.default.fileExists(atPath: moved.storedURL.path))
        #expect(restored.rejectionOriginalURL == nil)
        #expect(coordinator.rejectedFileMoveFailures.isEmpty)
    }

    @MainActor
    @Test(arguments: [false, true])
    func rejectionCollisionRestoresOriginalUnlessRenamed(inFinder: Bool) throws {
        let source = PlaylistFileReference.canonicalURL(for: try makeTemporaryAudioFile(name: "Song.Mix.wav"))
        let parent = source.deletingLastPathComponent()
        let files = FileManager.default
        defer { try? files.removeItem(at: parent) }
        let folder = parent.appendingPathComponent("Rejected")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let first = folder.appendingPathComponent("Song.Mix.wav")
        let second = folder.appendingPathComponent("Song.Mix 2.wav")
        let third = folder.appendingPathComponent("Song.Mix 3.wav")
        let occupied = Data("previous bounce".utf8)
        try occupied.write(to: first)
        let bytes = try Data(contentsOf: source)
        let item = PlaylistItem(title: "Mix", versions: [.init(file: .init(storedURL: source), metadata: .init())])
        let missing = PlaylistItem(title: "Missing", versions: [.init(file: .init(storedURL: second), metadata: .init())])
        let settings = AppSettings(defaults: InMemoryAppSettingsDefaults())
        settings.movesRejectedFiles = true
        let coordinator = PlaylistCoordinator(workspace: .init(items: [item, missing]), settings: settings)
        coordinator.toggleRejection(itemIDs: [item.id], undoManager: nil)
        #expect(coordinator.rejectedFileMoveFailures.isEmpty)
        #expect(try Data(contentsOf: third) == bytes)
        #expect(!files.fileExists(atPath: second.path))
        let snapshot = try JSONEncoder().encode(coordinator.workspace)
        if inFinder { try files.moveItem(at: third, to: folder.appendingPathComponent("Custom.wav")) }
        let workspace = try JSONDecoder().decode(PlaylistWorkspace.self, from: snapshot)
        let reopened = PlaylistCoordinator(workspace: workspace, settings: settings)
        reopened.toggleRejection(itemIDs: [item.id], undoManager: nil)
        let expected = inFinder ? parent.appendingPathComponent("Custom.wav") : source
        #expect(reopened.rejectedFileMoveFailures.isEmpty)
        #expect(reopened.workspace.allVersions.first?.file.storedURL == expected)
        #expect(reopened.workspace.allVersions.first?.file.rejectionAssignedName == nil)
        #expect(try Data(contentsOf: expected) == bytes)
        #expect(try Data(contentsOf: first) == occupied)
    }

    @MainActor
    @Test(arguments: [true, false], [true, false])
    func locateRetainsRestoreDetailsOnlyForManagedFilesInRejected(managed: Bool, inRejected: Bool) async throws {
        let files = FileManager.default
        let temporary = PlaylistFileReference.canonicalURL(for: try makeTemporaryAudioFile(name: "Mix 2.wav"))
        let album = temporary.deletingLastPathComponent()
        defer { try? files.removeItem(at: album) }
        let folder = album.appendingPathComponent(inRejected ? "rejected" : "Other")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let located = folder.appendingPathComponent("Mix 2.wav")
        try files.moveItem(at: temporary, to: located)

        let original = album.appendingPathComponent("Old/Mix.wav")
        var missing = PlaylistFileReference(storedURL: album.appendingPathComponent("Old/Rejected/Mix 2.wav"))
        if managed {
            missing.rejectionOriginalURL = original
            missing.rejectionAssignedName = "Mix 2.wav"
        }
        let version = PlaylistVersion(file: missing, metadata: .init())
        var item = PlaylistItem(title: "Mix", versions: [version])
        item.isRejected = true
        let coordinator = PlaylistCoordinator(workspace: .init(items: [item]))
        await coordinator.locateFile(versionID: version.id, url: located)

        let linked = try #require(coordinator.workspace.allVersions.first?.file)
        let shouldRestore = managed && inRejected
        #expect(linked.storedURL == located)
        #expect(files.fileExists(atPath: located.path))
        #expect(linked.rejectionOriginalURL == (shouldRestore ? original : nil))
        #expect(linked.rejectionAssignedName == (shouldRestore ? "Mix 2.wav" : nil))

        coordinator.toggleRejection(itemIDs: [item.id], undoManager: nil)
        let expected = shouldRestore ? album.appendingPathComponent("Mix.wav") : located
        #expect(coordinator.rejectedFileMoveFailures.isEmpty)
        #expect(coordinator.workspace.allVersions.first?.file.storedURL == expected)
        #expect(files.fileExists(atPath: expected.path))
        #expect(files.fileExists(atPath: located.path) == !shouldRestore)
    }

    @MainActor
    @Test func clearingRejectionRestoresAfterTheFileOrItsFolderChanges() throws {
        let files = FileManager.default
        let settings = AppSettings(defaults: InMemoryAppSettingsDefaults())
        settings.movesRejectedFiles = true

        func rejectedSetup(_ name: String) throws -> (PlaylistCoordinator, PlaylistItem, URL) {
            let url = try makeTemporaryAudioFile(name: name)
            let source = PlaylistFileReference.canonicalURL(for: url)
            let item = PlaylistItem(title: "Track", versions: [.init(file: .init(storedURL: source), metadata: .init())])
            let coordinator = PlaylistCoordinator(workspace: .init(items: [item]), settings: settings)
            coordinator.toggleRejection(itemIDs: [item.id], undoManager: nil)
            #expect(coordinator.workspace.allVersions.first?.file.rejectionOriginalURL == source)
            return (coordinator, item, source)
        }
        func expectRestored(_ coordinator: PlaylistCoordinator, at url: URL) {
            #expect(coordinator.rejectedFileMoveFailures.isEmpty)
            #expect(files.fileExists(atPath: url.path))
            #expect(coordinator.workspace.allVersions.first?.file.storedURL.path == url.path)
            #expect(coordinator.workspace.allVersions.first?.file.rejectionOriginalURL == nil)
        }

        // The parent folder was renamed in Finder.
        let (renamedParent, parentItem, parentSource) = try rejectedSetup("parent.wav")
        let oldParent = parentSource.deletingLastPathComponent()
        let newParent = oldParent.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: newParent) }
        try files.moveItem(at: oldParent, to: newParent)
        renamedParent.toggleRejection(itemIDs: [parentItem.id], undoManager: nil)
        expectRestored(renamedParent, at: newParent.appendingPathComponent("parent.wav"))
        #expect(!files.fileExists(atPath: newParent.appendingPathComponent("Rejected").path))

        // The file was renamed inside Rejected.
        let (renamedFile, fileItem, fileSource) = try rejectedSetup("file.wav")
        defer { try? files.removeItem(at: fileSource.deletingLastPathComponent()) }
        let rejectedFolder = fileSource.deletingLastPathComponent().appendingPathComponent("Rejected")
        try files.moveItem(at: rejectedFolder.appendingPathComponent("file.wav"),
                           to: rejectedFolder.appendingPathComponent("renamed.wav"))
        renamedFile.toggleRejection(itemIDs: [fileItem.id], undoManager: nil)
        expectRestored(renamedFile, at: fileSource.deletingLastPathComponent().appendingPathComponent("renamed.wav"))

        // The file was moved back by hand; Reject moves it again afterwards.
        let (movedBack, backItem, backSource) = try rejectedSetup("back.wav")
        defer { try? files.removeItem(at: backSource.deletingLastPathComponent()) }
        let backRejected = backSource.deletingLastPathComponent().appendingPathComponent("Rejected/back.wav")
        try files.moveItem(at: backRejected, to: backSource)
        movedBack.toggleRejection(itemIDs: [backItem.id], undoManager: nil)
        expectRestored(movedBack, at: backSource)
        movedBack.toggleRejection(itemIDs: [backItem.id], undoManager: nil)
        #expect(files.fileExists(atPath: backRejected.path))
        #expect(movedBack.workspace.allVersions.first?.file.rejectionOriginalURL == backSource)
    }

    @MainActor
    @Test func movingVersionsBetweenRejectedAndKeptItemsMovesTheirFiles() throws {
        let urls = try ["out.wav", "in.wav", "stay.wav"].map { try makeTemporaryAudioFile(name: $0) }
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        let sources = urls.map(PlaylistFileReference.canonicalURL(for:))
        let rejected = sources.map {
            $0.deletingLastPathComponent().appendingPathComponent("Rejected").appendingPathComponent($0.lastPathComponent)
        }
        let versions = sources.map { PlaylistVersion(file: .init(storedURL: $0), metadata: .init()) }
        let rejectedItem = PlaylistItem(title: "Rejected", versions: [versions[0], versions[2]])
        let keptItem = PlaylistItem(title: "Kept", versions: [versions[1]])
        let settings = AppSettings(defaults: InMemoryAppSettingsDefaults())
        settings.movesRejectedFiles = true
        let coordinator = PlaylistCoordinator(workspace: .init(items: [rejectedItem, keptItem]), settings: settings)
        let files = FileManager.default
        func file(_ index: Int) -> PlaylistFileReference? {
            coordinator.workspace.allVersions.first { $0.id == versions[index].id }?.file
        }
        coordinator.toggleRejection(itemIDs: [rejectedItem.id], undoManager: nil)
        #expect(files.fileExists(atPath: rejected[0].path))

        // Out of a rejected item: the file returns, and Undo moves it back.
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        #expect(coordinator.moveVersions([versions[0].id], to: keptItem.id, before: nil, undoManager: undo))
        undo.endUndoGrouping()
        #expect(files.fileExists(atPath: sources[0].path))
        #expect(file(0)?.rejectionOriginalURL == nil)
        #expect(files.fileExists(atPath: rejected[2].path))
        undo.undo()
        #expect(files.fileExists(atPath: rejected[0].path))
        #expect(file(0)?.storedURL.path == rejected[0].path)
        undo.redo()
        #expect(files.fileExists(atPath: sources[0].path))
        #expect(file(0)?.rejectionOriginalURL == nil)

        // Into a rejected item: the file follows the setting.
        settings.movesRejectedFiles = false
        #expect(coordinator.moveVersions([versions[1].id], to: rejectedItem.id, before: nil, undoManager: nil))
        #expect(files.fileExists(atPath: sources[1].path))
        #expect(coordinator.moveVersions([versions[1].id], to: keptItem.id, before: nil, undoManager: nil))
        settings.movesRejectedFiles = true
        #expect(coordinator.moveVersions([versions[1].id], to: rejectedItem.id, before: nil, undoManager: nil))
        #expect(files.fileExists(atPath: rejected[1].path))
        #expect(file(1)?.rejectionOriginalURL == sources[1])
        #expect(coordinator.rejectedFileMoveFailures.isEmpty)
    }

    @MainActor
    @Test func rejectUndoesAndRedoesAsOneEdit() {
        let a = PlaylistItem(title: "A", versions: ["a1", "a2"].map { makeVersion("\($0).wav") })
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [a]))
        let undo = UndoManager()
        undo.groupsByEvent = false

        undo.beginUndoGrouping()
        #expect(coordinator.toggleRejection(itemIDs: [a.id], versionIDs: [a.versions[0].id], undoManager: undo))
        undo.endUndoGrouping()
        #expect(undo.undoActionName == "Reject")
        #expect(coordinator.workspace.items[0].isRejected)
        #expect(coordinator.workspace.items[0].keyVersion?.id == a.versions[1].id)

        undo.undo()
        #expect(!coordinator.workspace.items[0].isRejected)
        #expect(coordinator.workspace.allVersions.allSatisfy { !$0.isRejected })
        #expect(coordinator.workspace.items[0].keyVersion?.id == a.versions[0].id)
        undo.redo()
        #expect(coordinator.workspace.items[0].isRejected)
        #expect(coordinator.workspace.items[0].versions[0].isRejected)

        undo.beginUndoGrouping()
        coordinator.toggleRejection(itemIDs: [a.id], versionIDs: [a.versions[0].id], undoManager: undo)
        undo.endUndoGrouping()
        #expect(undo.undoActionName == "Clear Rejection")
        #expect(!coordinator.workspace.items[0].isRejected)

        // Undo rebases by stable ID: a reorder made since keeps its order.
        undo.undo()
        #expect(coordinator.workspace.items[0].isRejected)
        #expect(coordinator.reorderVersion(a.versions[1].id, before: a.versions[0].id))
        #expect(coordinator.workspace.items[0].versions.map(\.isRejected) == [false, true])
    }

    @MainActor
    @Test func compareSwitchingSkipsRejectedLanesAndRejectingKeepsTheActiveLane() async throws {
        let urls = try ["lane-a.wav", "lane-b.wav", "lane-c.wav"].map { try makeTemporaryAudioFile(name: $0) }
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        let versions = urls.map { makePlaylistVersion(url: $0, title: $0.lastPathComponent) }
        let ids = versions.map(\.id)
        let item = PlaylistItem(title: "Takes", versions: versions)
        let coordinator = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [item]))
        let controller = coordinator.controller
        let undo = UndoManager()
        undo.groupsByEvent = false
        await coordinator.enterComparison(itemID: item.id)
        let context = coordinator.runtimeContext
        #expect(controller.session.activeTrackID == ids[0])

        // The lane menu targets the right-clicked lane.
        undo.beginUndoGrouping()
        #expect(coordinator.toggleRejection(versionIDs: [ids[1]], undoManager: undo))
        undo.endUndoGrouping()
        #expect(controller.session.tracks.map(\.loadedTrack.isRejected) == [false, true, false])
        #expect(coordinator.runtimeContext == context)

        coordinator.next()
        #expect(controller.session.activeTrackID == ids[2])
        coordinator.next()
        #expect(controller.session.activeTrackID == ids[0])
        coordinator.previous()
        #expect(controller.session.activeTrackID == ids[2])
        // A number hotkey names a lane by position, rejected or not.
        controller.selectTrackForHotkey(2)
        #expect(controller.session.activeTrackID == ids[1])

        // The Playlist menu's command targets the active lane, which stays
        // active and audible.
        controller.selectActiveTrack(ids[0])
        let presentation = PlaylistPresentationState()
        presentation.selection = [.item(item.id)]
        let command = PlaylistCommandContext(coordinator: coordinator, presentation: presentation, undoManager: undo)
        #expect(!command.canToggleRejection)
        #expect(PlaylistOrganizationAvailability(command).canReject)
        command.toggleRejection()
        #expect(coordinator.workspace.items[0].versions.map(\.isRejected) == [false, true, false])
        undo.beginUndoGrouping()
        if let active = coordinator.activeComparisonVersionID {
            #expect(coordinator.toggleRejection(versionIDs: [active], undoManager: undo))
        }
        undo.endUndoGrouping()
        #expect(controller.session.activeTrackID == ids[0])
        #expect(coordinator.runtimeContext == context)
        #expect(coordinator.workspace.items[0].versions.map(\.isRejected) == [true, true, false])
        // From a rejected active lane, Switch Track goes to the next
        // non-rejected lane; with none left to switch to, it is disabled.
        coordinator.next()
        #expect(controller.session.activeTrackID == ids[2])
        #expect(!controller.session.canSwitchPlayback)
        #expect(!coordinator.canNext)

        // Undo clears the flag on the lane in place.
        undo.undo()
        #expect(controller.session.tracks.map(\.loadedTrack.isRejected) == [false, true, false])
        #expect(coordinator.runtimeContext == context)
        #expect(controller.session.canSwitchPlayback)

        // Blind Listening switches in its shuffled, displayed order.
        controller.setBlindListeningMode(true) { Array($0.reversed()) }
        let displayed = controller.session.tracks.map(\.id)
        controller.selectActiveTrack(displayed[0])
        let expected = displayed.dropFirst().first { $0 != ids[1] }
        controller.selectNextTrack()
        #expect(controller.session.activeTrackID == expected)
        #expect(controller.session.activeTrackID != ids[1])

        // Leaving compare: the playlist shows the lane's rejection.
        await coordinator.backToPlaylist()
        #expect(coordinator.workspace.items[0].versions.map(\.isRejected) == [false, true, false])
    }

    @MainActor
    private func waitFor(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for the condition")
    }

    private func makePlaylistVersion(url: URL, title: String, artist: String? = nil, duration: TimeInterval = 2) -> PlaylistVersion {
        PlaylistVersion(
            file: PlaylistWorkspaceStore.makeFileReference(for: url),
            metadata: PlaylistMetadata(
                title: title,
                artist: artist,
                duration: duration,
                sampleRate: 44_100,
                channelCount: 1,
                fileFormatDescription: "WAV",
                displayName: url.lastPathComponent
            )
        )
    }

    private func makeLoadedTrack(
        for url: URL,
        title: String? = nil,
        artist: String? = nil,
        duration: TimeInterval = 2
    ) -> LoadedTrack {
        LoadedTrack(
            url: url,
            displayName: url.lastPathComponent,
            fileFormatDescription: "WAV",
            duration: duration,
            sampleRate: 44_100,
            channelCount: 1,
            title: title,
            artist: artist
        )
    }

    private func makeTemporaryAudioFile(name: String, duration: TimeInterval = 2) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let url = directory.appendingPathComponent(name)
        guard let format = AVAudioFormat(
            standardFormatWithSampleRate: 44_100,
            channels: 1
        ) else {
            throw CoordinatorTestError.audioFormat
        }
        let frameCount = AVAudioFrameCount(max(1, Int((44_100 * duration).rounded())))
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: frameCount
        ) else {
            throw CoordinatorTestError.audioFormat
        }
        buffer.frameLength = frameCount
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }
}

private actor CoordinatorLoadGate {
    private var started = false
    private var released = false

    func markStarted() {
        started = true
    }

    func waitUntilStarted() async {
        while !started {
            await Task.yield()
        }
    }

    func waitUntilReleased() async {
        while !released {
            await Task.yield()
        }
    }

    func release() {
        released = true
    }
}

private struct CoordinatorTestAudioLoader: AudioFileLoading {
    let tracks: [URL: LoadedTrack]
    var gate: CoordinatorLoadGate?

    func loadTrackMetadata(from url: URL) async throws -> LoadedTrack {
        if let gate {
            await gate.markStarted()
            await gate.waitUntilReleased()
        }
        guard let track = tracks[url] else {
            throw PlaybackError.failedToOpenFile(url)
        }
        return track
    }

    func makeAudioFile(from url: URL) throws -> AVAudioFile {
        try AVAudioFile(forReading: url)
    }
}

private enum CoordinatorTestError: Error {
    case audioFormat
}
