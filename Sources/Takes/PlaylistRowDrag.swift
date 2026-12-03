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

/// AppKit components use bottom-left coordinates relative to the file
/// icon square. Finder can replace that square without cropping its icon.
enum RowDragImage {
    static func component(
        _ key: NSDraggingItem.ImageComponentKey, frame: NSRect, relativeTo icon: NSRect,
        draw: @escaping () -> Void
    ) -> NSDraggingImageComponent {
        let component = NSDraggingImageComponent(key: key)
        component.frame = frame.offsetBy(dx: -icon.minX, dy: -icon.minY)
        component.contents = NSImage(size: frame.size, flipped: false) { _ in
            draw()
            return true
        }
        return component
    }

    static func components(
        rowBounds: NSRect, icon: NSRect, drawRow: @escaping () -> Void
    ) -> [NSDraggingImageComponent] {
        [
            component(.label, frame: rowBounds, relativeTo: icon) {
                let outside = NSBezierPath(rect: rowBounds)
                outside.appendRect(icon)
                outside.windingRule = .evenOdd
                outside.addClip()
                drawRow()
            },
            component(.icon, frame: icon, relativeTo: icon) {
                let transform = NSAffineTransform()
                transform.translateX(by: -icon.minX, yBy: -icon.minY)
                transform.concat()
                drawRow()
            },
        ]
    }
}

/// A preview drawn above the window's contents without participating in hit testing.
final class RowDragImageView: NSView {
    private static let slideDuration: TimeInterval = 0.18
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

    func animateReturn(to origin: NSPoint, fadeAtEdge: Bool, onArrival: @escaping () -> Void = {}) {
        if fadeAtEdge {
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1, 1, 0]
            fade.keyTimes = [0, 0.65, 1]
            fade.duration = Self.slideDuration
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            layer?.add(fade, forKey: "cancelledDragFade")
        }
        slide(to: origin) { [weak self] in
            self?.removeFromSuperview()
            onArrival()
        }
    }

    func slide(to origin: NSPoint, onArrival: @escaping () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.slideDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setFrameOrigin(origin)
        } completionHandler: {
            onArrival()
        }
    }
}

/// AppKit lays out Finder's file icons from the dragging item's square.
/// The full row extends outside that square in a separate image component.
struct PlaylistRowDragPreview {
    let source: PlaylistNode
    private let rowOffset: NSPoint
    let icon: NSRect
    let components: [NSDraggingImageComponent]

    init(source: PlaylistNode, row: NSImage, sourceFrame: NSRect, grab: NSPoint,
         additionalRowCount: Int, appearance: NSAppearance, opaqueBackground: Bool) {
        self.source = source
        rowOffset = NSPoint(x: sourceFrame.minX - grab.x, y: sourceFrame.minY - grab.y)
        let iconSize = PlaylistThumbnailView.size
        let columnHeight = source.itemID != nil ? PlaylistRowMetrics.thumbnailSide : iconSize.height
        icon = NSRect(x: PlaylistRowMetrics.thumbnailX, y: (row.size.height - columnHeight) / 2,
                      width: iconSize.width, height: iconSize.height)
        components = Self.imageComponents(
            row: row, icon: icon, additionalRowCount: additionalRowCount,
            appearance: appearance, opaqueBackground: opaqueBackground
        )
    }

    func iconFrame(at pointer: NSPoint) -> NSRect {
        icon.offsetBy(dx: pointer.x + rowOffset.x, dy: pointer.y + rowOffset.y)
    }

    /// Position of the composited preview when the native icon is at this
    /// point. Both frames use the outline's flipped coordinates.
    func imageFrame(atIconOrigin origin: NSPoint, imageSize: NSSize, offset: NSPoint) -> NSRect {
        NSRect(x: origin.x - icon.minX + offset.x, y: origin.y - icon.minY + offset.y,
               width: imageSize.width, height: imageSize.height)
    }

    /// Flatten the native drag components for the return animation. The
    /// image's flipped origin is relative to the source row's top left.
    func compositedImage() -> (NSImage, NSPoint) {
        let bounds = components.reduce(NSRect.null) { $0.union($1.frame) }
        let components = self.components
        let image = NSImage(size: bounds.size, flipped: false) { _ in
            for component in components {
                (component.contents as? NSImage)?.draw(in: component.frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY))
            }
            return true
        }
        return (image, NSPoint(x: icon.minX + bounds.minX, y: icon.maxY - bounds.maxY))
    }

    static let stackComponentKey = NSDraggingItem.ImageComponentKey("rowStack")
    static let stackShadowPadding: CGFloat = 10

    static func imageComponents(
        row: NSImage, icon: NSRect, additionalRowCount: Int = 0,
        appearance: NSAppearance, opaqueBackground: Bool = false
    ) -> [NSDraggingImageComponent] {
        let rowBounds = NSRect(origin: .zero, size: row.size)
        // The outline measures from the top; image components measure from the bottom.
        let iconBounds = NSRect(x: icon.minX, y: row.size.height - icon.maxY,
                                width: icon.width, height: icon.height)
        var components: [NSDraggingImageComponent] = []
        let depth = max(additionalRowCount, 0)
        if depth > 0 {
            // The row snapshot's selection fill is inset. Extend the stack
            // from that fill so the exposed edges follow the front row.
            let front = PlaylistRowMetrics.highlightRect(in: rowBounds)
            // Keep one edge per payload item while limiting how far a
            // large selection extends beyond the grabbed row.
            let extent = min(3 * CGFloat(depth), 24)
            let scale = extent / (3 * CGFloat(depth))
            let stack = CardStack(shrink: scale, step: 4 * scale)
            let backingRows = stack.rects(behind: front, depth: depth)
            let padding = stackShadowPadding
            let frame = NSRect(x: 0, y: -extent, width: row.size.width + extent, height: row.size.height + extent)
                .insetBy(dx: -padding, dy: -padding)
            components.append(RowDragImage.component(stackComponentKey, frame: frame, relativeTo: iconBounds) {
                guard let context = NSGraphicsContext.current?.cgContext else { return }
                context.translateBy(x: padding, y: frame.height - padding)
                context.scaleBy(x: 1, y: -1)
                let radius = PlaylistRowMetrics.highlightRadius
                let clip = CGMutablePath()
                clip.addRect(NSRect(x: -padding, y: -padding, width: frame.width, height: frame.height))
                clip.addRoundedRect(in: front, cornerWidth: radius, cornerHeight: radius)
                context.addPath(clip)
                context.clip(using: .evenOdd)
                context.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: PlaylistRowPalette.dragCardShadow.cgColor)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                appearance.performAsCurrentDrawingAppearance {
                    let near = PlaylistRowPalette.dragCardStackNear.cgColor
                    let far = PlaylistRowPalette.dragCardStackFar.cgColor
                    for index in backingRows.indices.reversed() {
                        let card = backingRows[index]
                        let corner = stack.cornerRadius(radius, behind: index + 1)
                        context.setFillColor(index == 0 ? near : far)
                        context.addPath(CGPath(roundedRect: card, cornerWidth: corner, cornerHeight: corner, transform: nil))
                        context.fillPath()
                    }
                }
                context.endTransparencyLayer()
            })
        }
        components += RowDragImage.components(rowBounds: rowBounds, icon: iconBounds) {
            if opaqueBackground {
                appearance.performAsCurrentDrawingAppearance {
                    let radius = PlaylistRowMetrics.highlightRadius
                    PlaylistRowPalette.dragRowSurface.setFill()
                    NSBezierPath(roundedRect: PlaylistRowMetrics.highlightRect(in: rowBounds), xRadius: radius, yRadius: radius).fill()
                }
            }
            row.draw(in: rowBounds)
        }
        return components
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
