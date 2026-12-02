import AppKit
import CoreImage

// Playlist row drags: where a drop lands (`PlaylistRowDrop`), the drag in
// flight (`PlaylistRowDrag`), and what it shows (`PlaylistDragCard`,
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
/// declined on release, which slides the card back.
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

/// A playlist row drag in flight from the table: the rows it carries and
/// the card it shows.
struct PlaylistRowDrag {
    /// The grabbed row's card (`PlaylistDragCard`), kept so artwork decoded
    /// mid-drag can replace the placeholder.
    struct Card {
        /// The grabbed row's item or version ID.
        let id: UUID
        var card: PlaylistDragCard
        let width: CGFloat
        /// The card's thumbnail square, its dragging frame, in the
        /// outline's coordinates.
        let icon: NSRect
        /// Artwork not decoded when the drag began: possibly a version's,
        /// which no row shows.
        var pendingArtwork: (id: UUID, url: URL)?
    }

    /// The dragged rows, as AppKit reports them. In-app drops read these,
    /// never the pasteboard.
    var nodes: [PlaylistNode] = []
    var card: Card?
    weak var session: NSDraggingSession?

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

    /// Drops dragging items whose file an earlier one (or `card`, which
    /// always stays) already carries. AppKit's count badge counts dragging
    /// items, so a track dragged with its key version's row would otherwise
    /// count that file twice. Rows without a file all stay.
    static func removingDuplicateFiles(_ items: [NSDraggingItem], keeping card: NSDraggingItem?) -> [NSDraggingItem] {
        var claimed = Set<String>()
        if let card, let url = file(of: card) { claimed.insert(url) }
        return items.filter { item in
            guard item !== card, let url = file(of: item) else { return true }
            return claimed.insert(url).inserted
        }
    }

    /// Places every dragging item but the card, none with an image: each
    /// file in its own square under the card (`RowDragFileLayout`), and rows
    /// without a file on the card's square. `icon` is the card's frame.
    static func layOut(_ items: [NSDraggingItem], around card: NSDraggingItem, icon: NSRect) {
        let others = items.filter { $0 !== card }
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

enum RowDragCardPlacement {
    static func leadingEdge(sourceLeading: CGFloat, grabX: CGFloat, width: CGFloat) -> CGFloat {
        let trailingMargin: CGFloat = 24
        return max(sourceLeading, grabX - width + trailingMargin)
    }
}

/// Where a row drag's other files sit: a square the size of the card's
/// thumbnail each, in a column under it, in drag order. They draw nothing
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

    /// `icon` is the card's thumbnail square, the card's dragging frame.
    static func frames(under icon: NSRect, count: Int) -> [NSRect] {
        (0..<max(count, 0)).map { index in
            icon.offsetBy(dx: 0, dy: CGFloat(index + 1) * pitch)
        }
    }
}

/// The drag image of a playlist row: an item-row-height card with the
/// item row's look but no chevron or duration, so it stays narrow. Track
/// and version rows make the same card: the thumbnail (stack, greyscale
/// dimming, broken-heart badge and warning as on the item row) beside the
/// title over the metadata line. A multi-row drag shows one card, the
/// grabbed row's, with up to `maximumStackDepth` cards behind it. Drawn in
/// Core Graphics because the row's thumbnail is layer content (and a Core
/// Image filter) that a view snapshot doesn't capture; it shares the row's
/// geometry, colours, badge cutout and greyscale filter.
struct PlaylistDragCard {
    var title: String
    var metadata: String
    var artwork: NSImage?
    /// The item has several versions: the thumbnail's stacked edges.
    var isStacked: Bool
    var warning: Bool
    var isRejected: Bool
    var isDimmed: Bool
    /// Cards stacked behind this one, for the other dragged rows.
    var stackDepth = 0

    /// Room around the card for its shadow.
    static let shadowPadding: CGFloat = 10
    static let maximumWidth: CGFloat = 240
    /// Thumbnail inset from the card's leading edge, matching its top inset.
    static let thumbnailX: CGFloat = 6
    static let textPadding: CGFloat = 10
    static let maximumStackDepth = 2
    static let stack = CardStack(shrink: 1, step: 4)
    static let height = PlaylistRowMetrics.itemHeight

    private static var titleFont: NSFont { .systemFont(ofSize: 13, weight: .semibold) }
    private static var metadataFont: NSFont { .systemFont(ofSize: 11) }
    private static var textX: CGFloat { thumbnailX + PlaylistRowMetrics.thumbnailSide + PlaylistRowMetrics.gap }

    /// Fits the title and metadata, within `maximum` and `maximumWidth`.
    func width(maximum: CGFloat) -> CGFloat {
        let textWidth = max(
            Self.textWidth(title, font: Self.titleFont),
            metadata.isEmpty ? 0 : Self.textWidth(metadata, font: Self.metadataFont)
        )
        return min(Self.textX + textWidth + Self.textPadding, Self.maximumWidth, maximum).rounded(.up)
    }

    /// The front card's top-left corner in the image, past the shadow
    /// padding.
    var cardOrigin: NSPoint {
        NSPoint(x: Self.shadowPadding, y: Self.shadowPadding)
    }

    /// The key of the card component: the shadow, the cards behind and the
    /// front card's fill, under the icon and label.
    static let cardComponentKey = NSDraggingItem.ImageComponentKey("card")

    /// The whole drag image: the card and the cards behind it, with room
    /// for the shadow.
    func imageSize(width: CGFloat) -> NSSize {
        let extent = Self.stack.extent(depth: stackDepth)
        return NSSize(
            width: cardOrigin.x + width + extent + Self.shadowPadding,
            height: cardOrigin.y + Self.height + extent + Self.shadowPadding
        )
    }

    /// The thumbnail's square in the image (flipped): the tile with room
    /// for its stack edges and badge, as in `PlaylistThumbnailView`.
    var iconRect: NSRect {
        NSRect(
            origin: NSPoint(
                x: cardOrigin.x + Self.thumbnailX,
                y: cardOrigin.y + (Self.height - PlaylistRowMetrics.thumbnailSide) / 2
            ),
            size: PlaylistThumbnailView.size
        )
    }

    /// The title and metadata's rect in the image (flipped).
    func labelRect(width: CGFloat) -> NSRect {
        NSRect(x: cardOrigin.x + Self.textX, y: cardOrigin.y, width: width - Self.textX - Self.textPadding, height: Self.height)
    }

    /// The drag image in three components, painted in order: the card
    /// (`cardComponentKey`), the thumbnail as the icon and the title and
    /// metadata as the label. A destination may restyle the parts: Finder
    /// draws a file's icon in place of the item's image when the pointer
    /// pauses over it. Drawn as one image, the whole card was the icon
    /// component, and Finder cropped the file icon to the card's shape.
    ///
    /// The dragging item's frame is the thumbnail's square (`iconRect`)
    /// alone, the same square every other file gets (`RowDragFileLayout`);
    /// the card and label hang outside it, since AppKit doesn't clip
    /// components. Finder scales each item's place from its frame when it
    /// swaps in file icons, so a card-sized frame set the card's icon off
    /// the column of the others.
    ///
    /// Component frames are in the dragging item's bounds with the origin
    /// at the bottom left, as AppKit's own table rows give them, although
    /// the outline is flipped.
    func imageComponents(width: CGFloat, appearance: NSAppearance) -> [NSDraggingImageComponent] {
        let size = imageSize(width: width)
        let bounds = iconRect
        func component(
            _ key: NSDraggingItem.ImageComponentKey, _ rect: NSRect, draw: @escaping () -> Void
        ) -> NSDraggingImageComponent {
            let component = NSDraggingImageComponent(key: key)
            component.frame = NSRect(
                x: rect.minX - bounds.minX, y: bounds.maxY - rect.maxY, width: rect.width, height: rect.height
            )
            component.contents = NSImage(size: rect.size, flipped: true) { _ in
                appearance.performAsCurrentDrawingAppearance(draw)
                return true
            }
            return component
        }
        let card = NSRect(origin: cardOrigin, size: NSSize(width: width, height: Self.height))
        let label = labelRect(width: width)
        let side = PlaylistRowMetrics.thumbnailSide
        return [
            component(Self.cardComponentKey, NSRect(origin: .zero, size: size)) { self.drawCard(card) },
            component(.icon, bounds) {
                guard let context = NSGraphicsContext.current?.cgContext else { return }
                self.drawThumbnail(
                    tile: NSRect(x: 0, y: 0, width: side, height: side), artwork: self.artwork,
                    isStacked: self.isStacked, warning: self.warning, isRejected: self.isRejected, in: context
                )
            },
            component(.label, label) { self.drawLabel(in: NSRect(origin: .zero, size: label.size)) },
        ]
    }

    private func drawCard(_ card: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let radius = PlaylistRowMetrics.highlightRadius
        // One shadow under the stack and the card together.
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: PlaylistRowPalette.dragCardShadow.cgColor)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        let fills = [PlaylistRowPalette.dragCardStackNear, PlaylistRowPalette.dragCardStackFar]
        let behind = Self.stack.rects(behind: card, depth: stackDepth).enumerated().map { index, rect in
            (rect, fills[min(index, fills.count - 1)], Self.stack.cornerRadius(radius, behind: index + 1))
        }
        for (rect, fill, radius) in behind.reversed() + [(card, PlaylistRowPalette.dragCardFill, radius)] {
            fill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
            border.lineWidth = 1
            PlaylistRowPalette.dragCardBorder.setStroke()
            border.stroke()
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// The title over the metadata line, centred in `textRect`.
    private func drawLabel(in textRect: NSRect) {
        let height = textRect.height
        let style = PlaylistRowTextStyle.resolve(emphasized: false, nowPlaying: false, dimmed: isDimmed)
        let titleFont = Self.titleFont
        let titleHeight = Self.lineHeight(titleFont)
        if metadata.isEmpty {
            Self.drawText(title, font: titleFont, color: style.title, truncation: .byTruncatingMiddle,
                          in: NSRect(x: textRect.minX, y: textRect.minY + (height - titleHeight) / 2, width: textRect.width, height: titleHeight))
        } else {
            let metadataHeight = Self.lineHeight(Self.metadataFont)
            let top = textRect.minY + ((height - titleHeight - 1 - metadataHeight) / 2).rounded()
            Self.drawText(title, font: titleFont, color: style.title, truncation: .byTruncatingMiddle,
                          in: NSRect(x: textRect.minX, y: top, width: textRect.width, height: titleHeight))
            Self.drawText(metadata, font: Self.metadataFont, color: style.detail, truncation: .byTruncatingTail,
                          in: NSRect(x: textRect.minX, y: top + titleHeight + 1, width: textRect.width, height: metadataHeight))
        }
    }

    /// The row thumbnail's layers, in the same geometry
    /// (`PlaylistThumbnailView`): stack edges, then the tile, with the
    /// badge's ring cut out of both.
    private func drawThumbnail(
        tile: NSRect, artwork: NSImage?, isStacked: Bool, warning: Bool, isRejected: Bool, in context: CGContext
    ) {
        typealias M = PlaylistRowMetrics
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        if isStacked {
            let strips = M.thumbnailStack.visibleStrips(behind: tile, depth: M.thumbnailStackDepth, radius: M.thumbnailRadius)
            for (strip, color) in zip(strips, [PlaylistRowPalette.stackNearEdge, PlaylistRowPalette.stackFarEdge]) {
                context.setFillColor(color.cgColor)
                context.addPath(strip)
                context.fillPath()
            }
        }
        // The tile and its image, as the row's tile layer draws them: a
        // dimmed tile goes to 45% with its image greyed by the same filter
        // (`PlaylistThumbnailView.desaturated`), and a missing file's empty
        // tile stays at full strength.
        let image = PlaylistThumbnailView.tileImage(artwork: artwork, status: warning ? .warning("") : .none)
        let dims = isDimmed && image != nil
        context.saveGState()
        NSBezierPath(roundedRect: tile, xRadius: M.thumbnailRadius, yRadius: M.thumbnailRadius).addClip()
        if dims { context.setAlpha(PlaylistRowPalette.dimmedThumbnailOpacity) }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        PlaylistRowPalette.thumbnailFill.setFill()
        tile.fill()
        if let image {
            (dims ? PlaylistThumbnailView.desaturated(image) : image).draw(
                in: tile, from: Self.aspectFillSource(image.size, in: tile.size),
                operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
            )
        }
        context.endTransparencyLayer()
        context.restoreGState()
        if isRejected {
            let badge = PlaylistThumbnailView.badgeFrame
            // The badge frame is in the thumbnail view, whose tile is at
            // `tileRect`.
            let origin = CGPoint(x: tile.minX - PlaylistThumbnailView.tileRect.minX, y: tile.minY - PlaylistThumbnailView.tileRect.minY)
            var transform = CGAffineTransform(translationX: origin.x, y: origin.y)
            if let cutout = PlaylistThumbnailView.badgeCutout.copy(using: &transform) {
                context.saveGState()
                context.setBlendMode(.clear)
                context.addPath(cutout)
                context.fillPath()
                context.restoreGState()
            }
            context.endTransparencyLayer()
            RejectedMark.image(size: PlaylistThumbnailView.badgeSide).draw(in: badge.offsetBy(dx: origin.x, dy: origin.y))
        } else {
            context.endTransparencyLayer()
        }
        if warning, let glyph = PlaylistGlyph.warning(size: 16) {
            let size = glyph.size
            glyph.draw(in: NSRect(x: tile.midX - size.width / 2, y: tile.midY - size.height / 2, width: size.width, height: size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    /// The centred source rect that fills `target` without distortion.
    static func aspectFillSource(_ source: NSSize, in target: NSSize) -> NSRect {
        guard source.width > 0, source.height > 0, target.width > 0, target.height > 0 else { return .zero }
        let scale = max(target.width / source.width, target.height / source.height)
        let width = target.width / scale, height = target.height / scale
        return NSRect(x: (source.width - width) / 2, y: (source.height - height) / 2, width: width, height: height)
    }

    private static func attributes(font: NSFont, color: NSColor, truncation: NSLineBreakMode) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = truncation
        return [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
    }

    private static func textWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    private static func drawText(_ text: String, font: NSFont, color: NSColor, truncation: NSLineBreakMode, in rect: NSRect) {
        NSAttributedString(string: text, attributes: attributes(font: font, color: color, truncation: truncation))
            .draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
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
