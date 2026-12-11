import AppKit

// Playlist row drags: where a drop lands (`PlaylistRowDrop`), the drag in
// flight (`PlaylistRowDrag`), and what it shows (`PlaylistRowDragPreview`,
// `RowDragFileLayout`, `PlaylistDropInsertionLine`). The table's own
// callbacks live in `PlaylistOutlineController`; the design and the AppKit
// and Finder behaviour it works around are in docs/playlist-row-drag.md.

// MARK: - Drop resolution

/// What dropping a playlist row drag at AppKit's proposed spot does. Pure
/// over playlist values, so every proposal can be tested without a table.
///
/// A drag of the table's own rows always resolves to a plan: the table
/// never refuses it. Over a destination that refuses a drag, AppKit
/// re-forms the drag and moves its count badge, so a drop that would change
/// nothing is `.noChange`, validated as a move with no feedback and
/// declined on release, which slides the preview back.
struct PlaylistRowDrop: Equatable {
    enum Plan: Equatable {
        /// Leaves the playlist as it is: a drop on a dragged row, between
        /// rows that keeps the order, of versions on their own track, or of
        /// a drag mixing tracks and versions.
        case noChange
        case reorderItems([PlaylistItem.ID])
        case group([PlaylistItem.ID], into: PlaylistItem.ID, before: PlaylistVersion.ID?)
        case separate([PlaylistVersion.ID], beforeItem: PlaylistItem.ID?)
        case moveVersions([PlaylistVersion.ID], to: PlaylistItem.ID, before: PlaylistVersion.ID?)
    }

    /// Where the table shows the drop: under `parent` (nil for the top
    /// level) before child `childIndex`, or on `parent` itself when
    /// `childIndex` is `NSOutlineViewDropOnItemIndex`.
    struct Target: Equatable {
        let parent: PlaylistItem.ID?
        let childIndex: Int

        var isOnItem: Bool { childIndex == NSOutlineViewDropOnItemIndex }
    }

    let plan: Plan
    /// Nil for `.noChange`, which keeps AppKit's proposal and shows nothing.
    let target: Target?

    static let noChange = PlaylistRowDrop(plan: .noChange, target: nil)

    /// `proposedRow` is the row AppKit proposes (nil for the top level) and
    /// `childIndex` the child index under it (`NSOutlineViewDropOnItemIndex`
    /// for a drop on the row). `isExpanded` says whether a track shows its
    /// version rows.
    static func resolve(
        dragging dragged: Set<PlaylistRowID>, in items: [PlaylistItem],
        proposedRow: PlaylistRowID?, childIndex: Int,
        isExpanded: (PlaylistItem.ID) -> Bool
    ) -> PlaylistRowDrop {
        let draggedItems = items.map(\.id).filter { dragged.contains(.item($0)) }
        let draggedVersions = items.flatMap(\.versions).map(\.id).filter { dragged.contains(.version($0)) }
        // A drag carries tracks or versions; one mixing them drops nowhere.
        guard draggedItems.isEmpty != draggedVersions.isEmpty else { return .noChange }

        // The proposal as a target track (nil for the top level) and a child
        // index. A drop on a version row inserts before that version.
        var target: PlaylistItem?
        var index = childIndex
        switch proposedRow {
        case nil:
            break
        case let .item(id)?:
            guard let item = items.first(where: { $0.id == id }) else { return .noChange }
            target = item
        case let .version(id)?:
            guard let owner = items.first(where: { $0.versions.contains { $0.id == id } }),
                  let position = owner.versions.firstIndex(where: { $0.id == id }) else { return .noChange }
            target = owner
            index = position
        }
        return draggedItems.isEmpty
            ? resolveVersions(draggedVersions, in: items, onto: target, at: index)
            : resolveItems(draggedItems, in: items, onto: target, at: index, isExpanded: isExpanded)
    }

    /// Tracks dropped between tracks reorder. On a track, or between the
    /// versions of an expanded one, they group into it.
    private static func resolveItems(
        _ dragged: [PlaylistItem.ID], in items: [PlaylistItem], onto target: PlaylistItem?, at index: Int,
        isExpanded: (PlaylistItem.ID) -> Bool
    ) -> PlaylistRowDrop {
        let moving = Set(dragged)
        guard let target else {
            let insertion = index < 0 ? items.count : min(index, items.count)
            let anchor = items[insertion...].first { !moving.contains($0.id) }?.id
            var order = items.map(\.id).filter { !moving.contains($0) }
            order.insert(contentsOf: dragged, at: anchor.flatMap { order.firstIndex(of: $0) } ?? order.endIndex)
            guard order != items.map(\.id) else { return .noChange }
            return PlaylistRowDrop(plan: .reorderItems(order), target: Target(parent: nil, childIndex: insertion))
        }
        guard !moving.contains(target.id) else { return .noChange }
        let insertion = index >= 0 && isExpanded(target.id)
            ? min(index, target.versions.count)
            : NSOutlineViewDropOnItemIndex
        let anchor = target.versions.indices.contains(insertion) ? target.versions[insertion].id : nil
        return PlaylistRowDrop(
            plan: .group(dragged, into: target.id, before: anchor),
            target: Target(parent: target.id, childIndex: insertion)
        )
    }

    /// Versions dropped between tracks become tracks of their own. On a
    /// track they join it; between its versions they move there.
    private static func resolveVersions(
        _ dragged: [PlaylistVersion.ID], in items: [PlaylistItem], onto target: PlaylistItem?, at index: Int
    ) -> PlaylistRowDrop {
        guard let target else {
            let insertion = index < 0 ? items.count : min(index, items.count)
            let anchor = insertion < items.count ? items[insertion].id : nil
            return PlaylistRowDrop(
                plan: .separate(dragged, beforeItem: anchor), target: Target(parent: nil, childIndex: insertion)
            )
        }
        let moving = Set(dragged)
        let current = target.versions.map(\.id)
        let isIncoming = dragged.contains { !current.contains($0) }
        guard index >= 0 else {
            // On their own track, versions stay where they are.
            guard isIncoming else { return .noChange }
            return PlaylistRowDrop(
                plan: .moveVersions(dragged, to: target.id, before: nil),
                target: Target(parent: target.id, childIndex: NSOutlineViewDropOnItemIndex)
            )
        }
        let insertion = min(index, current.count)
        let anchor = current[insertion...].first { !moving.contains($0) }
        if !isIncoming {
            var order = current.filter { !moving.contains($0) }
            order.insert(contentsOf: dragged, at: anchor.flatMap { order.firstIndex(of: $0) } ?? order.endIndex)
            guard order != current else { return .noChange }
        }
        return PlaylistRowDrop(
            plan: .moveVersions(dragged, to: target.id, before: anchor),
            target: Target(parent: target.id, childIndex: insertion)
        )
    }
}

// MARK: - Drag source

/// The rows AppKit reports for an in-flight drag. In-app drops read these
/// rows directly.
struct PlaylistRowDrag {
    var nodes: [PlaylistNode] = []

    var rowIDs: Set<PlaylistRowID> { Set(nodes.map(\.rowID)) }

    func contains(_ node: PlaylistNode) -> Bool { nodes.contains(node) }

    /// The file a dragging item carries out of Takes, if any.
    static func file(of item: NSDraggingItem) -> String? {
        (item.item as? NSPasteboardItem)?.string(forType: .fileURL)
    }

    /// The item or version ID of the row a dragging item stands for.
    static func rowID(of item: NSDraggingItem) -> UUID? {
        (item.item as? NSPasteboardItem)?.string(forType: PlaylistItemDrag.pasteboardType)
            .flatMap(UUID.init(uuidString:))
    }

    /// Drops dragging items whose file an earlier one (or `leader`, which
    /// always stays) already carries. AppKit's count badge counts dragging
    /// items, so a track dragged with its key version's row would otherwise
    /// count that file twice. Rows without a file all stay.
    static func removingDuplicateFiles(_ items: [NSDraggingItem], keeping leader: NSDraggingItem?) -> [NSDraggingItem] {
        var claimed = Set<String>()
        if let leader, let url = file(of: leader) { claimed.insert(url) }
        return items.filter { item in
            guard item !== leader, let url = file(of: item) else { return true }
            return claimed.insert(url).inserted
        }
    }

    /// Places every dragging item but the leader, none with an image: each
    /// file in its own square under the leader (`RowDragFileLayout`), and rows
    /// without a file on the leader's square. `icon` is the leader's frame.
    static func layOut(_ items: [NSDraggingItem], around leader: NSDraggingItem, icon: NSRect) {
        let others = items.filter { $0 !== leader }
        let files = others.filter { file(of: $0) != nil }
        for (item, frame) in zip(files, RowDragFileLayout.frames(under: icon, count: files.count)) {
            item.setDraggingFrame(frame, contents: nil)
        }
        for item in others where file(of: item) == nil {
            item.setDraggingFrame(icon, contents: nil)
        }
    }
}

// MARK: - Drag image

/// Where a row drag's other files sit: a square the size of the leader's
/// icon each, in a column under it, in drag order. They draw nothing
/// over Takes. Finder draws a file icon for each item when the pointer
/// pauses over it, so each file needs a square of its own: row-shaped
/// frames cropped the icons to strips, the versions an item row brings
/// shared its frame and piled up, and rows that kept their own frames left
/// a gap where a duplicate file had been dropped. Flipped coordinates.
enum RowDragFileLayout {
    /// From one square's top to the next. Finder scales the column so a
    /// square becomes one of its icons and hangs the file's name, up to two
    /// lines, below each: at its default 64 pt icons a file then takes
    /// about 1.6 squares, and the row pitch (46 pt) ran each name into the
    /// next icon.
    static let pitch: CGFloat = 64

    /// `icon` is the leader's square dragging frame.
    static func frames(under icon: NSRect, count: Int) -> [NSRect] {
        (0..<max(count, 0)).map { index in
            icon.offsetBy(dx: 0, dy: CGFloat(index + 1) * pitch)
        }
    }
}

/// A preview drawn above the window's contents without participating in hit testing.
final class RowDragImageView: NSView {
    private static let slideDuration: TimeInterval = 0.18
    private static let fadeDuration: TimeInterval = 0.12
    private let image: NSImage

    init(frame: NSRect, image: NSImage) {
        self.image = image
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds)
    }

    func animateReturn(to origin: NSPoint, fadeAtEdge: Bool, onArrival: @escaping @MainActor () -> Void) {
        if fadeAtEdge {
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1, 1, 0]
            fade.keyTimes = [0, 0.65, 1]
            fade.duration = Self.slideDuration
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            layer?.add(fade, forKey: "cancelledDragFade")
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.slideDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setFrameOrigin(origin)
        } completionHandler: {
            MainActor.assumeIsolated { onArrival() }
        }
    }

    func fadeOutAndRemove(onCompletion: @escaping @MainActor () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeDuration
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                self?.removeFromSuperview()
                onCompletion()
            }
        }
    }
}

/// AppKit lays out Finder's file icons from the dragging item's square.
/// A single custom component keeps the full row together as destinations change.
struct PlaylistRowDragPreview {
    static let rowComponentKey = NSDraggingItem.ImageComponentKey("rowPreview")

    let source: PlaylistNode
    let includesSelection: Bool
    let image: NSImage
    private let rowOffset: NSPoint
    private let leftStackExtent: CGFloat
    private let icon: NSRect
    private let rowComponent: NSDraggingImageComponent

    @MainActor
    init(source: PlaylistNode, row: NSImage, sourceFrame: NSRect, grab: NSPoint,
         additionalRowCount: Int, appearance: NSAppearance, opaqueBackground: Bool) {
        self.source = source
        includesSelection = !opaqueBackground
        rowOffset = NSPoint(x: sourceFrame.minX - grab.x, y: sourceFrame.minY - grab.y)
        let iconSize = PlaylistThumbnailView.size
        let columnHeight = source.itemID != nil ? PlaylistRowMetrics.thumbnailSide : iconSize.height
        icon = NSRect(x: PlaylistRowMetrics.thumbnailX, y: (row.size.height - columnHeight) / 2,
                      width: iconSize.width, height: iconSize.height)
        image = Self.makeImage(
            row: row, additionalRowCount: additionalRowCount,
            appearance: appearance, opaqueBackground: opaqueBackground
        )
        leftStackExtent = image.size.width - row.size.width
        // AppKit measures the component relative to the bottom left of the file square.
        let component = NSDraggingImageComponent(key: Self.rowComponentKey)
        component.frame = NSRect(x: -icon.minX - leftStackExtent, y: icon.maxY - image.size.height,
                                 width: image.size.width, height: image.size.height)
        component.contents = image
        rowComponent = component
    }

    func configure(_ item: NSDraggingItem, at pointer: NSPoint) {
        item.draggingFrame = icon.offsetBy(dx: pointer.x + rowOffset.x, dy: pointer.y + rowOffset.y)
        item.imageComponentsProvider = { [rowComponent] in [rowComponent] }
    }

    /// The preview in the outline's flipped coordinates.
    func imageFrame(at pointer: NSPoint) -> NSRect {
        imageFrame(alignedToRowAt: NSPoint(x: pointer.x + rowOffset.x, y: pointer.y + rowOffset.y))
    }

    func imageFrame(alignedToRowAt origin: NSPoint) -> NSRect {
        NSRect(origin: NSPoint(x: origin.x - leftStackExtent, y: origin.y), size: image.size)
    }

    static func makeImage(
        row: NSImage, additionalRowCount: Int = 0,
        appearance: NSAppearance, opaqueBackground: Bool = false
    ) -> NSImage {
        let radius = PlaylistRowMetrics.highlightRadius
        let depth = max(additionalRowCount, 0)
        // Keep one edge per payload item, with a 24 pt cap on the stack.
        let previewStack = CardStack(shrink: 1, step: 4)
        let fullExtent = previewStack.extent(depth: depth)
        let extent = min(fullExtent, 24)
        let front = PlaylistRowMetrics.highlightRect(in: NSRect(x: extent, y: 0, width: row.size.width, height: row.size.height))
        let scale = fullExtent > 0 ? extent / fullExtent : 1
        let stack = CardStack(shrink: previewStack.shrink * scale, step: previewStack.step * scale)
        let strips = stack.visibleStrips(behind: front, depth: depth, radius: radius)
        let size = NSSize(width: row.size.width + extent, height: row.size.height + extent)
        return NSImage(size: size, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            appearance.performAsCurrentDrawingAppearance {
                let near = PlaylistRowPalette.stackNearEdge.cgColor
                let far = PlaylistRowPalette.stackFarEdge.cgColor
                for (index, strip) in strips.enumerated() {
                    context.setFillColor(index == 0 ? near : far)
                    context.addPath(strip)
                    context.fillPath()
                }
                if opaqueBackground {
                    context.setFillColor(PlaylistRowPalette.dragRowSurface.cgColor)
                    context.addPath(CGPath(roundedRect: front, cornerWidth: radius, cornerHeight: radius, transform: nil))
                    context.fillPath()
                }
            }
            context.restoreGState()
            row.draw(in: NSRect(origin: NSPoint(x: extent, y: extent), size: row.size))
            return true
        }
    }
}

/// A cancelled preview travels toward the source in the scrolled document.
/// If the source is outside the viewport, the visible part ends at that edge.
enum RowDragReturn {
    static func destination(row: NSRect, image: NSRect, viewport: NSRect) -> (frame: NSRect, offscreen: Bool) {
        if row.maxY <= viewport.minY {
            return (image.offsetBy(dx: 0, dy: viewport.minY - image.maxY), true)
        }
        if row.minY >= viewport.maxY {
            return (image.offsetBy(dx: 0, dy: viewport.maxY - image.minY), true)
        }
        return (image, false)
    }
}

enum PlaylistRowDragScroll {
    static func maximumStep(elapsed: TimeInterval, distanceFromEdge: CGFloat) -> CGFloat {
        // AppKit decides when and in which direction to autoscroll. Ease
        // the speed across its edge zone rather than jumping to the cap.
        let penetration = 1 - min(max(distanceFromEdge / 48, 0), 1)
        let eased = penetration * penetration * (3 - 2 * penetration)
        let speed = 72 + 288 * eased
        return speed * min(max(elapsed, 0), 1.0 / 20)
    }
}

// MARK: - Drop feedback

final class PlaylistDropInsertionLine: NSView {
    static let markerDiameter: CGFloat = 8

    init() {
        super.init(frame: .zero)
        autoresizingMask = [.width]
        wantsLayer = true
        layer?.zPosition = 2
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        NSColor.controlAccentColor.setStroke()
        let diameter = Self.markerDiameter
        let marker = NSRect(x: bounds.minX, y: bounds.minY, width: diameter, height: diameter)
        let joinX = marker.maxX - 1
        let line = NSRect(x: joinX, y: bounds.midY - 1, width: max(0, bounds.maxX - joinX), height: 2)
        NSBezierPath(roundedRect: line, xRadius: 1, yRadius: 1).fill()
        let ring = NSBezierPath(ovalIn: marker.insetBy(dx: 1, dy: 1))
        ring.lineWidth = 2
        ring.stroke()
    }
}
