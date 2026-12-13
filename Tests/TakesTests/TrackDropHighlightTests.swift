import AppKit
import Foundation
import SwiftUI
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
    func compareDragPreviewKeepsItsGrabOffset() throws {
        let bounds = NSRect(x: 0, y: 0, width: 340, height: CompareLaneLayout.stripFrameHeight)
        let image = NSImage(size: NSSize(width: 540, height: CompareLaneLayout.laneStep))
        let badge = NSPoint(x: 10, y: 11)
        let title = NSPoint(x: 100, y: 15)
        let topEdge = NSPoint(x: 100, y: bounds.maxY - 1)
        let badgePreview = LaneDragPreview(image: image, grab: badge, sourceBounds: bounds)
        let titlePreview = LaneDragPreview(image: image, grab: title, sourceBounds: bounds)
        let topEdgePreview = LaneDragPreview(image: image, grab: topEdge, sourceBounds: bounds)
        let initialFrame = badgePreview.frame(at: badge)
        #expect(initialFrame == titlePreview.frame(at: title))
        #expect(initialFrame == topEdgePreview.frame(at: topEdge))
        #expect(initialFrame.minX == bounds.minX)
        #expect(initialFrame.maxY == bounds.maxY)
        #expect(initialFrame.size == image.size)

        let pointer = NSPoint(x: 150, y: 40)
        #expect(badgePreview.frame(at: pointer) == initialFrame.offsetBy(dx: 140, dy: 29))
        #expect(titlePreview.frame(at: pointer) == initialFrame.offsetBy(dx: 50, dy: 25))
        let item = NSDraggingItem(pasteboardWriter: NSPasteboardItem())
        titlePreview.configure(item, at: pointer)
        let iconFrame = item.draggingFrame
        let components = try #require(item.imageComponents)
        #expect(iconFrame.size == NSSize(width: 64, height: 64))
        #expect(iconFrame.midX == pointer.x)
        #expect(iconFrame.maxY == titlePreview.frame(at: pointer).maxY)
        #expect(components.map(\.key) == [LaneDragPreview.laneComponentKey])
        let laneComponent = try #require(components.first)
        #expect(laneComponent.frame.offsetBy(dx: iconFrame.minX, dy: iconFrame.minY) == titlePreview.frame(at: pointer))
        #expect((laneComponent.contents as? NSImage) === image)
    }

    @MainActor
    @Test
    func successfulCompareDragMovesTheNativePreviewToTheScrolledSlot() throws {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 200))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        let scroll = NSScrollView(frame: host.bounds)
        let laneList = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 600))
        host.addSubview(scroll)
        scroll.documentView = laneList
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 160))

        let image = NSImage(size: NSSize(width: 360, height: CompareLaneLayout.laneStep))
        let sourceBounds = NSRect(x: 0, y: 0, width: 150, height: CompareLaneLayout.stripFrameHeight)
        let preview = LaneDragPreview(image: image, grab: NSPoint(x: 70, y: 11), sourceBounds: sourceBounds)
        let release = NSPoint(x: 155, y: 280)
        let item = NSDraggingItem(pasteboardWriter: NSPasteboardItem())
        preview.configure(item, at: release)
        let iconSize = item.draggingFrame.size

        let destination = preview.landingFrame(for: 3, rowStep: CompareLaneLayout.laneStep, in: laneList.bounds)
        #expect(host.convert(destination, from: laneList) == NSRect(x: 0, y: 56, width: 360, height: 96))
        preview.place(item, atLaneOrigin: destination.origin)

        let component = try #require(item.imageComponents?.first)
        #expect(item.draggingFrame.size == iconSize)
        #expect((component.contents as? NSImage) === image)
        #expect(component.frame.offsetBy(dx: item.draggingFrame.minX, dy: item.draggingFrame.minY) == destination)
    }

    @MainActor
    @Test
    func cancelledCompareDragReturnsFromReleaseToTheScrolledSourceLane() throws {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 200))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        let scroll = NSScrollView(frame: host.bounds)
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 600))
        let source = NSView(frame: NSRect(x: 0, y: 270, width: 150, height: CompareLaneLayout.stripFrameHeight))
        host.addSubview(scroll)
        scroll.documentView = document
        document.addSubview(source)

        let image = NSImage(size: NSSize(width: 360, height: CompareLaneLayout.laneStep))
        let grab = NSPoint(x: 70, y: 11)
        let preview = LaneDragPreview(image: image, grab: grab, sourceBounds: source.bounds)
        let release = NSPoint(x: 145, y: 175)
        let screenPoint = window.convertPoint(toScreen: host.convert(release, to: nil))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 160))
        let initial = try #require(preview.returnFrames(from: screenPoint, source: source))
        #expect(initial.host === host)
        #expect(initial.start == preview.frame(at: release))
        #expect(initial.destination == host.convert(preview.frame(at: grab), from: source))
        #expect(!initial.offscreen)

        scroll.contentView.scroll(to: NSPoint(x: 0, y: 200))
        let scrolled = try #require(preview.returnFrames(from: screenPoint, source: source))
        #expect(scrolled.start == initial.start)
        #expect(scrolled.destination == initial.destination.offsetBy(dx: 0, dy: -40))
        #expect(!scrolled.offscreen)

        scroll.contentView.scroll(to: NSPoint(x: 0, y: 350))
        let offscreen = try #require(preview.returnFrames(from: screenPoint, source: source))
        #expect(offscreen.start == initial.start)
        #expect(offscreen.destination.maxY == host.convert(scroll.contentView.bounds, from: scroll.contentView).minY)
        #expect(offscreen.offscreen)
    }

    @MainActor
    @Test
    func firstPlaylistImportShowsTopPaddingWhenRowsOverflowTheWindow() throws {
        let items = (0..<20).map { index in
            PlaylistItem(title: "Track \(index)", versions: [
                PlaylistVersion(
                    file: PlaylistFileReference(storedURL: URL(fileURLWithPath: "/tmp/first-import-\(index).wav")),
                    metadata: PlaylistMetadata(displayName: "Track \(index)")
                )
            ])
        }
        let fixture = try RowDropFixture.outline(items: [], expanded: [])
        let outline = fixture.outline
        let scroll = fixture.scroll
        let clip = scroll.contentView
        scroll.frame.size.height = 180
        scroll.layoutSubtreeIfNeeded()
        clip.scroll(to: clip.constrainBoundsRect(.init(origin: .zero, size: clip.bounds.size)).origin)

        fixture.controller.update(
            items: items, fileIssues: [:], currentItemID: nil, currentVersionID: nil,
            isPlaying: false, isActive: true, moveRevision: 0, reduceMotion: true, metadataFields: []
        )
        scroll.frame.size.height = 520
        scroll.layoutSubtreeIfNeeded()

        let viewport = outline.convert(clip.bounds, from: clip)
        #expect(clip.documentRect.height > viewport.height)
        #expect(outline.rect(ofRow: 0).minY - viewport.minY == 5)
    }

    @MainActor
    @Test
    func playlistFitsBothEndMarginsAroundExpandedRows() throws {
        let items = RowDropFixture.items()
        let group = items[2]
        let fixture = try RowDropFixture.outline(items: [items[0], group], expanded: [group.id])
        let outline = fixture.outline
        let scroll = fixture.scroll
        let clip = scroll.contentView
        let first = outline.rect(ofRow: 0)
        let last = outline.rect(ofRow: outline.numberOfRows - 1)
        scroll.frame.size.height = last.maxY - first.minY + 10
        scroll.layoutSubtreeIfNeeded()
        let viewport = outline.convert(clip.bounds, from: clip)
        #expect(first.minY - viewport.minY == 5)
        #expect(viewport.maxY - last.maxY == 5)
        #expect(clip.documentRect.height == clip.bounds.height)
    }

    @MainActor
    @Test
    func playlistPreservesScrollThroughFileChangesAndClampsToPaddedEnds() throws {
        let items = (0..<9).map { index in
            PlaylistItem(title: "Track \(index)", versions: [
                PlaylistVersion(
                    file: PlaylistFileReference(storedURL: URL(fileURLWithPath: "/tmp/padding-\(index).wav")),
                    metadata: PlaylistMetadata(displayName: "Track \(index)")
                )
            ])
        }
        let fixture = try RowDropFixture.outline(items: Array(items.dropLast()), expanded: [])
        let outline = fixture.outline
        let scroll = fixture.scroll
        let clip = scroll.contentView
        scroll.frame.size.height = 140
        scroll.layoutSubtreeIfNeeded()
        let originalY = 5 + 3 * PlaylistRowMetrics.itemHeight + 12
        clip.scroll(to: NSPoint(x: 0, y: originalY))

        func update(_ updated: ArraySlice<PlaylistItem>) {
            fixture.controller.update(
                items: Array(updated), fileIssues: [:], currentItemID: nil, currentVersionID: nil,
                isPlaying: false, isActive: true, moveRevision: 0, reduceMotion: true, metadataFields: []
            )
        }

        update(items[...])
        #expect(clip.bounds.minY == originalY)
        update(items.dropFirst())
        #expect(clip.bounds.minY == originalY - PlaylistRowMetrics.itemHeight)

        outline.scrollRowToVisible(outline.numberOfRows - 1)
        #expect(outline.convert(clip.bounds, from: clip).maxY - outline.rect(ofRow: outline.numberOfRows - 1).maxY == 5)
        update(items.dropFirst().dropLast(2))
        #expect(outline.convert(clip.bounds, from: clip).maxY - outline.rect(ofRow: outline.numberOfRows - 1).maxY == 5)

        outline.scrollRowToVisible(0)
        #expect(outline.rect(ofRow: 0).minY - outline.convert(clip.bounds, from: clip).minY == 5)

        outline.scrollRowToVisible(outline.numberOfRows - 1)
        scroll.frame.size.height = clip.documentRect.height
        scroll.layoutSubtreeIfNeeded()
        let fittedViewport = outline.convert(clip.bounds, from: clip)
        #expect(outline.rect(ofRow: 0).minY - fittedViewport.minY == 5)
        #expect(fittedViewport.maxY - outline.rect(ofRow: outline.numberOfRows - 1).maxY == 5)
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

        let maximumStep = PlaylistRowDragScroll.maximumStep(elapsed: 0.05, distanceFromEdge: 0)
        #expect(outline.adjustScroll(proposed).minY == visible.minY + maximumStep * direction)
        let speeds = [48.0, 36, 24, 12, 0].map {
            PlaylistRowDragScroll.maximumStep(elapsed: 0.05, distanceFromEdge: $0)
        }
        #expect(zip(speeds, speeds.dropFirst()).allSatisfy { pair in pair.0 < pair.1 })
        #expect(speeds[1] - speeds[0] < speeds[2] - speeds[1])

        let center = NotificationCenter.default
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        #expect(outline.adjustScroll(proposed) == baseline)
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        #expect(direction * (outline.adjustScroll(proposed).minY - visible.minY) <= maximumStep)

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
        let targetRowView = try #require(outline.rowView(atRow: 0, makeIfNecessary: true) as? PlaylistRowView)
        #expect(outline.insertionGroupTarget === target as? PlaylistNode)
        #expect(targetRowView.isVersionInsertionParent)
        let versionRow = outline.rect(ofRow: min(insertion + 1, destination.versions.count))
        #expect(versionLine.frame.height == 8)
        #expect(versionLine.frame.minX + versionLine.frame.height / 2 == versionRow.minX + PlaylistRowMetrics.versionMarkCenterX)
        #expect(versionLine.frame.midY == (insertion == destination.versions.count ? versionRow.maxY : versionRow.minY))
        #expect(controller.outlineView(outline, acceptDrop: info, item: target, childIndex: insertion))
        controller.outlineView(outline, draggingSession: session, endedAt: .zero, operation: .move)
        #expect(outline.dropInsertionLine == nil)
        #expect(outline.insertionGroupTarget == nil)
        #expect(!targetRowView.isVersionInsertionParent)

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
        let rejected = PlaylistItem(title: "Rejected", versions: [
            PlaylistVersion(file: PlaylistFileReference(storedURL: URL(fileURLWithPath: "/tmp/\(UUID()).wav")),
                            metadata: PlaylistMetadata(displayName: "Rejected"))
        ], isRejected: true)
        let playlist = PlaylistCoordinator(workspace: PlaylistWorkspace(items: [item, rejected]))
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
        #expect(!outline.isHiddenOrHasHiddenAncestor)
        outline.selectRowIndexes([0], byExtendingSelection: false)
        #expect(presentation.selection == [.item(item.id)])

        await playlist.enterComparison(itemID: item.id)
        try #require(playlist.mode.itemID == item.id)
        // The live mode changes before SwiftUI updates the retained AppKit view.
        outline.selectAll(nil)
        command.selectAll()
        command.deselectAll()
        #expect(!command.canSelectTracks(rejected: true))
        #expect(!command.canSelectTracks(rejected: false))
        command.selectTracks(rejected: true)
        #expect(outline.selectedRowIndexes == [0])
        #expect(presentation.selection == [.item(item.id)])

        updateOutline()
        #expect(window.firstResponder !== outline)
        #expect(!outline.acceptsFirstResponder)
        #expect(!outline.canBecomeKeyView)
        #expect(outline.isHiddenOrHasHiddenAncestor)
        #expect(scroll.documentView === outline)

        await playlist.backToPlaylist()
        updateOutline()
        #expect(outline.acceptsFirstResponder)
        #expect(!outline.isHiddenOrHasHiddenAncestor)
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
        let row = RowDropFixture.draggingItem
        let itemRow = row("/a.wav"), versionA = row("/a.wav"), versionB = row("/b.wav")
        let missing = row(nil), otherMissing = row(nil)
        let rows = [itemRow, versionA, versionB, missing, otherMissing]

        let kept = PlaylistRowDrag.removingDuplicateFiles(rows, keeping: nil)
        #expect(kept.map(ObjectIdentifier.init) == [itemRow, versionB, missing, otherMissing].map(ObjectIdentifier.init))

        let grabbedVersion = PlaylistRowDrag.removingDuplicateFiles(rows, keeping: versionA)
        #expect(grabbedVersion.map(ObjectIdentifier.init) == [versionA, versionB, missing, otherMissing].map(ObjectIdentifier.init))
    }

    // MARK: Row drop resolution

    /// For every set of rows a drag can carry and every proposal AppKit can
    /// make, a drop resolves to a plan (the table never refuses its own
    /// rows), and every plan other than `.noChange` changes the playlist.
    @Test @MainActor
    func playlistRowDropChangesThePlaylistUnlessItIsNoChange() throws {
        let items = RowDropFixture.items()
        let before = RowDropFixture.structure(items)
        var outcomes: [Bool: Int] = [:]
        for dragged in RowDropFixture.draggedSets(items) {
            for proposal in RowDropFixture.proposals(items) {
                let drop = PlaylistRowDrop.resolve(
                    dragging: dragged, in: items, proposedRow: proposal.row, childIndex: proposal.childIndex,
                    isExpanded: { _ in true }
                )
                let isNoChange = drop.plan == .noChange
                outcomes[isNoChange, default: 0] += 1
                #expect((drop.target == nil) == isNoChange)
                guard !isNoChange else { continue }
                let after = try RowDropFixture.apply(drop.plan, to: items)
                #expect(after != before, "\(drop.plan) for \(dragged) at \(proposal)")
            }
        }
        #expect(outcomes[true, default: 0] > 0 && outcomes[false, default: 0] > 0)
    }

    /// Drops that change nothing, including the two that used to refuse the
    /// drag: versions on their own track's row, and a drag mixing tracks
    /// and versions.
    @Test @MainActor
    func playlistRowDropsThatChangeNothing() {
        let items = RowDropFixture.items()
        let (a, b, c, d) = (items[0], items[1], items[2], items[3])
        let onRow = NSOutlineViewDropOnItemIndex
        func resolve(_ dragged: Set<PlaylistRowID>, _ row: PlaylistRowID?, _ index: Int) -> PlaylistRowDrop {
            PlaylistRowDrop.resolve(dragging: dragged, in: items, proposedRow: row, childIndex: index, isExpanded: { _ in true })
        }
        // A track on its own row, just above or below itself, or on its
        // own version rows.
        #expect(resolve([.item(b.id)], .item(b.id), onRow) == .noChange)
        #expect(resolve([.item(b.id)], nil, 1) == .noChange)
        #expect(resolve([.item(b.id)], nil, 2) == .noChange)
        #expect(resolve([.item(a.id)], .version(a.versions[1].id), onRow) == .noChange)
        // Versions on their own track's row, on their own rows, or back
        // between their neighbours.
        let versions: Set<PlaylistRowID> = [.version(a.versions[1].id), .version(a.versions[2].id)]
        #expect(resolve(versions, .item(a.id), onRow) == .noChange)
        #expect(resolve(versions, .version(a.versions[1].id), onRow) == .noChange)
        #expect(resolve(versions, .item(a.id), 1) == .noChange)
        #expect(resolve(versions, .item(a.id), 3) == .noChange)
        // A drag mixing tracks and versions drops nowhere.
        #expect(resolve([.item(b.id), .version(c.versions[0].id)], .item(d.id), onRow) == .noChange)
        #expect(resolve([.item(b.id), .version(c.versions[0].id)], nil, 0) == .noChange)

        // The same drags elsewhere do something.
        #expect(resolve([.item(b.id)], nil, 0).plan == .reorderItems([b.id, a.id, c.id, d.id]))
        #expect(resolve(versions, .item(c.id), onRow) == PlaylistRowDrop(
            plan: .moveVersions([a.versions[1].id, a.versions[2].id], to: c.id, before: nil),
            target: .init(parent: c.id, childIndex: onRow)
        ))
        #expect(resolve(versions, .item(a.id), 0).plan == .moveVersions(
            [a.versions[1].id, a.versions[2].id], to: a.id, before: a.versions[0].id
        ))
    }

    /// A drag of the table's own rows validates as a move over every row
    /// and between every pair, so AppKit never re-forms it or moves its
    /// count badge. Validation alone changes nothing.
    @MainActor
    @Test
    func playlistRowDragNeverValidatesAsNone() throws {
        let items = RowDropFixture.items()
        let fixture = try RowDropFixture.outline(items: items, expanded: [items[0].id, items[2].id])
        let outline = fixture.outline, controller = fixture.controller
        let rows = (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? PlaylistNode }
        #expect(rows.count == 9)
        var proposals: [(item: PlaylistNode?, index: Int)] = (-1...items.count).map { (nil, $0) }
        for node in rows {
            proposals.append((node, NSOutlineViewDropOnItemIndex))
            if outline.isItemExpanded(node) {
                proposals += (0...outline.numberOfChildren(ofItem: node)).map { (node, $0) }
            }
        }
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.rowID, $0) })
        func nodes(_ ids: [PlaylistRowID]) -> [PlaylistNode] { ids.compactMap { byID[$0] } }
        let drags: [[PlaylistNode]] = [
            nodes([.item(items[1].id)]),
            nodes([.item(items[0].id), .item(items[2].id)]),
            nodes([.version(items[0].versions[1].id), .version(items[0].versions[2].id)]),
            nodes([.version(items[2].versions[0].id)]),
            nodes([.item(items[1].id), .version(items[2].versions[0].id)]),
        ]
        let info = PlaylistTestDraggingInfo(source: outline)
        let session = NSDraggingSession()
        for dragged in drags {
            controller.outlineView(outline, draggingSession: session, willBeginAt: .zero, forItems: dragged)
            for proposal in proposals {
                let operation = controller.outlineView(
                    outline, validateDrop: info, proposedItem: proposal.item, proposedChildIndex: proposal.index
                )
                #expect(operation == .move, "\(dragged.map(\.rowID)) at \(String(describing: proposal.item?.rowID)), \(proposal.index)")
            }
            controller.outlineView(outline, draggingSession: session, endedAt: .zero, operation: [])
        }
        #expect(RowDropFixture.structure(fixture.playlist.workspace.items) == RowDropFixture.structure(items))
    }

    /// A drop that changes nothing shows no feedback (no insertion line and
    /// AppKit's feedback off, so no drop-on highlight), keeps the dragged
    /// track collapsed, and is declined on release so AppKit slides the
    /// card back. A drop on another track shows the drop-on highlight.
    @MainActor
    @Test
    func playlistRowDropThatChangesNothingShowsNothingAndSlidesBack() throws {
        let items = RowDropFixture.items()
        // A collapsed; C expanded. Rows: A, B, C, c1, c2, D.
        let fixture = try RowDropFixture.outline(items: items, expanded: [items[2].id])
        let outline = fixture.outline, controller = fixture.controller
        let a = try #require(outline.item(atRow: 0) as? PlaylistNode)
        let b = try #require(outline.item(atRow: 1) as? PlaylistNode)
        let info = PlaylistTestDraggingInfo(source: outline)
        let session = NSDraggingSession()
        controller.outlineView(outline, draggingSession: session, willBeginAt: .zero, forItems: [a])

        for (item, index) in [(a as PlaylistNode?, NSOutlineViewDropOnItemIndex), (nil, 0), (nil, 1)] {
            #expect(controller.outlineView(outline, validateDrop: info, proposedItem: item, proposedChildIndex: index) == .move)
            #expect(outline.dropInsertionLine == nil)
            #expect(outline.draggingDestinationFeedbackStyle == .none)
            #expect(!controller.outlineView(outline, acceptDrop: info, item: item, childIndex: index))
        }
        #expect(!controller.outlineView(outline, shouldExpandItem: a))
        #expect(controller.outlineView(outline, shouldExpandItem: b))

        #expect(controller.outlineView(outline, validateDrop: info, proposedItem: b, proposedChildIndex: NSOutlineViewDropOnItemIndex) == .move)
        #expect(outline.dropInsertionLine == nil)
        #expect(outline.draggingDestinationFeedbackStyle == .regular)

        controller.outlineView(outline, draggingSession: session, endedAt: .zero, operation: [])
        #expect(controller.outlineView(outline, shouldExpandItem: a))
        #expect(outline.draggingDestinationFeedbackStyle == .regular)
        #expect(RowDropFixture.structure(fixture.playlist.workspace.items) == RowDropFixture.structure(items))
    }

    @Test @MainActor
    func expandedTrackBottomEdgeInsertsBeforeTheFirstVersion() throws {
        let items = RowDropFixture.items()
        let fixture = try RowDropFixture.outline(items: items, expanded: [items[0].id])
        let outline = fixture.outline, controller = fixture.controller
        let group = items[0], source = items[2]
        let sourceNode = try #require(outline.item(atRow: 5) as? PlaylistNode)
        let parentRow = outline.rect(ofRow: 0)
        let firstVersionRow = outline.rect(ofRow: 1)
        let lastVersionRow = outline.rect(ofRow: group.versions.count)
        let info = PlaylistTestDraggingInfo(source: outline)
        let session = NSDraggingSession()
        controller.outlineView(outline, draggingSession: session, willBeginAt: .zero, forItems: [sourceNode])
        defer { controller.outlineView(outline, draggingSession: session, endedAt: .zero, operation: .move) }

        // Below the last version is still a track-level reorder.
        info.draggingLocation = outline.convert(NSPoint(x: 100, y: lastVersionRow.maxY - 1), to: nil)
        #expect(controller.outlineView(outline, validateDrop: info, proposedItem: nil, proposedChildIndex: 1) == .move)
        #expect(outline.dropInsertionLine?.frame.midY == lastVersionRow.maxY)

        // AppKit can propose the same index at the bottom of the parent.
        info.draggingLocation = outline.convert(NSPoint(x: 100, y: parentRow.maxY - 1), to: nil)
        #expect(controller.outlineView(outline, validateDrop: info, proposedItem: nil, proposedChildIndex: 1) == .move)
        #expect(outline.dropInsertionLine?.frame.midY == firstVersionRow.minY)
        #expect(controller.outlineView(outline, acceptDrop: info, item: nil, childIndex: 1))
        #expect(fixture.playlist.workspace.items.first?.versions == source.versions + group.versions)
    }

    @Test(arguments: [false, true]) @MainActor
    func playlistDropUndoAndRedoUseNativeMovesWithTheDragSourceOnTop(reduceMotion: Bool) throws {
        let items = RowDropFixture.items()
        let fixture = try RowDropFixture.outline(items: items, expanded: [items[0].id])
        let outline = fixture.outline, controller = fixture.controller
        let source = try #require(outline.item(atRow: 4) as? PlaylistNode)
        let passed = try #require(outline.item(atRow: 6) as? PlaylistNode)
        let sourceView = try #require(outline.rowView(atRow: 4, makeIfNecessary: true))
        let info = PlaylistTestDraggingInfo(source: outline)
        let session = NSDraggingSession()
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        controller.undoManager = undoManager

        func verifyMove(to row: Int, order: [PlaylistItem]) throws {
            RowDropFixture.refresh(controller, from: fixture.playlist, reduceMotion: reduceMotion)
            #expect(fixture.playlist.workspace.items.map(\.id) == order.map(\.id))
            #expect(outline.row(forItem: source) == row)
            let movedView = try #require(outline.rowView(atRow: row, makeIfNecessary: true))
            let passedView = try #require(outline.rowView(atRow: outline.row(forItem: passed), makeIfNecessary: true))
            if !reduceMotion { #expect(movedView === sourceView) }
            #expect((movedView.layer?.zPosition ?? 0) == (reduceMotion ? 0 : 1))
            #expect((passedView.layer?.zPosition ?? 0) == 0)
        }

        undoManager.beginUndoGrouping()
        controller.outlineView(outline, draggingSession: session, willBeginAt: .zero, forItems: [source])
        #expect(controller.outlineView(outline, acceptDrop: info, item: nil, childIndex: items.count))
        controller.outlineView(outline, draggingSession: session, endedAt: .zero, operation: .move)
        undoManager.endUndoGrouping()
        let reordered = [items[0], items[2], items[3], items[1]]
        try verifyMove(to: 6, order: reordered)
        #expect(outline.enclosingScrollView === fixture.scroll)

        outline.selectRowIndexes(IndexSet(integer: outline.row(forItem: passed)), byExtendingSelection: false)
        undoManager.undo()
        try verifyMove(to: 4, order: items)
        undoManager.redo()
        try verifyMove(to: 6, order: reordered)
    }

    @Test @MainActor
    func movingAllVersionsOutOfAGroupRemovesItsParentRow() throws {
        let items = RowDropFixture.items()
        let source = items[0], destination = items[2]
        let fixture = try RowDropFixture.outline(items: items, expanded: [source.id, destination.id])
        let outline = fixture.outline, controller = fixture.controller
        let sourceParent = try #require(outline.item(atRow: 0) as? PlaylistNode)
        let sourceRows = try (1...3).map { row in try #require(outline.item(atRow: row) as? PlaylistNode) }
        let target = try #require(outline.item(atRow: 5) as? PlaylistNode)
        let info = PlaylistTestDraggingInfo(source: outline)
        let session = NSDraggingSession()

        controller.outlineView(outline, draggingSession: session, willBeginAt: .zero, forItems: sourceRows)
        #expect(controller.outlineView(outline, acceptDrop: info, item: target, childIndex: 0))
        controller.outlineView(outline, draggingSession: session, endedAt: .zero, operation: .move)
        RowDropFixture.refresh(controller, from: fixture.playlist, reduceMotion: false)

        #expect(fixture.playlist.workspace.items.map(\.id) == [items[1].id, destination.id, items[3].id])
        #expect(outline.row(forItem: sourceParent) == -1)
        for (index, sourceRow) in sourceRows.enumerated() {
            #expect(outline.row(forItem: sourceRow) == 2 + index)
        }
    }

    @Test(arguments: [true, false]) @MainActor
    func hoveredDropTargetFlashesTwiceBeforeExpanding(staysOverTarget: Bool) async throws {
        let fixture = try RowDropFixture.outline(items: RowDropFixture.items(), expanded: [])
        let outline = fixture.outline, controller = fixture.controller
        let target = try #require(outline.item(atRow: 0) as? PlaylistNode)
        let source = try #require(outline.item(atRow: 1) as? PlaylistNode)
        let row = try #require(outline.rowView(atRow: 0, makeIfNecessary: true) as? PlaylistRowView)
        let initiallySelected = !staysOverTarget
        if initiallySelected { outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
        #expect(row.isSelected == initiallySelected)
        let info = PlaylistTestDraggingInfo(source: outline)
        let session = NSDraggingSession()
        controller.outlineView(outline, draggingSession: session, willBeginAt: .zero, forItems: [source])
        #expect(controller.outlineView(
            outline, validateDrop: info, proposedItem: target, proposedChildIndex: NSOutlineViewDropOnItemIndex
        ) == .move)
        row.draggingDestinationFeedbackStyle = .regular

        func drawSamples(on row: PlaylistRowView, _ draw: () -> Void) throws -> (fill: NSColor, outline: NSColor) {
            let width = Int(row.bounds.width.rounded(.up)), height = Int(row.bounds.height.rounded(.up))
            let bitmap = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ))
            let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            context.cgContext.clear(row.bounds)
            row.effectiveAppearance.performAsCurrentDrawingAppearance(draw)
            let outlineX = Int(PlaylistRowMetrics.highlightRect(in: row.bounds).minX) + 1
            let fill = try #require(bitmap.colorAt(x: width / 2, y: height / 2))
            let outline = try #require(bitmap.colorAt(x: outlineX, y: height / 2))
            return (fill, outline)
        }

        let selection = try drawSamples(on: row) { row.drawSelection(in: row.bounds) }
        #expect(selection.fill.alphaComponent > 0)
        let groupedHover = try drawSamples(on: row) { row.drawDraggingDestinationFeedback(in: row.bounds) }
        #expect(groupedHover.fill != selection.fill)
        #expect(groupedHover.outline.alphaComponent > 0)
        let singleRow = try #require(outline.rowView(atRow: 3, makeIfNecessary: true) as? PlaylistRowView)
        singleRow.draggingDestinationFeedbackStyle = .regular
        let singleHover = try drawSamples(on: singleRow) { singleRow.drawDraggingDestinationFeedback(in: singleRow.bounds) }
        #expect(groupedHover.outline == singleHover.outline)
        #expect(groupedHover.fill == singleHover.fill)
        row.isVersionInsertionParent = true
        let insertion = try drawSamples(on: row) { row.drawBackground(in: row.bounds) }
        #expect(insertion.fill == singleHover.fill)
        #expect(insertion.outline == singleHover.outline)
        row.isVersionInsertionParent = false

        let hoverRequestTime = CACurrentMediaTime()
        outline.expandItem(target)
        #expect(!outline.isItemExpanded(target))
        let flash = try #require(row.layer?.sublayers?.first {
            $0.animation(forKey: "dropHighlightFlash") != nil
        } as? CAShapeLayer)
        let pulse = try #require(flash.animation(forKey: "dropHighlightFlash") as? CAKeyframeAnimation)
        #expect(pulse.beginTime - flash.convertTime(hoverRequestTime, from: nil) >= 0.6)
        #expect(pulse.calculationMode == .discrete)
        #expect(flash.opacity == 0)
        #expect(pulse.values as? [Int] == [1, 0, 1, 0])
        #expect(pulse.duration == 0.32)
        let blinkBackground = try drawSamples(on: row) {
            if initiallySelected { row.drawSelection(in: row.bounds) }
            row.drawDraggingDestinationFeedback(in: row.bounds)
        }
        #expect(blinkBackground.fill.alphaComponent > 0)
        #expect(blinkBackground.outline == groupedHover.outline)
        let flashPath = try #require(flash.path)
        #expect(flashPath.boundingBox.minX == PlaylistRowMetrics.highlightRect(in: row.bounds).minX + 2)
        row.effectiveAppearance.performAsCurrentDrawingAppearance {
            #expect(flash.fillColor == NSColor.selectedContentBackgroundColor.withAlphaComponent(0.55).cgColor)
        }

        if !staysOverTarget {
            controller.outlineView(outline, draggingSession: session, endedAt: .zero, operation: [])
        }
        try await Task.sleep(for: .milliseconds(450))
        if staysOverTarget {
            let deadline = ContinuousClock.now + .seconds(5)
            while !outline.isItemExpanded(target), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(outline.isItemExpanded(target))
            controller.outlineView(outline, draggingSession: session, endedAt: .zero, operation: .move)
        }
        #expect(outline.isItemExpanded(target) == staysOverTarget)
        #expect(flash.superlayer == nil)
        #expect(outline.selectedRowIndexes.contains(0) == initiallySelected)
    }

    /// Over the window outside its own list, a Takes row or lane drag
    /// validates as a plain move and imports nothing; files from outside
    /// import as a copy. `DropInfo` sees only registered types, so the
    /// private ones are registered.
    @Test
    func windowDropDeclinesRowAndLaneDragsAsAMove() {
        let rowDrag = WorkspaceDrop(hasFileURLs: true, hasInternalTypes: true)
        #expect(rowDrag == .internalDrag)
        #expect(rowDrag.validates && rowDrag.operation == .move && !rowDrag.importsFiles)
        let files = WorkspaceDrop(hasFileURLs: true, hasInternalTypes: false)
        #expect(files == .fileImport)
        #expect(files.validates && files.operation == .copy && files.importsFiles)
        #expect(!WorkspaceDrop(hasFileURLs: false, hasInternalTypes: false).validates)
        for type in [UTType.fileURL, PlaylistItemDrag.type, TrackReorderDrag.contentType] {
            #expect(WorkspaceDrop.registeredTypes.contains(type))
        }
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

    @Test @MainActor
    func playlistDragPreviewUsesOneImageAroundTheFinderSquare() throws {
        for height in [PlaylistRowMetrics.itemHeight, PlaylistRowMetrics.versionHeight] {
            let size = NSSize(width: 540, height: height)
            let row = NSImage(size: size)
            let iconSize = PlaylistThumbnailView.size
            let isItem = height == PlaylistRowMetrics.itemHeight
            let source = PlaylistNode(isItem ? .item(UUID()) : .version(UUID()))
            let sourceFrame = NSRect(origin: NSPoint(x: 4, y: 60), size: size)
            let grab = NSPoint(x: 140, y: sourceFrame.midY)
            let pointer = NSPoint(x: grab.x + 20, y: grab.y - 5)
            let origin = NSPoint(x: sourceFrame.minX + 20, y: sourceFrame.minY - 5)
            let iconHeight = isItem ? PlaylistRowMetrics.thumbnailSide : iconSize.height
            let icon = NSRect(x: PlaylistRowMetrics.thumbnailX, y: (height - iconHeight) / 2,
                              width: iconSize.width, height: iconSize.height)
            let appearance = try #require(NSAppearance(named: .aqua))
            for additionalRowCount in [0, 1, 2, 5, 20] {
                let preview = PlaylistRowDragPreview(
                    source: source, row: row, sourceFrame: sourceFrame, grab: grab,
                    additionalRowCount: additionalRowCount, appearance: appearance, opaqueBackground: false
                )
                let item = NSDraggingItem(pasteboardWriter: NSPasteboardItem())
                preview.configure(item, at: pointer)
                let extent = CGFloat(min(additionalRowCount * 3, 24))
                let imageSize = NSSize(width: size.width + extent, height: size.height + extent)
                #expect(item.draggingFrame == icon.offsetBy(dx: origin.x, dy: origin.y))
                let imageOrigin = NSPoint(x: origin.x - extent, y: origin.y)
                #expect(preview.imageFrame(at: pointer) == NSRect(origin: imageOrigin, size: imageSize))
                #expect(preview.imageFrame(alignedToRowAt: sourceFrame.origin) == NSRect(
                    origin: NSPoint(x: sourceFrame.minX - extent, y: sourceFrame.minY), size: imageSize
                ))
                let components = try #require(item.imageComponents)
                #expect(components.map(\.key) == [PlaylistRowDragPreview.rowComponentKey])
                let component = try #require(components.first)
                #expect(component.frame == NSRect(origin: NSPoint(x: -icon.minX - extent, y: icon.maxY - imageSize.height),
                                                  size: imageSize))
                #expect((component.contents as? NSImage) === preview.image)
            }
        }
    }

    @Test(arguments: [false, true]) @MainActor
    func playlistDragStackUsesTheGroupedArtworkShades(dark: Bool) throws {
        let appearance = try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
        let row = NSImage(size: NSSize(width: 180, height: 46))
        let stack = PlaylistRowDragPreview.makeImage(row: row, additionalRowCount: 2, appearance: appearance)
        let tiff = try #require(stack.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: tiff))
        let x = bitmap.pixelsWide / 2
        let scale = CGFloat(bitmap.pixelsHigh) / stack.size.height
        let front = try #require(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2))
        let near = try #require(bitmap.colorAt(x: x, y: Int((row.size.height + 1) * scale))?.usingColorSpace(.sRGB))
        let far = try #require(bitmap.colorAt(x: x, y: Int((row.size.height + 4) * scale))?.usingColorSpace(.sRGB))
        #expect(front.alphaComponent == 0)
        let midRowY = Int(row.size.height / 2 * scale)
        let leftInset = PlaylistRowMetrics.edgeInset
        let nearLeft = try #require(bitmap.colorAt(x: Int((leftInset + 4) * scale), y: midRowY))
        let farLeft = try #require(bitmap.colorAt(x: Int((leftInset + 1) * scale), y: midRowY))
        let right = try #require(bitmap.colorAt(x: Int((stack.size.width - leftInset + 1) * scale), y: midRowY))
        #expect(abs(nearLeft.alphaComponent - near.alphaComponent) < 0.02)
        #expect(abs(farLeft.alphaComponent - far.alphaComponent) < 0.02)
        #expect(right.alphaComponent == 0)
        for (strip, color) in zip([near, far], [PlaylistRowPalette.stackNearEdge, PlaylistRowPalette.stackFarEdge]) {
            // Rasterize the reference through the same color space as the preview.
            let swatch = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { bounds in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                appearance.performAsCurrentDrawingAppearance {
                    context.setFillColor(color.cgColor)
                    context.fill(bounds)
                }
                return true
            }
            let swatchTiff = try #require(swatch.tiffRepresentation)
            let swatchBitmap = try #require(NSBitmapImageRep(data: swatchTiff))
            let edge = try #require(swatchBitmap.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB))
            #expect(abs(strip.alphaComponent - edge.alphaComponent) < 0.02)
            #expect(abs(strip.redComponent - edge.redComponent) < 0.03)
            #expect(abs(strip.greenComponent - edge.greenComponent) < 0.03)
            #expect(abs(strip.blueComponent - edge.blueComponent) < 0.03)
        }
    }

    @Test(arguments: [false, true]) @MainActor
    func unselectedPlaylistDragPreviewHasAnOpaqueSurface(dark: Bool) throws {
        let appearance = try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
        let row = NSImage(size: NSSize(width: 180, height: 46))
        let body = PlaylistRowDragPreview.makeImage(row: row, appearance: appearance, opaqueBackground: true)
        let tiff = try #require(body.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: tiff))
        let center = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
        #expect(center.alphaComponent > 0.95)
        #expect(dark ? center.brightnessComponent < 0.4 : center.brightnessComponent > 0.8)
    }

    @Test @MainActor
    func playlistDragKeepsSelectedRowsInactiveEvenAtTheInsertionParent() throws {
        let row = PlaylistRowView()
        let cell = PlaylistItemCellView()
        row.addSubview(cell)
        cell.configure(.init(
            title: "Group", metadata: "Artist", duration: "3:00", hasVersions: true, isExpanded: true,
            nowPlaying: nil, warning: nil, isDimmed: false, thumbnail: nil
        ))
        let title = try #require(cell.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "Group" })

        row.isSelected = true
        row.isPlaylistDragActive = true
        row.isEmphasized = true
        cell.backgroundStyle = .emphasized
        #expect(row.interiorBackgroundStyle == .normal)
        #expect(title.textColor == PlaylistRowTextStyle.resolve(emphasized: false, nowPlaying: false, dimmed: false).title)

        row.isVersionInsertionParent = true
        cell.backgroundStyle = .normal
        #expect(row.interiorBackgroundStyle == .normal)
        #expect(title.textColor == PlaylistRowTextStyle.resolve(emphasized: false, nowPlaying: false, dimmed: false).title)

        row.isVersionInsertionParent = false
        #expect(row.interiorBackgroundStyle == .normal)
        #expect(title.textColor == PlaylistRowTextStyle.resolve(emphasized: false, nowPlaying: false, dimmed: false).title)
    }

    @Test @MainActor
    func playlistDragClearsAndSuppressesRowHover() throws {
        let row = PlaylistRowView()
        let entered = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        ))
        row.mouseEntered(with: entered)
        #expect(row.isHovered)
        row.isPlaylistDragActive = true
        #expect(!row.isHovered)
        row.mouseEntered(with: entered)
        #expect(!row.isHovered)
        row.isPlaylistDragActive = false
        row.mouseEntered(with: entered)
        #expect(row.isHovered)
    }

    @Test(arguments: [false, true]) @MainActor
    func cancelledPlaylistDragRestoresSelectionAfterThePreviewReturns(reduceMotion: Bool) async throws {
        let fixture = try RowDropFixture.outline(items: RowDropFixture.items(), expanded: [])
        let outline = fixture.outline, controller = fixture.controller
        RowDropFixture.refresh(controller, from: fixture.playlist, reduceMotion: reduceMotion)
        let window = NSWindow(contentRect: fixture.scroll.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let host = PlaylistReturnTestHost(frame: fixture.scroll.frame)
        host.addSubview(fixture.scroll)
        window.contentView = host
        // The window stays on screen while the test waits for the return
        // animation, and the main actor serves real events meanwhile: a
        // click in the table's empty area would deselect the row.
        window.ignoresMouseEvents = true
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        window.display()

        let source = try #require(outline.item(atRow: 0) as? PlaylistNode)
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let row = try #require(outline.rowView(atRow: 0, makeIfNecessary: true) as? PlaylistRowView)
        var previewRemoval: (sourceWasRestored: Bool, opacity: CGFloat)?
        host.onPreviewRemoval = { preview in
            previewRemoval = (!row.isPlaylistDragActive && row.isSelected && row.alphaValue == 1, preview.alphaValue)
        }
        let writer = try #require(controller.outlineView(outline, pasteboardWriterForItem: source))
        let frame = outline.rect(ofRow: 0)
        let pickup = NSPoint(x: frame.midX, y: frame.midY)
        let release = window.convertPoint(toScreen: outline.convert(NSPoint(x: pickup.x + 80, y: pickup.y + 100), to: nil))
        _ = outline.prepareDraggingItems([NSDraggingItem(pasteboardWriter: writer)], at: pickup)
        try #require(outline.hasDragPreview)

        let session = NSDraggingSession()
        controller.outlineView(outline, draggingSession: session, willBeginAt: .zero, forItems: [source])
        #expect(row.isSelected)
        let pickupFade = row.layer?.sublayers?.compactMap { $0.animation(forKey: "dragSelectionFade") as? CABasicAnimation }.first
        if reduceMotion {
            #expect(pickupFade == nil)
        } else {
            #expect(pickupFade?.fromValue as? Float == 1)
            #expect(pickupFade?.toValue as? Float == 0)
        }

        controller.outlineView(outline, draggingSession: session, endedAt: release, operation: [])
        #expect(row.isSelected)
        #expect(row.isPlaylistDragActive == !reduceMotion)
        if !reduceMotion {
            window.displayIfNeeded()
            let clock = ContinuousClock()
            // The 0.3 s return can take several seconds while the rest of
            // the suite shares the main actor.
            let deadline = clock.now + .seconds(20)
            while previewRemoval == nil && clock.now < deadline {
                // The simulated drag has no AppKit event to commit each animation.
                CATransaction.flush()
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(previewRemoval?.sourceWasRestored == true)
            #expect(previewRemoval?.opacity == 0)
        } else {
            #expect(previewRemoval == nil)
        }
        #expect(!row.isPlaylistDragActive)
        #expect(row.alphaValue == 1)
        #expect(outline.selectedRowIndexes == IndexSet(integer: 0))
    }

    @Test
    func playlistCancelledDragHeadsTowardTheOffscreenSource() {
        let viewport = NSRect(x: 0, y: 400, width: 360, height: 220)
        for sourceY in [100.0, 480.0, 900.0] {
            let source = NSRect(x: 0, y: sourceY, width: 360, height: 46)
            let preview = source.insetBy(dx: -8, dy: -8)
            let destination = RowDragReturn.destination(row: source, image: preview, viewport: viewport)
            #expect(destination.frame.size == preview.size)
            #expect(destination.frame.minX == preview.minX)
            if sourceY < viewport.minY {
                #expect(destination.offscreen && destination.frame.maxY == viewport.minY)
            } else if sourceY > viewport.maxY {
                #expect(destination.offscreen && destination.frame.minY == viewport.maxY)
            } else {
                #expect(!destination.offscreen && destination.frame == preview)
            }
        }
    }

    @Test @MainActor
    func playlistDragOfSelectedGroupAndVersionsKeepsTheGrabbedVersionInFront() throws {
        let group = RowDropFixture.items()[2]
        let fixture = try RowDropFixture.outline(items: [group], expanded: [group.id])
        let outline = fixture.outline
        let window = NSWindow(contentRect: fixture.scroll.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = fixture.scroll
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        window.display()

        let nodes = try (0...2).map { row in try #require(outline.item(atRow: row) as? PlaylistNode) }
        outline.selectRowIndexes(IndexSet(0...2), byExtendingSelection: false)
        _ = outline.rowView(atRow: 1, makeIfNecessary: true)
        let rows = zip(nodes, ["/one.wav", "/one.wav", "/two.wav"]).map { node, file in
            let pasteboard = NSPasteboardItem()
            pasteboard.setString((node.itemID ?? node.versionID)!.uuidString, forType: PlaylistItemDrag.pasteboardType)
            pasteboard.setString(URL(fileURLWithPath: file).absoluteString, forType: .fileURL)
            return NSDraggingItem(pasteboardWriter: pasteboard)
        }

        let sourceFrame = outline.rect(ofRow: 1)
        let grab = NSPoint(x: 150, y: sourceFrame.midY)
        let pointer = NSPoint(x: grab.x + 6, y: grab.y + 9)
        let drag = fixture.controller.draggingItems(for: rows, pointer: pointer, grabbed: grab)
        let preview = try #require(drag.preview)
        #expect(drag.items.count == 2)
        #expect(drag.items.first === rows[1])
        #expect(preview.source === nodes[1])
        #expect(preview.image.size.height == sourceFrame.height + 3)
        #expect(preview.imageFrame(at: pointer).origin == NSPoint(x: sourceFrame.minX + 3, y: sourceFrame.minY + 9))
        let icon = drag.items[0].draggingFrame
        #expect(icon.minX == sourceFrame.minX + 6 + PlaylistRowMetrics.thumbnailX)
        #expect(icon.midY == sourceFrame.midY + 9)
        #expect(drag.items[0].imageComponents?.map(\.key) == [PlaylistRowDragPreview.rowComponentKey])
    }

    @Test @MainActor
    func playlistDragSnapshotIncludesLayerBackedArtwork() throws {
        let items = RowDropFixture.items()
        let fixture = try RowDropFixture.outline(items: items, expanded: [items[0].id])
        let outline = fixture.outline
        let window = NSWindow(contentRect: fixture.scroll.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = fixture.scroll
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        window.display()
        let row = try #require(outline.rowView(atRow: 0, makeIfNecessary: true) as? PlaylistRowView)
        let cell = try #require(outline.view(atColumn: 0, row: 0, makeIfNecessary: true) as? PlaylistItemCellView)
        let redTile = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            NSColor.systemRed.setFill()
            rect.fill()
            return true
        }
        cell.configure(.init(
            title: "Song", metadata: "Artist", duration: "3:00", hasVersions: true, isExpanded: true,
            nowPlaying: nil, warning: nil, isDimmed: false, thumbnail: redTile
        ))

        let snapshot = try #require(row.dragImage())
        #expect(snapshot.size == row.bounds.size)
        let bitmap = try #require(snapshot.representations.first as? NSBitmapImageRep)
        let artwork = try #require(bitmap.colorAt(
            x: Int((PlaylistRowMetrics.thumbnailX + 12) * CGFloat(bitmap.pixelsWide) / snapshot.size.width),
            y: bitmap.pixelsHigh / 2
        )?.usingColorSpace(.deviceRGB))
        #expect(artwork.alphaComponent > 0.9)
        #expect(artwork.redComponent > artwork.greenComponent + 0.3)

        cell.configure(.init(
            title: "Song", metadata: "Artist", duration: "3:00", hasVersions: true, isExpanded: true,
            nowPlaying: nil, warning: nil, isDimmed: true, isRejected: true, thumbnail: redTile
        ))
        let dimmedBitmap = try #require(row.dragImage()?.representations.first as? NSBitmapImageRep)
        let dimmedArtwork = try #require(dimmedBitmap.colorAt(
            x: Int((PlaylistRowMetrics.thumbnailX + 12) * CGFloat(bitmap.pixelsWide) / snapshot.size.width),
            y: bitmap.pixelsHigh / 2
        )?.usingColorSpace(.deviceRGB))
        #expect(dimmedArtwork.alphaComponent > 0.3)
        #expect(abs(dimmedArtwork.redComponent - dimmedArtwork.greenComponent) < 0.05)

        let version = try #require(outline.rowView(atRow: 1, makeIfNecessary: true) as? PlaylistRowView)
        #expect(version.dragImage()?.size == version.bounds.size)
        #expect(version.bounds.height == PlaylistRowMetrics.versionHeight)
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

        // Laid out in drag order with the card skipped; a row without a
        // file sits on the card's square.
        let row = RowDropFixture.draggingItem
        let card = row("/card.wav"), first = row("/1.wav"), fileless = row(nil), second = row("/2.wav")
        PlaylistRowDrag.layOut([first, card, fileless, second], around: card, icon: icon)
        #expect(first.draggingFrame == frames[0])
        #expect(second.draggingFrame == frames[1])
        #expect(fileless.draggingFrame == icon)
        #expect(card.draggingFrame == .zero)
    }
}

/// Four tracks for row drop tests: A with three versions, B with one, C
/// with two, D with one.
@MainActor
private enum RowDropFixture {
    struct Failed: Error {}

    static func version(_ name: String) -> PlaylistVersion {
        PlaylistVersion(
            file: PlaylistFileReference(storedURL: URL(fileURLWithPath: "/tmp/\(name).wav")),
            metadata: PlaylistMetadata(displayName: name)
        )
    }

    static func items() -> [PlaylistItem] {
        [
            PlaylistItem(title: "A", versions: ["a1", "a2", "a3"].map(version)),
            PlaylistItem(title: "B", versions: [version("b")]),
            PlaylistItem(title: "C", versions: ["c1", "c2"].map(version)),
            PlaylistItem(title: "D", versions: [version("d")]),
        ]
    }

    /// The playlist's shape: each track's versions, in order.
    static func structure(_ items: [PlaylistItem]) -> [[PlaylistVersion.ID]] {
        items.map { $0.versions.map(\.id) }
    }

    /// Every proposal AppKit makes with every multi-version track expanded:
    /// between tracks, on each track, between each expanded track's
    /// versions, and on each version row.
    static func proposals(_ items: [PlaylistItem]) -> [(row: PlaylistRowID?, childIndex: Int)] {
        var result: [(row: PlaylistRowID?, childIndex: Int)] = (-1...items.count).map { (nil, $0) }
        for item in items {
            result.append((.item(item.id), NSOutlineViewDropOnItemIndex))
            guard item.versions.count > 1 else { continue }
            result += (0...item.versions.count).map { (.item(item.id), $0) }
            result += item.versions.map { (.version($0.id), NSOutlineViewDropOnItemIndex) }
        }
        return result
    }

    /// Every set of rows a drag can carry: any tracks, any shown versions
    /// (multi-version tracks' only), and some mixing the two.
    static func draggedSets(_ items: [PlaylistItem]) -> [Set<PlaylistRowID>] {
        func subsets(_ rows: [PlaylistRowID]) -> [Set<PlaylistRowID>] {
            (1..<(1 << rows.count)).map { mask in
                Set(rows.indices.filter { mask & (1 << $0) != 0 }.map { rows[$0] })
            }
        }
        let tracks = items.map { PlaylistRowID.item($0.id) }
        let versions = items.filter { $0.versions.count > 1 }.flatMap(\.versions).map { PlaylistRowID.version($0.id) }
        let mixed: [Set<PlaylistRowID>] = [[tracks[0], versions[3]], [tracks[1], versions[0]]]
        return subsets(tracks) + subsets(versions) + mixed
    }

    /// The playlist's shape after `plan`, applied through the same
    /// operations a drop uses.
    static func apply(_ plan: PlaylistRowDrop.Plan, to items: [PlaylistItem]) throws -> [[PlaylistVersion.ID]] {
        var workspace = PlaylistWorkspace(items: items)
        switch plan {
        case .noChange:
            break
        case let .reorderItems(order):
            try workspace.reorderItems(order)
        case let .group(itemIDs, into: destination, before: anchor):
            try workspace.groupItems(itemIDs, into: destination, before: anchor)
        case let .moveVersions(versionIDs, to: destination, before: anchor):
            try workspace.moveVersions(versionIDs, to: destination, before: anchor)
        case let .separate(versionIDs, beforeItem: anchor):
            let coordinator = PlaylistCoordinator(workspace: workspace)
            guard coordinator.separateVersions(versionIDs, placement: .beforeItem(anchor), undoManager: nil) != nil else {
                throw Failed()
            }
            workspace = coordinator.workspace
        }
        return structure(workspace.items)
    }

    /// A playlist table showing `items`, with `expanded` tracks open.
    static func outline(
        items: [PlaylistItem], expanded: Set<UUID>
    ) throws -> (
        playlist: PlaylistCoordinator, controller: PlaylistOutlineController, outline: PlaylistNSOutlineView, scroll: NSScrollView
    ) {
        let playlist = PlaylistCoordinator(workspace: PlaylistWorkspace(items: items))
        let presentation = PlaylistPresentationState()
        presentation.expanded = expanded
        let controller = PlaylistOutlineController(
            playlist: playlist, presentation: presentation, artworkStore: PlaylistArtworkStore()
        )
        let scroll = controller.makeScrollView()
        scroll.frame = NSRect(x: 0, y: 0, width: 360, height: 600)
        guard let outline = scroll.documentView as? PlaylistNSOutlineView else { throw Failed() }
        refresh(controller, from: playlist, reduceMotion: true)
        return (playlist, controller, outline, scroll)
    }

    static func refresh(_ controller: PlaylistOutlineController, from playlist: PlaylistCoordinator, reduceMotion: Bool) {
        controller.update(
            items: playlist.workspace.items, fileIssues: [:], currentItemID: nil, currentVersionID: nil,
            isPlaying: false, isActive: true, moveRevision: playlist.rowMoveRevision,
            movedRows: playlist.movedPlaylistRows, reduceMotion: reduceMotion, metadataFields: []
        )
    }

    /// A row's dragging item, carrying `file` when given.
    static func draggingItem(_ file: String?) -> NSDraggingItem {
        let item = NSPasteboardItem()
        item.setString(UUID().uuidString, forType: PlaylistItemDrag.pasteboardType)
        if let file { item.setString(URL(fileURLWithPath: file).absoluteString, forType: .fileURL) }
        return NSDraggingItem(pasteboardWriter: item)
    }
}

private final class PlaylistReturnTestHost: NSView {
    var onPreviewRemoval: ((RowDragImageView) -> Void)?

    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        if let preview = subview as? RowDragImageView { onPreviewRemoval?(preview) }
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
    var draggingLocation: NSPoint = .zero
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
