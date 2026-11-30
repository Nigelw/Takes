import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Takes

struct TrackDropHighlightTests {
    @Test
    func emptyTrackRowUsesDropHighlightWhenTargeted() {
        #expect(TrackDropHighlight.empty(isTargeted: true) == .dropTarget)
    }

    @Test
    func emptyTrackRowUsesDefaultHighlightWhenNotTargeted() {
        #expect(TrackDropHighlight.empty(isTargeted: false) == .normal)
    }

    @Test
    func trackReorderDragUsesPrivateTakesType() {
        // A private marker type: external drags (Finder file drags carry a
        // plain-text path flavor) must never match the reorder-only drop target.
        #expect(TrackReorderDrag.contentType.identifier == "com.nigelwarren.takes.track-reorder")
        #expect(!UTType.fileURL.conforms(to: TrackReorderDrag.contentType))
        #expect(!UTType.plainText.conforms(to: TrackReorderDrag.contentType))
    }

    @Test
    func trackRowDropTargetAcceptsReorderAndFileDrops() {
        #expect(TrackRowDropTarget.acceptedContentTypeIdentifiers == [
            TrackReorderDrag.contentType.identifier,
            UTType.fileURL.identifier
        ])
    }

    @Test
    func trackRowDropKindPrioritizesReorderDragsOverFileDrops() {
        // A reorder drag carries the track's file URL too (for dragging out of
        // the window), so the reorder marker decides the kind when both exist.
        #expect(TrackRowDropKind.kind(hasFileURLs: true, hasReorderItems: true) == .reorder)
        #expect(TrackRowDropKind.kind(hasFileURLs: true, hasReorderItems: false) == .file)
        #expect(TrackRowDropKind.kind(hasFileURLs: false, hasReorderItems: true) == .reorder)
        #expect(TrackRowDropKind.kind(hasFileURLs: false, hasReorderItems: false) == nil)
    }

    @Test
    func trackReorderInsertionPlacementUsesDropLocation() {
        #expect(TrackReorderInsertionPlacement.location(y: 10, rowHeight: 100) == .before)
        #expect(TrackReorderInsertionPlacement.location(y: 60, rowHeight: 100) == .after)
    }

    @MainActor
    @Test
    func compareDragPreviewKeepsItsGrabOffset() {
        let bounds = NSRect(x: 0, y: 0, width: 340, height: 22)
        let image = NSImage(size: NSSize(width: 368, height: 104))
        let badge = NSPoint(x: 10, y: 11)
        let title = NSPoint(x: 100, y: 15)
        let badgePreview = LaneDragPreview(image: image, grab: badge, sourceBounds: bounds)
        let titlePreview = LaneDragPreview(image: image, grab: title, sourceBounds: bounds)
        let initialFrame = badgePreview.frame(at: badge)
        #expect(initialFrame == titlePreview.frame(at: title))
        #expect(initialFrame.minX + LaneDragPreview.shadowInsets.leading == bounds.minX)
        #expect(initialFrame.minY + LaneDragPreview.shadowInsets.bottom + 23 == bounds.midY)

        let pointer = NSPoint(x: 150, y: 40)
        #expect(badgePreview.frame(at: pointer) == initialFrame.offsetBy(dx: 140, dy: 29))
        #expect(titlePreview.frame(at: pointer) == initialFrame.offsetBy(dx: 50, dy: 25))
    }

    @MainActor
    @Test(arguments: [-1.0, 1.0])
    func playlistRowDragLimitsAutoscrollStep(direction: Double) async throws {
        let items = (0..<30).map { index in
            PlaylistItem(title: "Track \(index)", versions: [
                PlaylistVersion(
                    file: PlaylistFileReference(storedURL: URL(fileURLWithPath: "/tmp/autoscroll-\(index).wav")),
                    metadata: PlaylistMetadata(displayName: "Track \(index)")
                )
            ])
        }
        let playlist = PlaylistCoordinator(workspace: PlaylistWorkspace(items: items))
        let controller = PlaylistOutlineController(
            playlist: playlist, presentation: PlaylistPresentationState(), artworkStore: PlaylistArtworkStore()
        )
        let scroll = controller.makeScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 360, height: 220)
        let outline = try #require(scroll.documentView as? PlaylistNSOutlineView)
        controller.update(
            items: items, fileIssues: [:], currentItemID: nil, currentVersionID: nil,
            isPlaying: false, isActive: true, moveRevision: 0, reduceMotion: true, metadataFields: []
        )
        let clipView = scroll.contentView
        #expect(clipView.contentInsets.top == 0)
        #expect(clipView.contentInsets.bottom == 0)
        clipView.scroll(to: NSPoint(x: 0, y: 500))
        let visible = outline.convert(clipView.bounds, from: clipView)
        let proposed = visible.offsetBy(dx: 0, dy: 200 * direction)
        let baseline = outline.adjustScroll(proposed)
        let session = NSDraggingSession()
        let row = try #require(outline.item(atRow: 10))

        controller.outlineView(outline, draggingSession: session, willBeginAt: .zero, forItems: [row])
        try await Task.sleep(for: .milliseconds(50))

        #expect(outline.adjustScroll(proposed).minY == visible.minY + 30 * direction)

        let center = NotificationCenter.default
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        #expect(outline.adjustScroll(proposed) == baseline)
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        #expect(direction * (outline.adjustScroll(proposed).minY - visible.minY) <= 30)

        controller.outlineView(outline, draggingSession: session, endedAt: .zero, operation: [])
        #expect(outline.adjustScroll(proposed) == baseline)
    }

    @MainActor
    @Test(arguments: [false, true])
    func playlistOutlineShowsAnAlertForDropsPastVersionLimit(dragVersionRows: Bool) throws {
        func makeVersion(_ name: String) -> PlaylistVersion {
            PlaylistVersion(
                file: PlaylistFileReference(storedURL: URL(fileURLWithPath: "/tmp/\(name).wav")),
                metadata: PlaylistMetadata(displayName: name)
            )
        }

        let limit = PlaylistWorkspace.maximumVersionsPerItem
        let destination = PlaylistItem(title: "Destination", versions: (1..<limit).map { makeVersion("Take \($0)") })
        let source = PlaylistItem(title: "Source", versions: [makeVersion("First"), makeVersion("Second")])
        let single = PlaylistItem(title: "Single", versions: [makeVersion("Single")])
        let workspace = PlaylistWorkspace(items: [destination, source, single])
        let playlist = PlaylistCoordinator(workspace: workspace)
        let presentation = PlaylistPresentationState()
        if dragVersionRows { presentation.expanded.insert(source.id) }
        let controller = PlaylistOutlineController(
            playlist: playlist, presentation: presentation, artworkStore: PlaylistArtworkStore()
        )
        let scroll = controller.makeScrollView()
        let outline = try #require(scroll.documentView as? NSOutlineView)
        controller.update(
            items: workspace.items, fileIssues: [:], currentItemID: nil, currentVersionID: nil,
            isPlaying: false, isActive: true, moveRevision: 0, reduceMotion: true, metadataFields: []
        )

        let info = PlaylistTestDraggingInfo(source: outline)
        let session = NSDraggingSession()
        let target = try #require(outline.item(atRow: 0))
        let onItem = NSOutlineViewDropOnItemIndex
        let sourceRows = dragVersionRows ? [2, 3] : [1]
        let sources = try sourceRows.map { row in try #require(outline.item(atRow: row)) }
        controller.outlineView(outline, draggingSession: session, willBeginAt: .zero, forItems: sources)

        #expect(controller.outlineView(outline, validateDrop: info, proposedItem: target, proposedChildIndex: onItem) == .move)
        #expect(playlist.versionLimitAlert == nil)
        #expect(!controller.outlineView(outline, acceptDrop: info, item: target, childIndex: onItem))
        #expect(playlist.workspace == workspace)
        #expect(playlist.versionLimitAlert == .group(limit: limit))
        playlist.dismissVersionLimitAlert()

        let oneSourceRow = try #require(outline.item(atRow: 2))
        controller.outlineView(outline, draggingSession: session, willBeginAt: .zero, forItems: [oneSourceRow])

        #expect(controller.outlineView(outline, validateDrop: info, proposedItem: target, proposedChildIndex: onItem) == .move)
        #expect(controller.outlineView(outline, acceptDrop: info, item: target, childIndex: onItem))
        #expect(playlist.workspace.items.first?.versions.count == limit)
        if dragVersionRows {
            #expect(presentation.selection == [.version(source.versions[0].id)])
            #expect(presentation.expanded.contains(destination.id))
            #expect(playlist.workspace.items[1].versions == Array(source.versions.dropFirst()))
            #expect(playlist.workspace.items.last == single)
        } else {
            #expect(presentation.selection == [.item(destination.id)])
            #expect(!presentation.expanded.contains(destination.id))
            #expect(playlist.workspace.items.last == source)
        }
    }

    @MainActor
    @Test(arguments: [0, 1, 3])
    func playlistOutlineInsertsDraggedTracksAtAnExpandedGroupsDropIndex(insertion: Int) throws {
        func makeVersion(_ name: String) -> PlaylistVersion {
            PlaylistVersion(
                file: PlaylistFileReference(storedURL: URL(fileURLWithPath: "/tmp/\(name).wav")),
                metadata: PlaylistMetadata(displayName: name)
            )
        }

        let destination = PlaylistItem(title: "Destination", versions: (1...3).map { makeVersion("Take \($0)") })
        let source = PlaylistItem(title: "Source", versions: [makeVersion("First"), makeVersion("Second")])
        let single = PlaylistItem(title: "Single", versions: [makeVersion("Single")])
        let playlist = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [destination, source, single]))
        let presentation = PlaylistPresentationState()
        presentation.expanded.insert(destination.id)
        let controller = PlaylistOutlineController(
            playlist: playlist, presentation: presentation, artworkStore: PlaylistArtworkStore()
        )
        let scroll = controller.makeScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 360, height: 240)
        let outline = try #require(scroll.documentView as? PlaylistNSOutlineView)
        controller.update(
            items: playlist.workspace.items, fileIssues: [:], currentItemID: nil, currentVersionID: nil,
            isPlaying: false, isActive: true, moveRevision: 0, reduceMotion: true, metadataFields: []
        )

        let info = PlaylistTestDraggingInfo(source: outline)
        let session = NSDraggingSession()
        let target = try #require(outline.item(atRow: 0))
        let sources = try [4, 5].map { row in try #require(outline.item(atRow: row)) }
        controller.outlineView(outline, draggingSession: session, willBeginAt: .zero, forItems: sources)

        #expect(controller.outlineView(outline, validateDrop: info, proposedItem: nil, proposedChildIndex: 0) == .move)
        let trackLine = try #require(outline.dropInsertionLine)
        let trackRow = outline.rect(ofRow: 0)
        #expect(trackLine.frame.minX == PlaylistRowMetrics.highlightRect(in: trackRow).minX)
        #expect(trackLine.frame.maxX == PlaylistRowMetrics.highlightRect(in: trackRow).maxX)

        #expect(controller.outlineView(
            outline, validateDrop: info, proposedItem: target, proposedChildIndex: NSOutlineViewDropOnItemIndex
        ) == .move)
        #expect(outline.dropInsertionLine == nil)
        #expect(outline.draggingDestinationFeedbackStyle == .regular)

        #expect(controller.outlineView(outline, validateDrop: info, proposedItem: target, proposedChildIndex: insertion) == .move)
        let versionLine = try #require(outline.dropInsertionLine)
        let versionRow = outline.rect(ofRow: min(insertion + 1, destination.versions.count))
        #expect(versionLine.frame.height == 8)
        #expect(versionLine.frame.minX + versionLine.frame.height / 2 == versionRow.minX + PlaylistRowMetrics.versionMarkCenterX)
        #expect(versionLine.frame.midY == (insertion == destination.versions.count ? versionRow.maxY : versionRow.minY))
        #expect(controller.outlineView(outline, acceptDrop: info, item: target, childIndex: insertion))
        controller.outlineView(outline, draggingSession: session, endedAt: .zero, operation: .move)
        #expect(outline.dropInsertionLine == nil)

        var expected = destination.versions
        expected.insert(contentsOf: source.versions + single.versions, at: insertion)
        #expect(playlist.workspace.items.map(\.id) == [destination.id])
        #expect(playlist.workspace.items.first?.versions == expected)
        #expect(presentation.expanded.contains(destination.id))
        #expect(presentation.selection == [.item(destination.id)])
    }

    @MainActor
    @Test
    func comparisonDisablesRetainedOutlineAndPlaylistSelectionCommands() async throws {
        let versions = ["Take 1", "Take 2"].map { name in
            PlaylistVersion(
                file: PlaylistFileReference(storedURL: URL(fileURLWithPath: "/tmp/\(UUID()).wav")),
                metadata: PlaylistMetadata(duration: 2, sampleRate: 44_100, channelCount: 1, displayName: name)
            )
        }
        let item = PlaylistItem(title: "Takes", versions: versions)
        let playlist = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [item]))
        let presentation = PlaylistPresentationState()
        presentation.expanded = [item.id]
        let command = PlaylistCommandContext(coordinator: playlist, presentation: presentation, undoManager: nil)
        let controller = PlaylistOutlineController(
            playlist: playlist, presentation: presentation, artworkStore: PlaylistArtworkStore()
        )
        let scroll = controller.makeScrollView()
        let outline = try #require(scroll.documentView as? PlaylistNSOutlineView)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        defer { window.close() }

        func updateOutline() {
            controller.update(
                items: playlist.workspace.items, fileIssues: [:], currentItemID: nil, currentVersionID: nil,
                isPlaying: false, isActive: playlist.mode == .playlist, moveRevision: 0,
                reduceMotion: true, metadataFields: []
            )
        }

        updateOutline()
        #expect(window.makeFirstResponder(outline))
        #expect(window.firstResponder === outline)
        outline.selectRowIndexes([0], byExtendingSelection: false)
        #expect(presentation.selection == [.item(item.id)])

        await playlist.enterComparison(itemID: item.id)
        try #require(playlist.mode.itemID == item.id)
        // The live mode changes before SwiftUI updates the retained AppKit view.
        outline.selectAll(nil)
        command.selectAll()
        command.deselectAll()
        #expect(outline.selectedRowIndexes == [0])
        #expect(presentation.selection == [.item(item.id)])

        updateOutline()
        #expect(window.firstResponder !== outline)
        #expect(!outline.acceptsFirstResponder)
        #expect(!outline.canBecomeKeyView)

        await playlist.backToPlaylist()
        updateOutline()
        #expect(outline.acceptsFirstResponder)
        outline.selectAll(nil)
        #expect(presentation.selection == Set(presentation.visibleRows(in: playlist.workspace)))
    }

    @Test
    func droppedFolderRecursivelyResolvesAudioFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let nested = root.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let directAudio = root.appending(path: "direct.wav")
        let ignoredText = root.appending(path: "notes.txt")
        let nestedAudio = nested.appending(path: "nested.m4a")
        let directInputAudio = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mp3")
        try Data().write(to: directAudio)
        try Data().write(to: ignoredText)
        try Data().write(to: nestedAudio)
        try Data().write(to: directInputAudio)
        defer { try? FileManager.default.removeItem(at: directInputAudio) }

        let resolvedURLs = AppOpenedURLResolver.audioFileURLs(from: [root, directInputAudio])

        #expect(
            resolvedURLs.map { $0.resolvingSymlinksInPath() }
                == [directAudio, nestedAudio, directInputAudio].map { $0.resolvingSymlinksInPath() }
        )
    }

    @Test
    func importActionMenuOffersFinderSelectionAndMusicSelection() {
        #expect(ImportActionMenuItem.dropdownItems.map(\.title) == [
            "Open Streaming URL...",
            "Quick Open from Finder",
            "Quick Open from Apple Music"
        ])
    }

    @MainActor
    @Test
    func openFileCommandStateControlsImporterPresentation() {
        let state = OpenFileCommandState()

        #expect(!state.isImportingTracks)

        state.presentOpenDialog()

        #expect(state.isImportingTracks)

        state.dismissOpenDialog()

        #expect(!state.isImportingTracks)
    }

    @MainActor
    @Test
    func openFileCommandStateControlsStreamingURLPromptPresentation() {
        let state = OpenFileCommandState()

        #expect(!state.isPromptingForStreamingURL)

        state.presentStreamingURLPrompt()

        #expect(state.isPromptingForStreamingURL)

        state.dismissStreamingURLPrompt()

        #expect(!state.isPromptingForStreamingURL)
    }

    @MainActor
    @Test
    func openFileCommandStateSubmitsStreamingURLAction() {
        var submittedURLString: String?
        let state = OpenFileCommandState(loadStreamingURL: { urlString, commandState in
            submittedURLString = urlString
            commandState.dismissStreamingURLPrompt()
        })

        state.presentStreamingURLPrompt()
        state.streamingURLText = "  https://open.spotify.com/track/example  "
        state.submitStreamingURL()

        #expect(submittedURLString == "https://open.spotify.com/track/example")
        #expect(!state.isPromptingForStreamingURL)
        #expect(state.streamingURLText.isEmpty)
    }

    @MainActor
    @Test
    func openFileCommandStateOpensAutomationStreamingURLInPrompt() {
        var submittedURLString: String?
        let state = OpenFileCommandState(loadStreamingURL: { urlString, _ in
            submittedURLString = urlString
        })

        state.openStreamingURL("https://www.youtube.com/watch?v=XPL_qGqSJxA")

        #expect(submittedURLString == "https://www.youtube.com/watch?v=XPL_qGqSJxA")
        #expect(state.isPromptingForStreamingURL)
        #expect(state.streamingURLText == "https://www.youtube.com/watch?v=XPL_qGqSJxA")
        #expect(state.streamingURLStatus.isWorking)
    }

    @MainActor
    @Test
    func openFileCommandStateKeepsStreamingPromptOpenWhileLoading() {
        var submittedURLString: String?
        let state = OpenFileCommandState(loadStreamingURL: { urlString, _ in
            submittedURLString = urlString
        })

        state.presentStreamingURLPrompt()
        state.streamingURLText = "https://open.spotify.com/track/example"
        state.submitStreamingURL()

        #expect(submittedURLString == "https://open.spotify.com/track/example")
        #expect(state.isPromptingForStreamingURL)
        #expect(state.streamingURLStatus.isWorking)
        #expect(!state.streamingURLText.isEmpty)
    }

    @MainActor
    @Test
    func openFileCommandStateCancelsRegisteredStreamingTaskOnDismiss() async {
        let recorder = StreamingURLCancellationRecorder()
        let state = OpenFileCommandState(loadStreamingURL: { _, commandState in
            let taskID = UUID()
            let task = Task {
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch is CancellationError {
                    await recorder.recordCancellation()
                } catch {
                }
                await MainActor.run {
                    commandState.finishStreamingURLTask(id: taskID)
                }
            }
            commandState.registerStreamingURLTask(task, id: taskID)
        })

        state.presentStreamingURLPrompt()
        state.streamingURLText = "https://www.youtube.com/watch?v=XPL_qGqSJxA"
        state.submitStreamingURL()
        state.dismissStreamingURLPrompt()

        #expect(await recorder.waitForCancellation())

        // `dismissStreamingURLPrompt()` clears both of these synchronously.
        #expect(!state.isPromptingForStreamingURL)
        #expect(!state.streamingURLStatus.isWorking)
    }

    @MainActor
    @Test
    func openFileCommandStatePerformsAppleMusicSelectionAction() {
        var loadCount = 0
        let state = OpenFileCommandState(loadAppleMusicSelection: {
            loadCount += 1
        })

        state.openAppleMusicSelection()

        #expect(loadCount == 1)
    }

    @MainActor
    @Test
    func openFileCommandStatePerformsFinderSelectionAction() {
        var loadCount = 0
        let state = OpenFileCommandState(loadFinderSelection: {
            loadCount += 1
        })

        state.openFinderSelection()

        #expect(loadCount == 1)
    }

    @MainActor
    @Test
    func openFileCommandStatePerformsShowActiveTrackInFinderAction() {
        var showCount = 0
        let state = OpenFileCommandState(showActiveTrackInFinder: {
            showCount += 1
        })

        state.showActiveTrackInFinder()

        #expect(showCount == 1)
    }

    @MainActor
    @Test
    func openFileCommandStatePerformsClearAllTracksAction() {
        var clearCount = 0
        let state = OpenFileCommandState(clearAllTracks: {
            clearCount += 1
        })

        state.clearAllTracks()

        #expect(clearCount == 1)
    }

    @Test
    func finderSelectionResolverReturnsAudioFileURLs() throws {
        let wav = URL(fileURLWithPath: "/tmp/selection.wav")
        let mp3 = URL(fileURLWithPath: "/tmp/selection.mp3")

        #expect(try FinderSelectionResolver.audioFileURLs(from: [wav, mp3]) == [wav, mp3])
    }

    @Test
    func finderSelectionResolverReturnsAudioFilesFromMixedSelection() throws {
        let wav = URL(fileURLWithPath: "/tmp/selection.wav")
        let text = URL(fileURLWithPath: "/tmp/notes.txt")
        let mp3 = URL(fileURLWithPath: "/tmp/selection.mp3")

        #expect(try FinderSelectionResolver.audioFileURLs(from: [wav, text, mp3]) == [wav, mp3])
    }

    @Test
    func finderSelectionResolverRecursivelyFindsAudioFilesInFolders() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let nested = root.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let directAudio = root.appending(path: "direct.wav")
        let ignoredText = root.appending(path: "notes.txt")
        let nestedAudio = nested.appending(path: "nested.m4a")
        let directInputAudio = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mp3")
        try Data().write(to: directAudio)
        try Data().write(to: ignoredText)
        try Data().write(to: nestedAudio)
        try Data().write(to: directInputAudio)
        defer { try? FileManager.default.removeItem(at: directInputAudio) }

        let resolvedURLs = try FinderSelectionResolver.audioFileURLs(from: [root, directInputAudio])

        #expect(
            resolvedURLs.map { $0.resolvingSymlinksInPath() }
                == [directAudio, nestedAudio, directInputAudio].map { $0.resolvingSymlinksInPath() }
        )
    }

    @Test
    func finderSelectionResolverRejectsEmptySelection() {
        #expect(throws: PlaybackError.librarySelectionFailed("Finder has no selected files.")) {
            try FinderSelectionResolver.audioFileURLs(from: [])
        }
    }

    @Test
    func finderSelectionResolverRejectsSelectionWithNoAudioFiles() {
        let text = URL(fileURLWithPath: "/tmp/notes.txt")

        #expect(throws: PlaybackError.librarySelectionFailed("No audio files are selected in the Finder.")) {
            try FinderSelectionResolver.audioFileURLs(from: [text])
        }
    }

    @Test
    func finderSelectionResolverRejectsFolderSelectionWithNoAudioFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let nested = root.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data().write(to: root.appending(path: "notes.txt"))
        try Data().write(to: nested.appending(path: "image.png"))

        #expect(throws: PlaybackError.librarySelectionFailed("No audio files are selected in the Finder.")) {
            try FinderSelectionResolver.audioFileURLs(from: [root])
        }
    }

    @MainActor
    @Test
    func appFileOpenRouterQueuesURLsWithTheirDestinationUntilHandlerIsConfigured() {
        let router = AppFileOpenRouter()
        let earlyURL = URL(fileURLWithPath: "/tmp/early.wav")
        let earlySecondURL = URL(fileURLWithPath: "/tmp/early-second.wav")
        let laterURL = URL(fileURLWithPath: "/tmp/later.mp3")
        var handledURLBatches: [[URL]] = []
        var destinations: [PlaylistImportDestination] = []

        router.open([earlySecondURL, earlyURL], modifierFlags: .shift)
        router.open([laterURL])

        #expect(handledURLBatches.isEmpty)

        router.setHandler { urls, destination in
            handledURLBatches.append(urls)
            destinations.append(destination)
        }

        #expect(handledURLBatches == [[earlySecondURL, earlyURL], [laterURL]])
        #expect(destinations == [.newComparison, .playlist])

        router.open([earlyURL], modifierFlags: .shift)

        #expect(handledURLBatches == [[earlySecondURL, earlyURL], [laterURL], [earlyURL]])
        #expect(destinations == [.newComparison, .playlist, .newComparison])
    }

    @MainActor
    @Test
    func appFileOpenRouterQueuesAutomationFileURLsUntilHandlerIsConfigured() {
        let router = AppFileOpenRouter()
        let earlyURL = URL(string: "takes://open-file?url=file%3A%2F%2F%2Ftmp%2Fearly.wav")!
        let laterURL = URL(string: "takes://open-file?url=file%3A%2F%2F%2Ftmp%2Flater.mp3&url=file%3A%2F%2F%2Ftmp%2Fthird.m4a")!
        var handledURLBatches: [[URL]] = []

        router.open([earlyURL], modifierFlags: .shift)

        #expect(handledURLBatches.isEmpty)

        router.setHandler { urls, destination in
            #expect(destination == .playlist)
            handledURLBatches.append(urls)
        }

        #expect(handledURLBatches == [[URL(fileURLWithPath: "/tmp/early.wav")]])

        router.open([laterURL])

        #expect(handledURLBatches == [
            [URL(fileURLWithPath: "/tmp/early.wav")],
            [
                URL(fileURLWithPath: "/tmp/later.mp3"),
                URL(fileURLWithPath: "/tmp/third.m4a")
            ]
        ])
    }

    @MainActor
    @Test
    func appFileOpenRouterQueuesStreamingURLsUntilHandlerIsConfigured() {
        let router = AppFileOpenRouter()
        let earlyURL = URL(string: "takes://open-url?url=https%3A%2F%2Fmusic.apple.com%2Fus%2Falbum%2Fexample%2F123%3Fi%3D456")!
        let laterURL = URL(string: "takes://open-url?url=https%3A%2F%2Fopen.spotify.com%2Ftrack%2Fabc")!
        var handledURLBatches: [[String]] = []

        router.open([earlyURL])

        #expect(handledURLBatches.isEmpty)

        router.setStreamingURLHandler { urlStrings in
            handledURLBatches.append(urlStrings)
        }

        #expect(handledURLBatches == [["https://music.apple.com/us/album/example/123?i=456"]])

        router.open([laterURL])

        #expect(handledURLBatches == [
            ["https://music.apple.com/us/album/example/123?i=456"],
            ["https://open.spotify.com/track/abc"]
        ])
    }

    @Test
    func appOpenedURLResolverExtractsStreamingURLsFromTakesAutomationScheme() {
        let url = URL(string: "takes://open-url?url=https%3A%2F%2Fmusic.youtube.com%2Fwatch%3Fv%3Dabc")!

        #expect(AppOpenedURLResolver.streamingURLString(from: url) == "https://music.youtube.com/watch?v=abc")
        #expect(AppOpenedURLResolver.streamingURLStrings(from: [url]) == ["https://music.youtube.com/watch?v=abc"])
    }

    @Test
    func appOpenedURLResolverExtractsUnescapedStreamingURLFromTakesAutomationScheme() {
        let url = URL(string: "takes://open-url?url=https://www.youtube.com/watch?v=XPL_qGqSJxA")!

        #expect(AppOpenedURLResolver.streamingURLString(from: url) == "https://www.youtube.com/watch?v=XPL_qGqSJxA")
        #expect(AppOpenedURLResolver.streamingURLStrings(from: [url]) == ["https://www.youtube.com/watch?v=XPL_qGqSJxA"])
    }

    @Test
    func appOpenedURLResolverExtractsAudioFilesFromTakesAutomationScheme() {
        let url = URL(string: "takes://open-file?url=file%3A%2F%2F%2Ftmp%2Ffirst.wav&url=file%3A%2F%2F%2Ftmp%2Fsecond.m4a")!

        #expect(AppOpenedURLResolver.automationFileURLs(from: url) == [
            URL(fileURLWithPath: "/tmp/first.wav"),
            URL(fileURLWithPath: "/tmp/second.m4a")
        ])
        #expect(AppOpenedURLResolver.audioFileURLs(from: [url]) == [
            URL(fileURLWithPath: "/tmp/first.wav"),
            URL(fileURLWithPath: "/tmp/second.m4a")
        ])
    }

    @Test
    func appOpenedURLResolverRecursivelyFindsAudioFilesInFolders() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let nested = root.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let directAudio = root.appending(path: "direct.wav")
        let ignoredText = root.appending(path: "notes.txt")
        let nestedAudio = nested.appending(path: "nested.m4a")
        let directInputAudio = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mp3")
        try Data().write(to: directAudio)
        try Data().write(to: ignoredText)
        try Data().write(to: nestedAudio)
        try Data().write(to: directInputAudio)
        defer { try? FileManager.default.removeItem(at: directInputAudio) }

        let resolvedURLs = AppOpenedURLResolver.audioFileURLs(from: [root, directInputAudio])

        #expect(
            resolvedURLs.map { $0.resolvingSymlinksInPath() }
                == [directAudio, nestedAudio, directInputAudio].map { $0.resolvingSymlinksInPath() }
        )
    }

    @Test
    func appUsesSingleMainWindowPolicy() {
        #expect(TakesWindowPolicy.mainWindowID == "main")
        #expect(TakesWindowPolicy.replacesDefaultNewItemCommands)
    }

    /// An item row dragged with its key version's row carries that file
    /// once, so the drag's count badge counts each file once. The grabbed
    /// row's item stays even when it comes second.
    @Test @MainActor
    func playlistRowDragCarriesEachFileOnce() {
        func row(_ file: String?) -> NSDraggingItem {
            let item = NSPasteboardItem()
            item.setString(UUID().uuidString, forType: PlaylistItemDrag.pasteboardType)
            if let file { item.setString(URL(fileURLWithPath: file).absoluteString, forType: .fileURL) }
            return NSDraggingItem(pasteboardWriter: item)
        }
        let itemRow = row("/a.wav"), versionA = row("/a.wav"), versionB = row("/b.wav")
        let missing = row(nil), otherMissing = row(nil)
        let rows = [itemRow, versionA, versionB, missing, otherMissing]

        let kept = PlaylistOutlineController.removingDuplicateFiles(rows, keeping: nil)
        #expect(kept.map(ObjectIdentifier.init) == [itemRow, versionB, missing, otherMissing].map(ObjectIdentifier.init))

        let grabbedVersion = PlaylistOutlineController.removingDuplicateFiles(rows, keeping: versionA)
        #expect(grabbedVersion.map(ObjectIdentifier.init) == [versionA, versionB, missing, otherMissing].map(ObjectIdentifier.init))
    }

    /// `NSImageView` registers for file drags even when it isn't editable.
    /// One inside a row took row drags from the outline over the artwork,
    /// rejected them and moved the count badge, so no row view may register.
    @Test @MainActor
    func playlistRowSubviewsAreNeverDragDestinations() {
        func registeredViews(in view: NSView) -> [NSView] {
            (view.registeredDraggedTypes.isEmpty ? [] : [view]) + view.subviews.flatMap(registeredViews)
        }
        let item = PlaylistItemCellView()
        item.configure(.init(
            title: "Song", metadata: "Artist", duration: "3:00", hasVersions: true, isExpanded: false,
            nowPlaying: .playing, warning: nil, isDimmed: true, isRejected: true, thumbnail: nil
        ))
        let version = PlaylistVersionCellView()
        version.configure(
            title: "Take", duration: "3:00",
            marks: .init(warning: "Missing", isRejected: true, nowPlaying: .paused), toolTip: ""
        )
        let thumbnail = PlaylistThumbnailView(frame: .zero)
        thumbnail.configure(image: nil, isStacked: true, status: .warning("Missing"), isDimmed: true, isRejected: true)
        for view in [item, version, thumbnail, PlaylistDisclosureButton(frame: .zero)] as [NSView] {
            #expect(registeredViews(in: view).isEmpty, "\(type(of: view))")
        }
        #expect(PlaylistGlyphView().registeredDraggedTypes.isEmpty)
    }

    /// The card is three components so Finder can put a file icon in the
    /// thumbnail's square. The dragging item is that square alone, like
    /// every other file's; the card and label hang outside it, at their
    /// flipped rects given with the origin at the square's bottom left.
    @Test @MainActor
    func playlistDragCardSplitsIntoCardIconAndLabel() {
        var card = PlaylistDragCard(
            title: "Song", metadata: "Artist", artwork: nil,
            isStacked: true, warning: false, isRejected: true, isDimmed: true
        )
        card.stackDepth = 2
        let width: CGFloat = 180
        let size = card.imageSize(width: width)
        let components = card.imageComponents(width: width, appearance: NSAppearance(named: .aqua)!)
        #expect(components.map(\.key) == [PlaylistDragCard.cardComponentKey, .icon, .label])

        let icon = card.iconRect
        #expect(icon.size == PlaylistThumbnailView.size)
        #expect(icon.width == icon.height)
        #expect(components[1].frame == NSRect(origin: .zero, size: icon.size))
        #expect(components[0].frame == NSRect(x: -icon.minX, y: icon.maxY - size.height, width: size.width, height: size.height))

        let label = card.labelRect(width: width)
        #expect(components[2].frame == NSRect(
            x: label.minX - icon.minX, y: icon.maxY - label.maxY, width: label.width, height: label.height
        ))
        #expect(label.minX >= icon.maxX)
        for component in components {
            #expect((component.contents as? NSImage)?.size == component.frame.size)
        }
    }

    /// Each file other than the card's gets its own square the size of the
    /// card's thumbnail square (the card's frame), in an evenly spaced
    /// column under it with room for Finder's names: none share a frame or
    /// leave a gap, and all line up with the card's.
    @Test @MainActor
    func rowDragFilesGetTheirOwnSquaresUnderTheCard() {
        let icon = NSRect(origin: NSPoint(x: 26, y: 16), size: PlaylistThumbnailView.size)
        let frames = RowDragFileLayout.frames(under: icon, count: 4)
        #expect(frames.count == 4)
        #expect(frames.allSatisfy { $0.size == icon.size && $0.minX == icon.minX })
        #expect(RowDragFileLayout.pitch >= 1.6 * icon.height)
        for (upper, lower) in zip([icon] + frames, frames) {
            #expect(lower.minY - upper.minY == RowDragFileLayout.pitch)
            #expect(!upper.intersects(lower))
        }
        #expect(RowDragFileLayout.frames(under: icon, count: 0).isEmpty)
    }
}

private actor StreamingURLCancellationRecorder {
    private(set) var didCancel = false

    func recordCancellation() {
        didCancel = true
    }

    /// Waits for the cancelled task to report in instead of assuming it lands
    /// within a fixed sleep. The cancellation normally arrives in well under a
    /// millisecond, but the whole suite runs bundles in parallel, and a busy
    /// machine can push the task's resumption past any deadline short enough
    /// to be worth waiting on.
    func waitForCancellation(timeout: Duration = .seconds(5)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !didCancel, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return didCancel
    }
}

@MainActor
private final class PlaylistTestDraggingInfo: NSObject, NSDraggingInfo {
    let draggingSource: Any?
    let draggingDestinationWindow: NSWindow? = nil
    let draggingSourceOperationMask: NSDragOperation = .move
    let draggingLocation: NSPoint = .zero
    let draggedImageLocation: NSPoint = .zero
    let draggedImage: NSImage? = nil
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingSequenceNumber = 0
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    let springLoadingHighlight: NSSpringLoadingHighlight = .none

    init(source: NSOutlineView) {
        draggingSource = source
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}

    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions,
        for view: NSView?,
        classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}
