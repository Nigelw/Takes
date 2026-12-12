import AppKit
import Combine
import os
import SwiftUI
import UniformTypeIdentifiers

struct NumericControlConfiguration: Equatable {
    let range: ClosedRange<Int>
    let step: Int
    let largeStep: Int
    let suffix: String

    static let gain = NumericControlConfiguration(range: -24...24, step: 1, largeStep: 10, suffix: "dB")
    static let offset = NumericControlConfiguration(range: -300_000...300_000, step: 100, largeStep: 500, suffix: "ms")

    func clamped(_ value: Int) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }

    func steppedValue(from value: Int, direction: Int, largeStep: Bool) -> Int {
        clamped(value + (largeStep ? self.largeStep : step) * direction)
    }

    func steppedValue(fromText text: String, fallbackValue: Int, direction: Int, largeStep: Bool) -> Int {
        let parsed = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? fallbackValue
        return steppedValue(from: parsed, direction: direction, largeStep: largeStep)
    }

    static func isLargeStepCommand(_ selector: Selector) -> Bool {
        selector == #selector(NSResponder.moveUpAndModifySelection(_:))
            || selector == #selector(NSResponder.moveDownAndModifySelection(_:))
    }

    static func isLargeStepModifierFlags(_ modifierFlags: NSEvent.ModifierFlags) -> Bool {
        modifierFlags.contains(.shift)
    }

    static func isCancelEditingCommand(_ selector: Selector) -> Bool {
        selector == #selector(NSResponder.cancelOperation(_:))
    }
}

struct SwitchTrackModifierPolicy {
    static func selectsPreviousTrack(
        currentEventFlags: NSEvent.ModifierFlags?,
        fallbackFlags: NSEvent.ModifierFlags = NSEvent.modifierFlags
    ) -> Bool {
        currentEventFlags?.contains(.shift) == true || fallbackFlags.contains(.shift)
    }
}

enum WaveformTrackSelectionPolicy {
    static func trackIndex(atY y: CGFloat, rowStep: CGFloat, trackCount: Int) -> Int? {
        guard trackCount > 0, rowStep > 0, y >= 0 else { return nil }
        let index = Int((y / rowStep).rounded(.down))
        guard index < trackCount else { return nil }
        return index
    }
}

struct NumericControlEditState {
    private(set) var committedValue: Int
    private(set) var pendingText: String?

    init(committedValue: Int) {
        self.committedValue = committedValue
    }

    mutating func beginEditing(currentValue: Int) {
        committedValue = currentValue
        pendingText = nil
    }

    mutating func beginEditing(
        displayedText: String,
        fallbackValue: Int,
        configuration: NumericControlConfiguration
    ) {
        let trimmed = displayedText.trimmingCharacters(in: .whitespacesAndNewlines)
        beginEditing(currentValue: configuration.clamped(Int(trimmed) ?? fallbackValue))
    }

    mutating func refreshCommittedValue(_ value: Int) {
        guard pendingText == nil else { return }
        committedValue = value
    }

    mutating func updatePendingText(_ text: String) {
        pendingText = text
    }

    mutating func cancelledValue() -> Int {
        pendingText = nil
        return committedValue
    }

    mutating func commit(_ value: Int) {
        committedValue = value
        pendingText = nil
    }

    mutating func commitPendingText(
        fallbackValue: Int,
        configuration: NumericControlConfiguration
    ) -> Int {
        guard let pendingText else { return committedValue }
        let trimmed = pendingText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = Int(trimmed) ?? fallbackValue
        let clamped = configuration.clamped(parsed)
        commit(clamped)
        return clamped
    }

    mutating func stepEditingText(
        currentText: String,
        fallbackValue: Int,
        configuration: NumericControlConfiguration,
        direction: Int,
        largeStep: Bool
    ) -> Int {
        let stepped = configuration.steppedValue(
            fromText: currentText,
            fallbackValue: fallbackValue,
            direction: direction,
            largeStep: largeStep
        )
        updatePendingText("\(stepped)")
        return stepped
    }
}

enum NumericInputKeyEquivalentPolicy {
    static func routesToFieldEditor(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> Bool {
        keyCode == 123 || keyCode == 124 || keyCode == 125 || keyCode == 126
    }

    static func routesToFieldEditor(event: NSEvent) -> Bool {
        routesToFieldEditor(
            keyCode: event.keyCode,
            modifierFlags: event.modifierFlags
        )
    }
}

struct NumericControlFocusPolicy {
    @MainActor
    static func isTextInputView(_ view: NSView) -> Bool {
        var currentView: NSView? = view
        while let view = currentView {
            if view is NSTextField || view is NSTextView {
                return true
            }
            currentView = view.superview
        }

        return false
    }

    @MainActor
    static func shouldClearEditingFocus(firstResponder: NSResponder?, clickedView: NSView?) -> Bool {
        guard firstResponder is NSTextView else { return false }
        guard let clickedView else { return true }

        return !isTextInputView(clickedView)
    }
}

struct GlobalShortcutFocusPolicy {
    static func shouldHandleGlobalShortcut(firstResponder: NSResponder?) -> Bool {
        !(firstResponder is NSTextView || firstResponder is NSTextField)
    }
}

struct CursorResetPolicy {
    @MainActor
    static func shouldUseArrowCursor(currentCursor: NSCursor, hitView: NSView?) -> Bool {
        guard currentCursor === NSCursor.iBeam else { return false }
        guard let hitView else { return true }
        return !NumericControlFocusPolicy.isTextInputView(hitView)
    }
}

/// Compact compare geometry (A2 §8): a 21 pt ruler with a 1 pt bottom
/// border, then full-width lanes of one fixed height, each carrying a 21 pt
/// info strip at its top and a 1 pt divider at its bottom. Lanes never
/// resize: more than fit the window scroll, fewer leave the well empty below.
enum CompareLaneLayout {
    /// The ruler, above its bottom border.
    /// 21 pt: the 19 pt major notches and a 2 pt margin above them, where
    /// the labels' tops align (was 26 until the labels moved down to the
    /// notch tops).
    static let rulerHeight: CGFloat = 21
    /// The ruler's bottom border, and each lane's bottom divider.
    static let dividerHeight: CGFloat = 1
    /// The ruler's bottom edge, below its border: where the lanes start and
    /// the playhead grabber's tip sits.
    static let seatBottom: CGFloat = rulerHeight + dividerHeight
    /// The info strip overlaid at the top of each lane.
    static let stripHeight: CGFloat = 21
    /// Clearance between the strip's band and the waveform, and below the
    /// waveform.
    static let waveformVerticalInset: CGFloat = 5
    /// One lane plus its divider. Fixed (milestone 4 review): the height five
    /// versions shared in a 986 pt window with the artwork shown.
    static let laneStep: CGFloat = 96
    /// The drawn lane, without its divider.
    static let laneHeight: CGFloat = laneStep - dividerHeight

    /// Every lane stacked, dividers included.
    static func contentHeight(laneCount: Int) -> CGFloat {
        laneStep * CGFloat(max(laneCount, 0))
    }

    /// The lane strip's frame, and its band: the strip and the clearance
    /// under it (milestone 4 review), so its contents sit centred below the
    /// divider above the lane.
    static let stripFrameHeight: CGFloat = stripHeight + waveformVerticalInset

    /// The waveform's band in a lane of `laneHeight`: the space under the
    /// strip's band, inset top and bottom alike, so the gap above the
    /// waveform matches the gap below it.
    static func waveformBand(laneHeight: CGFloat = laneHeight) -> (minY: CGFloat, height: CGFloat) {
        let top = min(stripFrameHeight, laneHeight)
        let below = laneHeight - top
        let inset = min(waveformVerticalInset, below / 2)
        return (top + inset, below - inset * 2)
    }
}

// MARK: - Compare info bar

/// The compare info bar (A2 compare info-bar variant §2): 32 pt between
/// the control bar's divider and the ruler, on the well with no line to the
/// ruler. The version count on the left, the elapsed time centred in the
/// window, Done on the right.
///
/// The bar's own body reads nothing from the controller. The count and the
/// time are leaves: the count re-renders when the session changes, the time
/// (`ControlBarElapsedDigits`) once per displayed second.
struct CompareInfoBar: View {
    let controller: PlaybackController
    let done: () -> Void

    var body: some View {
        CompareInfoBarRow {
            CompareVersionCount(controller: controller)
            CompareInfoBarTime(controller: controller)
            Button("Done", action: done)
                .buttonStyle(CompareDoneButtonStyle())
                .help("Back to Playlist")
                .accessibilityLabel("Back to Playlist")
        }
        .padding(.horizontal, CompareInfoBarMetrics.edgeInset)
        .frame(height: CompareInfoBarMetrics.height)
        .frame(maxWidth: .infinity)
    }
}

enum CompareInfoBarMetrics {
    static let height: CGFloat = 32
    static let edgeInset: CGFloat = 10
}

enum CompareInfoBarText {
    /// `3 versions` or `1 version` after removing the other versions.
    /// Unchanged in Blind Listening Mode: the count reveals nothing.
    static func versionCount(_ count: Int) -> String {
        count == 1 ? "1 version" : "\(count) versions"
    }
}

/// The version count: one style, 12 pt medium secondary, tail-truncated if it
/// ever meets the time.
private struct CompareVersionCount: View {
    let controller: PlaybackController

    var body: some View {
        Text(CompareInfoBarText.versionCount(controller.displayedTrackRowCount))
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
    }
}

/// The info bar's three columns: the centre at its natural width, centred
/// in the bar whatever the sides hold; the sides each get the equal width
/// left beside it, the first leading-aligned and the last trailing-aligned.
/// Expects three subviews.
struct CompareInfoBarRow: Layout {
    static let columnSpacing: CGFloat = 8

    /// The width each side column may take beside a centre of `centerWidth`.
    static func sideWidth(barWidth: CGFloat, centerWidth: CGFloat) -> CGFloat {
        max((barWidth - centerWidth) / 2 - columnSpacing, 0)
    }

    static func centerWidth(barWidth: CGFloat, sideWidth: CGFloat) -> CGFloat {
        max(barWidth - 2 * (sideWidth + columnSpacing), 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(
            width: proposal.width ?? sizes[1].width + 2 * (max(sizes[0].width, sizes[2].width) + Self.columnSpacing),
            height: proposal.height ?? sizes.map(\.height).max() ?? 0
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let sideWidth = max(subviews[0].sizeThatFits(.unspecified).width, subviews[2].sizeThatFits(.unspecified).width)
        let centerProposal = ProposedViewSize(
            width: Self.centerWidth(barWidth: bounds.width, sideWidth: sideWidth), height: bounds.height
        )
        let center = subviews[1].sizeThatFits(centerProposal)
        let side = ProposedViewSize(
            width: Self.sideWidth(barWidth: bounds.width, centerWidth: center.width),
            height: bounds.height
        )
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: side)
        subviews[1].place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: centerProposal)
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: side)
    }
}

/// Done (§2.3): a rectangular button, not a pill. 22 pt tall, 5 pt radius,
/// 12 pt horizontal padding, 12 pt semibold white on the primary fill (the
/// light primary in light appearance), with a faint top highlight and a
/// small drop shadow, the canvas's values. Built by hand because
/// `.borderedProminent` follows the system accent and sizes differently.
///
/// Pressed, it sinks into the bar as Play does (`CircleTransportButtonStyle`):
/// a dark inner shadow falls across the top of the face, the rim inverts
/// (dark top edge), the drop shadow goes, the label drops half a point, and
/// the face darkens.
struct CompareDoneButtonStyle: ButtonStyle {
    static let height: CGFloat = 22
    static let cornerRadius: CGFloat = 5
    static let horizontalPadding: CGFloat = 12
    /// Play's pressed inner shadow, scaled from its 56 pt face to 22 pt.
    static let pressedInnerShadowRadius: CGFloat = 1.5
    static let pressedInnerShadowY: CGFloat = 1
    static let pressedLabelOffset: CGFloat = 0.5

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        return configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .offset(y: pressed ? Self.pressedLabelOffset : 0)
            .padding(.horizontal, Self.horizontalPadding)
            .frame(height: Self.height)
            .background {
                shape
                    .fill(face(pressed: pressed))
                    // Canvas: inset 0 0.5px 0 rgba(255,255,255,0.3). Pressed,
                    // the lit top edge becomes a shadowed one.
                    .overlay {
                        shape.strokeBorder(
                            LinearGradient(
                                stops: [
                                    .init(color: pressed ? .black.opacity(0.3) : .white.opacity(0.3), location: 0),
                                    .init(color: .clear, location: 0.12)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.5
                        )
                    }
                    // Canvas: 0 0.5px 1.5px rgba(0,0,0,0.5); lighter on the
                    // pale light-appearance well. Gone while pressed: the
                    // button sits in the bar instead of on it.
                    .shadow(color: .black.opacity(pressed ? 0 : (colorScheme == .dark ? 0.5 : 0.25)),
                            radius: 0.75, y: 0.5)
            }
            .brightness(pressed ? -0.10 : 0)
            .animation(.easeOut(duration: 0.12), value: pressed)
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.5)
    }

    /// The primary fill, with Play's dark inner shadow from the top while
    /// pressed (its opacities: 0.80 light, 0.55 dark).
    private func face(pressed: Bool) -> AnyShapeStyle {
        guard pressed else { return AnyShapeStyle(Theme.primary) }
        return AnyShapeStyle(Theme.primary.shadow(.inner(
            color: .black.opacity(colorScheme == .dark ? 0.55 : 0.80),
            radius: Self.pressedInnerShadowRadius,
            y: Self.pressedInnerShadowY
        )))
    }
}

/// The ruler's notches and labels (A2 §8, v2.9.0's arrangement at 21 pt):
/// notches hang from the bottom edge, and each label sits 4 pt right of its
/// major notch (`TimelineHeaderLabelLayout.leading`) with its digits' tops
/// level with the notch's top. The playhead grabber overlaps the labels; that
/// is accepted (it replaced the info-bar variant's §3 rule, which kept them
/// clear of it on a 26 pt ruler).
enum TimelineRulerMetrics {
    /// v2.9.0's notch heights.
    static let majorTickHeight: CGFloat = 19
    static let minorTickHeight: CGFloat = 8
    static let labelFontSize: CGFloat = 10
    /// The label's line: its frame height, tighter than the type's natural
    /// line height, as on the canvas (10 pt type on a 10 pt line).
    static let labelHeight: CGFloat = 10
    static var labelFont: Font { .system(size: labelFontSize).monospacedDigit() }

    /// Where a major notch's top, and so its label's digits' tops, sit.
    static var majorTickTop: CGFloat { CompareLaneLayout.rulerHeight - majorTickHeight }

    /// The label line's top inset, chosen so the digits' tops (the font's
    /// cap height) land on `majorTickTop` (about 0.5 pt).
    static let labelTopInset: CGFloat = majorTickTop - labelGlyphBand(topInset: 0).lowerBound

    /// The glyph band of a label, in ruler coordinates: the font's natural
    /// line centred on the `labelHeight` line, from the cap height down to
    /// the baseline (the labels are digits and colons: no descenders).
    static func labelGlyphBand(
        topInset: CGFloat = labelTopInset,
        font: NSFont = .systemFont(ofSize: labelFontSize)
    ) -> ClosedRange<CGFloat> {
        let naturalLine = font.ascender - font.descender + font.leading
        let baseline = topInset + (labelHeight - naturalLine) / 2 + font.ascender
        return (baseline - font.capHeight)...baseline
    }

    /// A 1 pt notch at `x`, hanging from the ruler's bottom edge.
    static func tickFrame(x: CGFloat, height: CGFloat, rulerHeight: CGFloat = CompareLaneLayout.rulerHeight) -> CGRect {
        CGRect(x: x, y: rulerHeight - height, width: 1, height: height)
    }

    /// Where a major notch's label starts.
    static func labelOrigin(tickX: CGFloat, rulerWidth: CGFloat) -> CGPoint? {
        let layout = TimelineHeaderLabelLayout.leading(tickX: Double(tickX), rulerWidth: Double(rulerWidth))
        return layout.isVisible ? CGPoint(x: layout.x, y: labelTopInset) : nil
    }
}

/// v2.9.0's playhead: a 2 pt line from the ruler's bottom edge down through
/// the lanes, and a 14 × 16 pt grabber whose tip sits on that edge. Frames are
/// relative to the carrier layer, whose x is the playhead position.
enum PlayheadGeometry {
    static let handleWidth: CGFloat = 14
    static let handleHeight: CGFloat = 16
    static let lineWidth: CGFloat = 2

    /// The line, in the lanes' scroll content: from its top (the ruler's
    /// bottom edge) down through every lane.
    static func lineFrame(lineHeight: CGFloat) -> CGRect {
        CGRect(x: -lineWidth / 2, y: 0, width: lineWidth, height: max(lineHeight, 0))
    }

    /// The grabber art's frame, padded by `padding` on every side for its
    /// shadow; the unpadded art ends exactly at `seatBottom`.
    static func grabberFrame(seatBottom: CGFloat, padding: CGFloat) -> CGRect {
        CGRect(
            x: -handleWidth / 2 - padding,
            y: seatBottom - handleHeight - padding,
            width: handleWidth + padding * 2,
            height: handleHeight + padding * 2
        )
    }
}

/// Where the playhead line crosses a lane strip it draws over the strip's
/// text, with a keyline on each side in the strip's own colour (canvas
/// "Over · Outline"): it cuts a clean gap through the glyphs instead of
/// touching them. Over the waveform the line runs plain.
enum PlayheadKeyline {
    /// Each keyline's width either side of the 2 pt line.
    static let inset: CGFloat = 1.5
    /// The line and both keylines.
    static var width: CGFloat { PlayheadGeometry.lineWidth + inset * 2 }

    /// One backing per lane strip in the line's coordinates (x centred on
    /// the line; y from the lanes' top, one lane step apart), as tall as the
    /// strip's frame.
    static func frames(laneCount: Int) -> [CGRect] {
        (0..<max(laneCount, 0)).map { index in
            CGRect(
                x: -width / 2,
                y: CGFloat(index) * CompareLaneLayout.laneStep,
                width: width,
                height: CompareLaneLayout.stripFrameHeight
            )
        }
    }
}

/// What a keyline repeats of the surface under its strip: the active lane's
/// fill and the band's state. Static per lane; it changes on a lane switch,
/// a hover or a reorder, never per frame.
struct PlayheadStripBacking: Equatable {
    var isActive: Bool
    var isHovered: Bool
}

/// The loop's edges: a rod the playhead line's width at each end, centred on
/// the loop's time and snapped to whole points as the parked playhead is,
/// so a playhead at either end covers the rod exactly.
enum LoopEdgeGeometry {
    static let rodWidth: CGFloat = PlayheadGeometry.lineWidth

    /// An edge's x, on the parked playhead's whole-point grid.
    static func edgeX(_ x: CGFloat) -> CGFloat { x.rounded() }

    /// The rod's frame along x for an edge at `x`.
    static func rodSpan(atX x: CGFloat) -> ClosedRange<CGFloat> {
        let centre = edgeX(x)
        return (centre - rodWidth / 2)...(centre + rodWidth / 2)
    }
}

/// The playhead line draws over everything in the lanes (the strips, the
/// loop edges and their resize handles), so a click on it is its own.
enum TimelinePlayheadHitPolicy {
    /// Either side of the line: the lanes' playhead hit width (12 pt).
    static let halfWidth: CGFloat = 6

    /// Whether a click at `point` (lane column coordinates) lands on the
    /// line at `playheadX`, in any of `laneCount` lanes.
    static func claims(_ point: CGPoint, laneCount: Int, playheadX: CGFloat) -> Bool {
        point.y >= 0
            && point.y < CompareLaneLayout.contentHeight(laneCount: laneCount)
            && abs(point.x - playheadX) <= halfWidth
    }
}

enum TimelineLaneDragMode: Equatable {
    case playhead
    case loopSelection
}

struct TimelineLaneGesturePolicy {
    static func dragMode(startX: CGFloat, playheadX: CGFloat, playheadHitWidth: CGFloat) -> TimelineLaneDragMode {
        abs(startX - playheadX) <= playheadHitWidth / 2 ? .playhead : .loopSelection
    }
}

enum TrackDropHighlight: Equatable {
    case normal
    case dropTarget

    static func empty(isTargeted: Bool) -> TrackDropHighlight {
        isTargeted ? .dropTarget : .normal
    }
}

enum TrackReorderDrag {
    /// Private marker type identifying an in-app track reorder drag. Must be a
    /// type no external drag can carry: Finder file drags include a plain-text
    /// flavor (the path), so a system text type here would make the reorder-only
    /// drop target claim — and swallow — genuine file drops over the track list.
    /// Declared as an exported type in Takes-Info.plist.
    static let contentType = UTType(exportedAs: "com.nigelwarren.takes.track-reorder")
}

enum TrackRowDropTarget {
    static let acceptedContentTypeIdentifiers = [
        TrackReorderDrag.contentType.identifier,
        UTType.fileURL.identifier
    ]
}

enum TrackRowDropKind: Equatable {
    case file
    case reorder

    static func kind(hasFileURLs: Bool, hasReorderItems: Bool) -> TrackRowDropKind? {
        // Reorder wins when both are present: an in-app reorder drag also
        // carries the track's file URL so it can be dragged out of the window.
        if hasReorderItems {
            return .reorder
        }
        if hasFileURLs {
            return .file
        }
        return nil
    }
}

enum TrackReorderInsertionPlacement: Equatable {
    case before
    case after

    static func location(y: CGFloat, rowHeight: CGFloat) -> TrackReorderInsertionPlacement {
        y <= rowHeight / 2 ? .before : .after
    }
}

/// Pure geometry for the custom reorder drag: mapping the pointer to a target
/// slot, deciding how far each row shifts to open the gap, and resolving the
/// final `reorderTrack(before:)` destination once the drag lands.
enum TrackReorderGeometry {
    /// The slot (0..<count) the pointer hovers, given its Y within the list
    /// content and a fixed per-row step.
    static func slot(forContentY y: CGFloat, rowStep: CGFloat, count: Int) -> Int {
        guard count > 0, rowStep > 0 else { return 0 }
        let raw = Int((y / rowStep).rounded(.down))
        return min(max(raw, 0), count - 1)
    }

    /// Vertical offset (points) for the row at `index` so a gap opens at
    /// `targetIndex` while the row at `sourceIndex` is lifted out of the flow.
    static func rowOffset(index: Int, sourceIndex: Int, targetIndex: Int, rowStep: CGFloat) -> CGFloat {
        guard index != sourceIndex else { return 0 }
        if sourceIndex < targetIndex, index > sourceIndex, index <= targetIndex {
            return -rowStep
        }
        if sourceIndex > targetIndex, index < sourceIndex, index >= targetIndex {
            return rowStep
        }
        return 0
    }

    /// Where a landed drag should place the moved row.
    enum Destination: Equatable {
        /// No change: the row is dropped on its own slot.
        case noChange
        /// Insert before the original row at this index.
        case before(Int)
        /// Append to the end of the list.
        case append
    }

    /// Resolves the final placement for `reorderTrack(before:)` from the source
    /// and target slots.
    static func destination(sourceIndex: Int, targetIndex: Int, count: Int) -> Destination {
        guard targetIndex != sourceIndex else { return .noChange }
        if targetIndex > sourceIndex {
            let after = targetIndex + 1
            return after < count ? .before(after) : .append
        }
        return .before(targetIndex)
    }
}

/// The single drop target spanning the row list, handling both drag kinds that
/// can land there. A track reorder opens the gap as the dragged row moves and
/// commits the move on drop — committing nothing until then. An external file
/// drag appends the files, same as the window-wide import target — it must be
/// handled here too because SwiftUI routes a drop to the innermost target under
/// the pointer without falling through, so the list would otherwise be a dead
/// zone for file drops. Leaving the list closes the gap, and a successful
/// drop hands the lifted row to the landing animation.
private struct TrackListDropDelegate: DropDelegate {
    var controller: PlaybackController
    let rowStep: CGFloat
    @Binding var draggingID: SessionTrack.ID?
    @Binding var targetIndex: Int?
    @Binding var preparedSlot: Int?
    @Binding var gapGeneration: Int
    @Binding var revealingID: SessionTrack.ID?
    @Binding var isImportTargeted: Bool
    let isComparisonActive: () -> Bool
    let loadDroppedURLs: ([NSItemProvider]) -> Bool
    let reorderVersion: (UUID, UUID?) -> Bool
    let landingPreview: () -> LaneDragPreview?
    let revealLanding: (LaneDragPreview, NSRect, NSView) -> Void

    var isReordering: Bool { isComparisonActive() && draggingID != nil }

    /// A reorder carries the file URL too (for dragging out of the window), so
    /// the marker type decides the kind, not the presence of a file URL.
    private func dropKind(_ info: DropInfo) -> TrackRowDropKind? {
        guard isComparisonActive(),
              !info.hasItemsConforming(to: [PlaylistItemDrag.type.identifier]) else { return nil }
        return TrackRowDropKind.kind(
            hasFileURLs: info.hasItemsConforming(to: [UTType.fileURL.identifier]),
            hasReorderItems: info.hasItemsConforming(to: [TrackReorderDrag.contentType.identifier])
        )
    }

    func validateDrop(info: DropInfo) -> Bool {
        dropKind(info) != nil
    }

    func dropEntered(info: DropInfo) {
        switch dropKind(info) {
        case .reorder:
            updateGap(at: info.location)
        case .file:
            isImportTargeted = true
        case nil:
            break
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        switch dropKind(info) {
        case .reorder:
            updateGap(at: info.location)
            return DropProposal(operation: .move)
        case .file:
            return DropProposal(operation: .copy)
        case nil:
            return DropProposal(operation: .cancel)
        }
    }

    func dropExited(info: DropInfo) {
        isImportTargeted = false
        closeGap()
    }

    func closeGap() {
        // The drag left the list (e.g. headed out of the window): close the gap so
        // the rows return to rest, but keep the row hidden so re-entering resumes
        // the reorder. The drag source's `endedAt` restores it if the drop lands
        // elsewhere.
        guard preparedSlot == nil, targetIndex != nil else { return }
        gapGeneration += 1
        targetIndex = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        isImportTargeted = false
        guard !isReordering, dropKind(info) == .file else { return false }
        return loadDroppedURLs(info.itemProviders(for: [UTType.fileURL.identifier]))
    }

    func prepareReorder(at location: CGPoint) -> Bool {
        guard let move = reorderDestination(at: location), move.destination != .noChange else { return false }
        preparedSlot = move.slot
        targetIndex = move.slot
        return true
    }

    func performReorder(at location: CGPoint, animatesLanding: Bool) -> Int? {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        return withTransaction(transaction) { commitReorder(at: location, animatesLanding: animatesLanding) }
    }

    private func commitReorder(at location: CGPoint, animatesLanding: Bool) -> Int? {
        defer {
            preparedSlot = nil
            targetIndex = nil
        }
        let tracks = controller.session.tracks
        guard let draggingID, let move = reorderDestination(at: location) else { return nil }
        // The gap is open at the target. Commit without a second row move.
        switch move.destination {
        case .noChange:
            // Decline the drop so the preview returns to its source.
            return nil
        case .append:
            guard reorderVersion(draggingID, nil) else { return nil }
        case .before(let destinationIndex):
            guard reorderVersion(draggingID, tracks[destinationIndex].id) else { return nil }
        }

        revealingID = animatesLanding ? draggingID : nil
        self.draggingID = nil
        return move.slot
    }

    private func reorderDestination(at location: CGPoint)
        -> (slot: Int, destination: TrackReorderGeometry.Destination)? {
        let tracks = controller.session.tracks
        guard isComparisonActive(), let draggingID,
              let sourceIndex = tracks.firstIndex(where: { $0.id == draggingID }) else { return nil }
        let slot = preparedSlot ?? targetSlot(at: location.y)
        return (slot, TrackReorderGeometry.destination(sourceIndex: sourceIndex, targetIndex: slot, count: tracks.count))
    }

    private func targetSlot(at y: CGFloat) -> Int {
        TrackReorderGeometry.slot(forContentY: y, rowStep: rowStep, count: controller.session.tracks.count)
    }

    func updateGap(at location: CGPoint) {
        guard isReordering, preparedSlot == nil else { return }
        let slot = targetSlot(at: location.y)
        if targetIndex != slot {
            gapGeneration += 1
            targetIndex = slot
        }
    }
}

/// The lane's context menu (A2 milestone 4), acting on the clicked lane
/// rather than the active one.
struct LaneStripMenuActions {
    var isBlind: Bool
    var hasOffset: Bool
    /// The version's file can't be found: Locate File… replaces nothing, it
    /// is added, and Reveal in Finder turns off.
    var isMissing = false
    /// The lane's version is rejected: the menu reads Clear Rejection.
    var isRejected = false
    var remove: () -> Void
    var revealInFinder: () -> Void
    var resetOffset: () -> Void
    var locate: () -> Void = {}
    /// Reject / Clear Rejection for the right-clicked lane (culling §5.2).
    var toggleRejection: () -> Void = {}

    var rejectionTitle: String { PlaylistRejectionCommand.title(clears: isRejected) }

    /// Reveal in Finder would show the file's name, so blind listening turns
    /// it off; a missing file has nothing to reveal.
    var canRevealInFinder: Bool { !isBlind && !isMissing }
}

/// AppKit-backed drag source for a lane. SwiftUI's `onDrag` can't express a
/// move-inside / copy-outside operation, so the lane's drag is run here as an
/// `NSDraggingSession`: **move** (reorder) within the app, **copy** the audio file
/// out to Finder / other apps / another Takes window, and **cancel** on the menu
/// bar or any non-target. A plain click (no drag) selects the lane.
///
/// Covers the whole lane strip behind its contents; the offset field above it
/// takes its own clicks, and the playhead line and loop edges, drawn over the
/// strip, take theirs where they cross it.
struct TrackRowDragSource: NSViewRepresentable {
    let fileURL: URL
    let trackID: SessionTrack.ID
    let toolTip: String?
    let onSelect: () -> Void
    let onDragBegan: (LaneDragPreview?) -> Void
    let onDragEnded: (NSView, NSPoint, NSDragOperation) -> Void
    let makeDragImage: (NSView) -> NSImage?

    func makeNSView(context: Context) -> DragSourceNSView {
        DragSourceNSView()
    }

    func updateNSView(_ nsView: DragSourceNSView, context: Context) {
        nsView.fileURL = fileURL
        nsView.trackID = trackID
        nsView.stripToolTip = toolTip
        nsView.onSelect = onSelect
        nsView.onDragBegan = onDragBegan
        nsView.onDragEnded = onDragEnded
        nsView.makeDragImage = makeDragImage
    }
}

struct LaneDragPreview {
    static let fileIconSide: CGFloat = 64
    static let laneComponentKey = NSDraggingItem.ImageComponentKey("lanePreview")

    let image: NSImage
    private let sourceFrame: NSRect
    private let originOffset: NSPoint
    private let icon: NSRect
    private let laneComponent: NSDraggingImageComponent

    init(image: NSImage, grab: NSPoint, sourceBounds: NSRect) {
        self.image = image
        // The drag source starts at the lane's top-left. AppKit measures y from the bottom.
        let sourceFrame = NSRect(
            x: sourceBounds.minX,
            y: sourceBounds.maxY - image.size.height,
            width: image.size.width, height: image.size.height
        )
        self.sourceFrame = sourceFrame
        originOffset = NSPoint(x: sourceFrame.minX - grab.x, y: sourceFrame.minY - grab.y)
        // Keep Finder's square near the grab point within the lane snapshot.
        let side = min(Self.fileIconSide, image.size.width, image.size.height)
        let icon = NSRect(
            x: min(max(-originOffset.x - side / 2, 0), image.size.width - side),
            y: min(max(-originOffset.y - side / 2, 0), image.size.height - side),
            width: side, height: side
        )
        self.icon = icon
        // Finder uses the square item frame. A single custom component draws the lane.
        let laneComponent = NSDraggingImageComponent(key: Self.laneComponentKey)
        laneComponent.frame = NSRect(x: -icon.minX, y: -icon.minY, width: image.size.width, height: image.size.height)
        laneComponent.contents = image
        self.laneComponent = laneComponent
    }

    func frame(at pointer: NSPoint) -> NSRect {
        NSRect(
            x: pointer.x + originOffset.x, y: pointer.y + originOffset.y,
            width: image.size.width, height: image.size.height
        )
    }

    func configure(_ item: NSDraggingItem, at pointer: NSPoint) {
        place(item, atLaneOrigin: frame(at: pointer).origin)
        item.imageComponentsProvider = { [laneComponent] in [laneComponent] }
    }

    func place(_ item: NSDraggingItem, atLaneOrigin origin: NSPoint) {
        item.draggingFrame = icon.offsetBy(dx: origin.x, dy: origin.y)
    }

    /// The slot is measured from the top of the list; the AppKit anchor measures from the bottom.
    func landingFrame(for slot: Int, rowStep: CGFloat, in bounds: NSRect) -> NSRect {
        NSRect(x: bounds.minX, y: bounds.maxY - CGFloat(slot) * rowStep - image.size.height,
               width: image.size.width, height: image.size.height)
    }

    @MainActor
    func returnFrames(from screenPoint: NSPoint, source: NSView)
        -> (host: NSView, start: NSRect, destination: NSRect, offscreen: Bool)? {
        guard let window = source.window, let host = window.contentView else { return nil }
        let start = host.convert(window.convertFromScreen(frame(at: screenPoint)), from: nil)
        let lane = host.convert(sourceFrame, from: source)
        let clip = source.enclosingScrollView?.contentView
        let viewport = clip.map { host.convert($0.bounds, from: $0) } ?? host.bounds
        let destination = RowDragReturn.destination(row: lane, image: lane, viewport: viewport)
        return (host, start, destination.frame, destination.offscreen)
    }
}

/// Receive contextual clicks across the lane. Other events pass through to
/// the strip and timeline gesture layers.
private struct LaneContextMenu: NSViewRepresentable {
    let actions: LaneStripMenuActions

    func makeNSView(context: Context) -> MenuView { MenuView() }

    func updateNSView(_ nsView: MenuView, context: Context) {
        nsView.actions = actions
    }

    final class MenuView: NSView {
        var actions: LaneStripMenuActions?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            switch event.type {
            case .rightMouseDown:
                return super.hitTest(point)
            case .leftMouseDown where event.modifierFlags.contains(.control):
                return super.hitTest(point)
            default:
                return nil
            }
        }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control), let menu = menu(for: event) {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard let actions else { return nil }
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.addItem(ClosureMenuItem(
                actions.rejectionTitle, keyEquivalent: PlaylistRejectionCommand.key,
                modifiers: PlaylistRejectionCommand.appKitModifiers, handler: actions.toggleRejection
            ))
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Remove Version", keyEquivalent: .delete, handler: actions.remove))
            menu.addItem(.separator())
            if actions.isMissing {
                menu.addItem(ClosureMenuItem("Locate File…", handler: actions.locate))
            }
            menu.addItem(ClosureMenuItem(
                "Reveal in Finder", enabled: actions.canRevealInFinder,
                keyEquivalent: "r", modifiers: [.command, .shift], handler: actions.revealInFinder
            ))
            menu.addItem(ClosureMenuItem("Reset Offset", enabled: actions.hasOffset, handler: actions.resetOffset))
            return menu
        }
    }
}

final class DragSourceNSView: NSView, NSDraggingSource, NSViewToolTipOwner {
    var fileURL: URL?
    var trackID: SessionTrack.ID?
    var onSelect: (() -> Void)?
    var onDragBegan: ((LaneDragPreview?) -> Void)?
    var onDragEnded: ((NSView, NSPoint, NSDragOperation) -> Void)?
    var makeDragImage: ((NSView) -> NSImage?)?

    private var mouseDownEvent: NSEvent?
    private var isDragging = false
    private static let dragThreshold: CGFloat = 6

    /// The strip's title-and-details tooltip. AppKit shows a view's tooltip
    /// anywhere in its rect, even under views stacked above it, so the
    /// strip answers only where it is the hit view: never over the offset
    /// field, which sits above this view.
    var stripToolTip: String? {
        didSet {
            guard stripToolTip != oldValue else { return }
            updateToolTipRect()
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateToolTipRect()
    }

    private func updateToolTipRect() {
        removeAllToolTips()
        if stripToolTip != nil { addToolTip(bounds, owner: self, userData: nil) }
    }

    @objc func view(
        _ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?
    ) -> String {
        guard let stripToolTip, let root = window?.contentView else { return "" }
        let inWindow = convert(point, to: nil)
        let rootPoint = root.superview?.convert(inWindow, from: nil) ?? inWindow
        return root.hitTest(rootPoint) === self ? stripToolTip : ""
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isDragging, let mouseDownEvent else { return }
        let grab = convert(mouseDownEvent.locationInWindow, from: nil)
        let point = convert(event.locationInWindow, from: nil)
        guard abs(point.x - grab.x) > Self.dragThreshold || abs(point.y - grab.y) > Self.dragThreshold else {
            return
        }
        isDragging = true
        // Keep the grab point from before the drag threshold moved the cursor.
        beginDrag(with: mouseDownEvent, grab: grab)
    }

    override func mouseUp(with event: NSEvent) {
        if !isDragging { onSelect?() }
        mouseDownEvent = nil
    }

    private func beginDrag(with event: NSEvent, grab: NSPoint) {
        guard let fileURL, let trackID else { return }

        let pasteboardItem = NSPasteboardItem()
        // File URL so external targets (Finder, other apps) receive the audio file.
        pasteboardItem.setData(fileURL.dataRepresentation, forType: .fileURL)
        // Own reorder marker type so the in-window drop target recognizes it.
        pasteboardItem.setString(
            trackID.uuidString,
            forType: NSPasteboard.PasteboardType(TrackReorderDrag.contentType.identifier)
        )

        let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
        let preview: LaneDragPreview?
        if let image = makeDragImage?(self) {
            let lanePreview = LaneDragPreview(image: image, grab: grab, sourceBounds: bounds)
            lanePreview.configure(draggingItem, at: grab)
            preview = lanePreview
        } else {
            let side = LaneDragPreview.fileIconSide
            let icon = NSRect(x: grab.x - side / 2, y: grab.y - side / 2, width: side, height: side)
            draggingItem.setDraggingFrame(icon, contents: nil)
            preview = nil
        }

        // Keep the source image fixed throughout the drag. Replacing it during motion can trigger a cross-fade.
        onDragBegan?(preview)
        let session = beginDraggingSession(with: [draggingItem], event: event, source: self)
        // The window owns the cancel return and reveals the lane at arrival.
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        switch context {
        case .withinApplication:
            return .move
        case .outsideApplication:
            return .copy
        @unknown default:
            return .copy
        }
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        onDragEnded?(self, screenPoint, operation)
        mouseDownEvent = nil
    }
}

enum ImportActionMenuItem: CaseIterable {
    case open
    case streamingURL
    case finderSelection
    case musicSelection

    static let dropdownItems: [ImportActionMenuItem] = [
        .streamingURL,
        .finderSelection,
        .musicSelection
    ]

    var title: String {
        switch self {
        case .open:
            "Open..."
        case .streamingURL:
            "Open Streaming URL..."
        case .finderSelection:
            "Quick Open from Finder"
        case .musicSelection:
            "Quick Open from Apple Music"
        }
    }
}

@MainActor
final class OpenFileCommandState: ObservableObject {
    @Published var isImportingTracks = false
    @Published var isPromptingForStreamingURL = false
    @Published var streamingURLText = ""
    @Published var streamingURLStatus: StreamingURLPromptStatus = .idle

    private var streamingURLTask: Task<Void, Never>?
    private var streamingURLTaskID: UUID?

    var captureDestination: () -> PlaylistImportDestination = { .playlist }
    private(set) var importDestination: PlaylistImportDestination = .playlist
    private(set) var streamingDestination: PlaylistImportDestination = .playlist

    private let loadStreamingURLAction: @MainActor (String, OpenFileCommandState) -> Void
    private let loadAppleMusicSelection: @MainActor () -> Void
    private let loadFinderSelection: @MainActor () -> Void
    private let showActiveTrackInFinderAction: @MainActor () -> Void
    private let removeActiveTrackAction: @MainActor () -> Void
    private let clearAllTracksAction: @MainActor () -> Void

    init(
        loadStreamingURL: @escaping @MainActor (String, OpenFileCommandState) -> Void = { _, _ in },
        loadAppleMusicSelection: @escaping @MainActor () -> Void = {},
        loadFinderSelection: @escaping @MainActor () -> Void = {},
        showActiveTrackInFinder: @escaping @MainActor () -> Void = {},
        removeActiveTrack: @escaping @MainActor () -> Void = {},
        clearAllTracks: @escaping @MainActor () -> Void = {}
    ) {
        self.loadStreamingURLAction = loadStreamingURL
        self.loadAppleMusicSelection = loadAppleMusicSelection
        self.loadFinderSelection = loadFinderSelection
        self.showActiveTrackInFinderAction = showActiveTrackInFinder
        self.removeActiveTrackAction = removeActiveTrack
        self.clearAllTracksAction = clearAllTracks
    }

    func presentOpenDialog() {
        importDestination = captureDestination()
        isImportingTracks = true
    }

    func dismissOpenDialog() {
        isImportingTracks = false
    }

    func presentStreamingURLPrompt() {
        streamingDestination = captureDestination()
        cancelStreamingURLTask()
        streamingURLText = ""
        streamingURLStatus = .idle
        isPromptingForStreamingURL = true
    }

    func openStreamingURL(_ urlString: String) {
        streamingDestination = captureDestination()
        guard !streamingURLStatus.isWorking else { return }
        streamingURLText = urlString
        streamingURLStatus = .idle
        isPromptingForStreamingURL = true
        submitStreamingURL()
    }

    func dismissStreamingURLPrompt() {
        cancelStreamingURLTask()
        isPromptingForStreamingURL = false
        streamingURLText = ""
        streamingURLStatus = .idle
    }

    func registerStreamingURLTask(_ task: Task<Void, Never>, id: UUID) {
        streamingURLTask = task
        streamingURLTaskID = id
    }

    func isCurrentStreamingURLTask(_ id: UUID) -> Bool {
        streamingURLTaskID == id
    }

    func updateStreamingURLStatus(_ status: StreamingURLPromptStatus, id: UUID) {
        guard streamingURLTaskID == id else { return }
        streamingURLStatus = status
    }

    func finishStreamingURLTask(id: UUID) {
        guard streamingURLTaskID == id else { return }
        streamingURLTask = nil
        streamingURLTaskID = nil
    }

    private func cancelStreamingURLTask() {
        streamingURLTask?.cancel()
        streamingURLTask = nil
        streamingURLTaskID = nil
    }

    func submitStreamingURL() {
        guard !streamingURLStatus.isWorking else { return }
        let urlString = streamingURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !urlString.isEmpty else { return }
        streamingURLStatus = .readingMetadata("streaming")
        loadStreamingURLAction(urlString, self)
    }

    func openAppleMusicSelection() {
        loadAppleMusicSelection()
    }

    func openFinderSelection() {
        loadFinderSelection()
    }

    func showActiveTrackInFinder() {
        showActiveTrackInFinderAction()
    }

    func removeActiveTrack() {
        removeActiveTrackAction()
    }

    func clearAllTracks() {
        clearAllTracksAction()
    }
}

struct MainWindowCommandState {
    let resetWindowSizing: @MainActor () -> Void
    let visibility: WorkspaceVisibility
    let toggleVisibility: @MainActor (WorkspaceVisibility.Region) -> Void
}

private struct OpenFileCommandStateKey: FocusedValueKey {
    typealias Value = OpenFileCommandState
}

private struct MainWindowCommandStateKey: FocusedValueKey {
    typealias Value = MainWindowCommandState
}

private struct CanClearTracksKey: FocusedValueKey {
    typealias Value = Bool
}

private struct CanRemoveActiveTrackKey: FocusedValueKey {
    typealias Value = Bool
}

private struct CanUseGlobalMenuShortcutsKey: FocusedValueKey {
    typealias Value = Bool
}

private struct CanShowActiveTrackInFinderKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var openFileCommandState: OpenFileCommandState? {
        get { self[OpenFileCommandStateKey.self] }
        set { self[OpenFileCommandStateKey.self] = newValue }
    }

    var mainWindowCommandState: MainWindowCommandState? {
        get { self[MainWindowCommandStateKey.self] }
        set { self[MainWindowCommandStateKey.self] = newValue }
    }

    var canClearTracks: Bool? {
        get { self[CanClearTracksKey.self] }
        set { self[CanClearTracksKey.self] = newValue }
    }

    var canRemoveActiveTrack: Bool? {
        get { self[CanRemoveActiveTrackKey.self] }
        set { self[CanRemoveActiveTrackKey.self] = newValue }
    }

    var canUseGlobalMenuShortcuts: Bool? {
        get { self[CanUseGlobalMenuShortcutsKey.self] }
        set { self[CanUseGlobalMenuShortcutsKey.self] = newValue }
    }

    var canShowActiveTrackInFinder: Bool? {
        get { self[CanShowActiveTrackInFinderKey.self] }
        set { self[CanShowActiveTrackInFinderKey.self] = newValue }
    }

}

struct ContentView: View {
    let coordinator: PlaylistCoordinator
    private let importProviders: ([NSItemProvider]) -> Bool
    private let windowIsDropTargeted: Bool
    /// Opens the Locate dialog for a missing version (the playlist's, so
    /// both modes share one dialog).
    private let locateVersion: (PlaylistVersion.ID) -> Void
    var controller: PlaybackController { coordinator.controller }
    private var isComparisonActive: Bool { coordinator.mode.itemID != nil }
    @Environment(\.undoManager) private var undoManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var settings: AppSettings

    @ObservedObject private var openFileCommandState: OpenFileCommandState
    @StateObject private var waveformStore = WaveformStore()
    @State private var mouseMonitor: MouseMonitor?
    /// While a playhead drag is in flight: the preview's x across the lanes.
    /// `nil` when not dragging.
    @State private var playheadDragX: CGFloat?
    /// The lane-wide gesture chooses playhead or loop behavior once at
    /// mouse-down, then keeps that mode for the full drag.
    @State private var laneDragMode: TimelineLaneDragMode?
    /// Timeline frame and lane step, captured for the mouse-monitor cursor
    /// manager (which works in window coordinates, outside SwiftUI hover).
    @State private var timelineCursorGeometry: TimelineCursorGeometry?
    /// The cursor shape the cursor manager last applied, so it only calls
    /// `NSCursor.set()` on transitions and never fights other controls'
    /// cursors while the pointer is elsewhere.
    @State private var timelineCursorShape = TimelineCursorShape.standard
    /// Which row is being dragged for reorder (hidden in place; its floating
    /// preview is the OS drag image). Set at drag start, cleared when the drag
    /// commits or is abandoned.
    @State private var reorderDraggingID: SessionTrack.ID?
    /// The slot the dragged row will land in, driving the gap the other rows open.
    @State private var reorderTargetIndex: Int?
    /// Hold the released slot while AppKit finishes accepting the drop.
    @State private var preparedReorderSlot: Int?
    /// Bumped only when the gap moves during a drag, so the offset animation fires
    /// on gap changes but not on the instant teardown at commit.
    @State private var reorderGapGeneration = 0
    /// The native preview supplies the image and grab point for the landing or return.
    @State private var reorderDragPreview: LaneDragPreview?
    @State private var laneDropAnchor = NSView()
    @State private var laneReorderDropView = LaneReorderDropView()
    @State private var reorderLanding: RowDragImageView?
    @State private var reorderReturningPreview: RowDragImageView?
    /// Kept hidden until the preview reaches the lane's position.
    @State private var reorderRevealingID: SessionTrack.ID?
    @State private var laneListIsDropTargeted = false
    @State private var focusedOffsetTrackID: SessionTrack.ID?
    /// The lane strip under the pointer: its band brightens, and so do the
    /// playhead's keylines across it.
    @State private var hoveredStripTrackID: SessionTrack.ID?
    @State private var mainWindow: NSWindow?
    @State private var mainWindowIsKey = true
    @State private var loopDraft: LoopDraft?
    @State private var loopResizeDraft: LoopRegion?
    /// Row indices whose lanes may rasterize: the rows intersecting the
    /// vertical scroll viewport plus overscan. Row-quantized and written with
    /// an equality guard, so vertical scrolling within the band never re-runs
    /// the container. Starts fully open so nothing is culled before the first
    /// geometry pass lands.
    @State private var renderableRows: ClosedRange<Int> = 0...Int.max
    /// Shared source for the zoom-varying lane window (window bounds + tick
    /// guides). Only the lane leaves observe it, so a zoom step re-runs those
    /// fixed-frame leaves — never the row bodies — keeping the VStack from
    /// re-laying-out. Written from the container via an equality-guarded
    /// `.onChange`; see `LaneViewport` for why it can't be a row input.
    @State private var laneViewportStore = LaneViewportStore()
    @State private var controlBarHeight: CGFloat = TakesWindowPolicy.controlBarReservedHeight - ControlBarDivider.height
    @Environment(\.playerReveal) private var playerReveal

    /// An in-progress loop drag, in absolute seconds. `start` is where the drag
    /// began; `current` tracks the pointer. Committed to a `LoopRegion` on mouse-up.
    private struct LoopDraft {
        var start: TimeInterval
        var current: TimeInterval
    }

    /// Coordinate space for the lanes, so loop gestures report x in
    /// `0...waveformWidth`. (`fileprivate` so the loop overlay leaf's handle
    /// gestures can name the same space.)
    fileprivate static let loopColumnSpace = "loopColumn"
    /// Coordinate space for the timeline ruler, so ruler gestures report x in
    /// `0...waveformWidth` just like the lanes.
    private static let rulerSpace = "timelineRuler"
    /// Coordinate space of the vertical track ScrollView, for reading the rows'
    /// content offset when computing the renderable row range.
    private static let trackScrollSpace = "trackScroll"
    /// Rows beyond the visible viewport on each side that still rasterize, so
    /// small scrolls reveal already-rendered lanes.
    private static let renderableRowOverscan = 2

    /// Row indices intersecting the vertical viewport ± overscan. Rows are
    /// fixed-height, so this is pure math on the content offset.
    static func renderableRowRange(
        contentMinY: CGFloat,
        viewportHeight: CGFloat,
        rowStep: CGFloat
    ) -> ClosedRange<Int> {
        guard rowStep > 0, viewportHeight > 0 else { return 0...Int.max }
        let topVisible = -contentMinY
        let first = Int((topVisible / rowStep).rounded(.down)) - renderableRowOverscan
        let last = Int(((topVisible + viewportHeight) / rowStep).rounded(.down)) + renderableRowOverscan
        return max(first, 0)...max(last, 0)
    }
    /// Horizontal travel (points) that turns a click into a loop drag.
    private static let loopDragThreshold: CGFloat = 4

    init(
        coordinator: PlaylistCoordinator,
        openFileCommandState: OpenFileCommandState,
        windowIsDropTargeted: Bool,
        importProviders: @escaping ([NSItemProvider]) -> Bool,
        locateVersion: @escaping (PlaylistVersion.ID) -> Void = { _ in }
    ) {
        self.coordinator = coordinator
        self.openFileCommandState = openFileCommandState
        self.windowIsDropTargeted = windowIsDropTargeted
        self.importProviders = importProviders
        self.locateVersion = locateVersion
    }

    var body: some View {
        inactiveAwareContent
            .allowsHitTesting(isComparisonActive)
            .disabled(!isComparisonActive)
            .accessibilityHidden(!isComparisonActive)
            .frame(minWidth: TakesWindowPolicy.minimumWidth)
            .environment(\.transportAppearance, settings.transportAppearance)
            .background(WindowBackground().ignoresSafeArea())
            .background {
                MainWindowConfigurationView { window in
                    mainWindow = window
                    mainWindowIsKey = window.isKeyWindow
                }
            }
            .overlay {
                if !mainWindowIsKey {
                    InactiveWindowInteractionShield(window: mainWindow)
                        .ignoresSafeArea()
                }
            }
            .onAppear {
                setupMouseMonitor()
                waveformStore.sync(tracks: controller.session.tracks, context: controller.runtimeContext)
                NSApp.appearance = settings.appearanceTheme.nsAppearance
            }
            .onChange(of: settings.appearanceTheme) { _, theme in
                NSApp.appearance = theme.nsAppearance
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
                guard notification.object as? NSWindow === mainWindow else { return }
                mainWindowIsKey = true
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
                guard notification.object as? NSWindow === mainWindow else { return }
                mainWindowIsKey = false
            }
            .onChange(of: controller.session.tracks) { _, tracks in
                waveformStore.sync(tracks: tracks, context: controller.runtimeContext)
            }
            .onChange(of: controller.runtimeContext) { _, _ in
                waveformStore.sync(tracks: controller.session.tracks, context: controller.runtimeContext)
            }
            .onDisappear {
                laneReorderDropView.deactivate()
                clearLandingLanePreview()
                clearReturningLanePreview()
                waveformStore.sync(tracks: [], context: nil)
                mouseMonitor?.stop()
            }
    }

    private var inactiveAwareContent: some View {
        contentStack
            .windowActivityAppearance(isActive: mainWindowIsKey)
            // Draw the import highlight after the inactive-window treatment so drag
            // hover stays vivid even while the window is in the background.
            .overlay {
                if settings.windowVisibility.showsPlaylist { trackDropHighlightOverlay }
            }
    }

    private var contentStack: some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkspacePlayer(isShown: settings.windowVisibility.showsPlayer) {
                controlBar
            }
            if settings.windowVisibility.showsPlaylist {
                ControlBarDivider()
                VStack(spacing: 0) {
                    CompareInfoBar(controller: controller) {
                        Task { await coordinator.backToPlaylist() }
                    }
                    .componentDebugLabel("Info Bar", enabled: settings.showsComponentDebugLabels)
                    trackTimelineSection
                        .frame(maxHeight: .infinity)
                }
                .background(Theme.timelineWellShade)
                CompareBottomBar(coordinator: coordinator, openFiles: openFileCommandState)
                    .componentDebugLabel("Bottom Bar", enabled: settings.showsComponentDebugLabels)
            }
        }
    }

    private var trackDropHighlightOverlay: some View {
        VStack(spacing: 0) {
            Color.clear
                .frame(
                    height: (playerReveal?.visibleHeight ?? (settings.windowVisibility.showsPlayer ? controlBarHeight : 0))
                        + ControlBarDivider.height + CompareInfoBarMetrics.height
                        + (controller.displayedTrackRowCount == 0 ? 0 : CompareLaneLayout.seatBottom)
                )
            FileImportHighlight(isTargeted: isFileImportTargeted)
            // The highlight stops at the bottom bar.
            Color.clear
                .frame(height: BottomBarMetrics.height)
        }
        .allowsHitTesting(false)
    }

    /// Compare control bar (spec §5.1): Blind · Play · Switch Track · Repeat,
    /// with no readout. The elapsed time and Done are in the info bar below
    /// the divider (A2 compare info-bar variant).
    private var controlBar: some View {
        let buttons = CompareTransportButtons(coordinator: coordinator, showsDebugLabels: settings.showsComponentDebugLabels)
        return ControlBarLayout {
            buttons.blindListening
        } center: {
            buttons.center()
        } trailing: {
            buttons.repeatMode
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if abs(height - controlBarHeight) > 0.5 { controlBarHeight = height }
        }
        .componentDebugLabel("Control Bar", enabled: settings.showsComponentDebugLabels)
    }

    // NOTE: `visibleStart` changes on every horizontal scroll event (and every
    // zoomed playback-follow step). Nothing evaluated as part of a view BODY in
    // this file may read it except the dedicated per-event leaves
    // (`LaneView`, `TimelineHeaderRulerView`, `TimelinePlayheadOverlayView`,
    // `LoopOverlayContentView`, `TimelineScrollOverlayLeaf`) — reading it in a
    // container body registers an Observation dependency that re-runs (and
    // re-layouts) the whole tree per event. Gesture/event closures may read it
    // freely; they aren't observation-tracked.
    private var visibleStart: TimeInterval {
        controller.visibleStart
    }

    private var visibleSpan: TimeInterval {
        max(controller.visibleSpan, 0.001)
    }

    private var timelineHeaderTargetMarkerCount: Int {
        7
    }

    /// Minimum on-screen spacing (points) between minor ticks before they are hidden.
    private var timelineHeaderMinorTickMinSpacing: Double {
        7
    }

    // Both helpers read the per-event visible window — call them from gesture
    // and event-monitor closures only, never from a view body (see the note on
    // `visibleStart`).
    private func globalTime(atX x: CGFloat, width: CGFloat) -> TimeInterval {
        guard width > 0 else { return visibleStart }
        let normalized = min(max(Double(x / width), 0), 1)
        return visibleStart + normalized * visibleSpan
    }

    private func xPosition(for globalTime: TimeInterval, width: CGFloat) -> CGFloat {
        CGFloat(
            TransportMapping.normalizedPosition(
                globalTime: globalTime,
                timelineStart: visibleStart,
                timelineEnd: controller.visibleEnd
            )
        ) * width
    }

    /// The compact compare area (A2 §8): the 26 pt ruler, then full-width
    /// lanes of a fixed height (`CompareLaneLayout.laneStep`) that scroll when
    /// they don't fit.
    ///
    /// The lanes' scroll content has four layers, back to front: the lane
    /// visuals (`TrackRowView`), the seek / loop gesture surface with the loop
    /// selection, the playhead line, and the lane strips (`LaneStripView`).
    /// The strips sit on top to draw over the playhead line and receive
    /// clicks on the drag source and offset field. The lane-wide menu overlay
    /// takes only contextual clicks. Both per-lane layers are equatable values
    /// with no per-scroll or per-zoom inputs. The playhead's grabber stays on
    /// the ruler, in an overlay above the section.
    private var trackTimelineSection: some View {
        GeometryReader { proxy in
            let waveformWidth = max(proxy.size.width, 1)
            let displayedTrackRowCount = controller.displayedTrackRowCount
            let laneStep = CompareLaneLayout.laneStep
            let contentHeight = CompareLaneLayout.contentHeight(laneCount: displayedTrackRowCount)
            VStack(alignment: .leading, spacing: 0) {
                if displayedTrackRowCount == 0 {
                    // The empty state owns the whole section — no ruler —
                    // one centered drop/click target.
                    FileImportEmptyState(
                        icon: "waveform", dragPrompt: "Drag Files Here to Compare", clickPrompt: "Click Here to Compare",
                        accessibilityLabel: "Add audio files to compare", isDropTargeted: isFileImportTargeted
                    ) {
                        if isComparisonActive { openFileCommandState.presentOpenDialog() }
                    }
                } else {
                    timelineRuler(waveformWidth: waveformWidth)
                        .frame(width: proxy.size.width, height: CompareLaneLayout.rulerHeight)
                    laneDivider

                    ScrollView(.vertical) {
                        let dropTarget = TrackListDropDelegate(
                            controller: controller,
                            rowStep: laneStep,
                            draggingID: $reorderDraggingID,
                            targetIndex: $reorderTargetIndex,
                            preparedSlot: $preparedReorderSlot,
                            gapGeneration: $reorderGapGeneration,
                            revealingID: $reorderRevealingID,
                            isImportTargeted: $laneListIsDropTargeted,
                            isComparisonActive: { isComparisonActive },
                            loadDroppedURLs: importProviders,
                            reorderVersion: { coordinator.reorderComparisonVersion($0, before: $1, undoManager: undoManager) },
                            landingPreview: { reduceMotion ? nil : reorderDragPreview },
                            revealLanding: revealLandedLane
                        )
                        ZStack(alignment: .topLeading) {
                            // Shared, zoom-varying lane window (window bounds +
                            // ticks), computed once for all lanes and pushed to
                            // the store the lane leaves observe. It is
                            // deliberately NOT threaded through the rows: doing
                            // so would flip every row's `==` on each zoom step
                            // and re-lay-out the VStack (WP-6). `wideWidth` is
                            // geometry (fixed on zoom) and DOES ride the rows.
                            let laneViewport = makeLaneViewport(waveformWidth: waveformWidth)
                            let wideWidth = waveformWidth * 2
                            VStack(spacing: 0) {
                                ForEach(Array(controller.session.tracks.enumerated()), id: \.element.id) { index, sessionTrack in
                                    trackRowView(
                                        index: index,
                                        sessionTrack: sessionTrack,
                                        laneHeight: CompareLaneLayout.laneHeight,
                                        wideWidth: wideWidth
                                    )
                                        .equatable()
                                        .modifier(reorderPlacement(index: index, trackID: sessionTrack.id, rowStep: laneStep))
                                    laneDivider
                                        .modifier(reorderPlacement(index: index, trackID: nil, rowStep: laneStep))
                                }
                            }
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: coordinator.rowMoveRevision)
                            // Publish the zoom-varying window to the store the
                            // lane leaves observe. The container body re-running
                            // per zoom step is fine (it's cheap and produces
                            // `==`-stable rows); this hands the new window to the
                            // leaves without touching row layout.
                            .onChange(of: laneViewport, initial: true) { _, newViewport in
                                if laneViewportStore.viewport != newViewport {
                                    laneViewportStore.viewport = newViewport
                                }
                            }

                            if controller.session.isPlayable {
                                loopSelectionOverlay(waveformWidth: waveformWidth, contentHeight: contentHeight)
                            }

                            VStack(spacing: 0) {
                                ForEach(Array(controller.session.tracks.enumerated()), id: \.element.id) { index, sessionTrack in
                                    laneStripView(index: index, sessionTrack: sessionTrack, width: waveformWidth)
                                        .equatable()
                                        .frame(height: laneStep, alignment: .top)
                                        .modifier(reorderPlacement(index: index, trackID: sessionTrack.id, rowStep: laneStep))
                                }
                            }
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: coordinator.rowMoveRevision)

                            if controller.session.isPlayable {
                                // The loop edges and the playhead line draw
                                // over the strips, with keylines in each
                                // strip's colour where they cross one, and
                                // take the clicks there. The playhead's
                                // keylines sit beneath the loop edges, so
                                // they never cut through one.
                                timelinePlayhead(
                                    .keylines, waveformWidth: waveformWidth, height: contentHeight,
                                    strips: playheadStripBackings
                                )
                                loopEdgesOverlay(waveformWidth: waveformWidth, contentHeight: contentHeight)
                                timelinePlayhead(.line, waveformWidth: waveformWidth, height: contentHeight)
                            }
                        }
                        .frame(width: proxy.size.width)
                        .background {
                            LaneDropAnchorView(view: laneDropAnchor, receiver: laneReorderDropView, target: dropTarget)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        // Vertical visibility culling: track which row indices
                        // intersect the scroll viewport (± overscan) so
                        // off-screen lanes don't rasterize. The GeometryReader
                        // body is the only thing re-evaluated per vertical
                        // scroll event (a Color.clear — the 3c rule holds); the
                        // @State write is equality-guarded and the range is
                        // row-quantized, so the container re-runs only when a
                        // row actually enters or leaves the overscan band.
                        .background(
                            GeometryReader { rowsGeometry in
                                let range = Self.renderableRowRange(
                                    contentMinY: rowsGeometry.frame(in: .named(Self.trackScrollSpace)).minY,
                                    viewportHeight: max(proxy.size.height - CompareLaneLayout.seatBottom, 0),
                                    rowStep: laneStep
                                )
                                Color.clear
                                    .onChange(of: range, initial: true) { _, newRange in
                                        if renderableRows != newRange {
                                            renderableRows = newRange
                                        }
                                    }
                            }
                        )
                        // External files use the shared SwiftUI import path. The
                        // native receiver takes lane moves during an active drag.
                        .onDrop(
                            of: TrackRowDropTarget.acceptedContentTypeIdentifiers,
                            delegate: dropTarget
                        )
                    }
                    .coordinateSpace(name: Self.trackScrollSpace)
                    .frame(maxHeight: .infinity)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            .overlay(alignment: .topLeading) {
                if !controller.session.tracks.isEmpty {
                    TimelineScrollOverlayLeaf(
                        controller: controller,
                        onScroll: handleTimelineScroll,
                        onScrollGestureEnded: {},
                        onMagnify: handleTimelineMagnify
                    )
                        .frame(width: waveformWidth, height: proxy.size.height)
                }
            }
            // The grabber sits on the ruler's bottom edge, above everything.
            .overlay(alignment: .topLeading) {
                if controller.session.isPlayable {
                    timelinePlayhead(.grabber, waveformWidth: waveformWidth, height: proxy.size.height)
                }
            }
            // Keep the mouse-monitor cursor manager's picture of the timeline
            // geometry current (window resize, lane count, scrolling).
            .onChange(
                of: TimelineCursorGeometry(
                    sectionFrame: proxy.frame(in: .global),
                    waveformWidth: waveformWidth
                ),
                initial: true
            ) { _, geometry in
                timelineCursorGeometry = geometry
            }
        }
    }

    /// The ruler's bottom border and each lane's bottom divider (A2 §8).
    private var laneDivider: some View {
        Rectangle()
            .fill(Theme.laneDivider)
            .frame(height: CompareLaneLayout.dividerHeight)
            .allowsHitTesting(false)
    }

    private var isFileImportTargeted: Bool {
        // SwiftUI moves the drag between the window target and the lane target.
        // Each owns its hover state so an exit cannot clear the other's entry.
        windowIsDropTargeted || laneListIsDropTargeted
    }

    /// Vertical offset for the row at `index` so a gap opens at the drag's target
    /// slot while the dragged row's own slot collapses into it.
    private func reorderRowOffset(index: Int, rowStep: CGFloat) -> CGFloat {
        guard let draggingID = reorderDraggingID,
              let sourceIndex = controller.session.tracks.firstIndex(where: { $0.id == draggingID }),
              let targetIndex = reorderTargetIndex
        else {
            return 0
        }
        return TrackReorderGeometry.rowOffset(
            index: index,
            sourceIndex: sourceIndex,
            targetIndex: targetIndex,
            rowStep: rowStep
        )
    }

    /// A lane's reorder placement, shared by its visual layer and its strip so
    /// both move together. `trackID` is nil for the divider, which shifts with
    /// its lane but is never hidden.
    private func reorderPlacement(index: Int, trackID: SessionTrack.ID?, rowStep: CGFloat) -> ReorderPlacement {
        ReorderPlacement(
            isLifted: trackID != nil && (reorderDraggingID == trackID || reorderRevealingID == trackID),
            offsetY: reorderRowOffset(index: index, rowStep: rowStep),
            gapGeneration: reorderGapGeneration, reduceMotion: reduceMotion
        )
    }

    /// The 26 pt ruler (A2 §8), full width. Dragging anywhere on it moves the
    /// playhead: the visual follows the pointer and the transport seeks once
    /// on mouse-up (no live scrubbing mid-drag). The same drag logic also
    /// powers the narrow playhead band over the lanes; loop selection stays
    /// lane-only.
    private func timelineRuler(waveformWidth: CGFloat) -> some View {
        TimelineHeaderRulerView(
            controller: controller,
            width: waveformWidth,
            targetMarkerCount: timelineHeaderTargetMarkerCount,
            minorTickMinSpacing: timelineHeaderMinorTickMinSpacing,
            headerHeight: CompareLaneLayout.rulerHeight
        )
            .contentShape(Rectangle())
            .gesture(playheadDragGesture(waveformWidth: waveformWidth, in: Self.rulerSpace))
            .coordinateSpace(name: Self.rulerSpace)
            .componentDebugLabel("Timeline Ruler", enabled: settings.showsComponentDebugLabels, color: .orange)
            // Hide a notch on the window's edge, as the lanes hide their
            // guides there; the label beside it stays.
            .mask(TimelineLeadingEdgeMask())
    }

    /// One part of the playhead. The grabber sits on the ruler's bottom edge
    /// in an overlay above the whole section; the line runs down through the
    /// lanes inside their scroll content, over the lane strips, with a
    /// keyline in each strip's colour where it crosses one
    /// (`PlayheadKeyline`). Both parts take the same inputs from the same
    /// update, so they seat their tweens together.
    ///
    /// Visuals only: each part's layers are moved by a single Core Animation
    /// linear tween per transport anchor event (play, pause, seek, loop wrap,
    /// zoom, scroll, resize) — see `TimelinePlayheadVisual` — so steady
    /// playback does no per-frame main-thread work at all. Interaction lives
    /// on the ruler and the lane drag strip (`playheadDragGesture`); cursor
    /// feedback lives in the central mouse-monitor cursor manager.
    ///
    /// While a playhead drag is in flight (`playheadDragX != nil`) the
    /// playhead parks at the pointer as a preview; the transport itself
    /// doesn't move (and audio keeps playing from the old position) until
    /// mouse-up.
    private func timelinePlayhead(
        _ part: PlayheadPart, waveformWidth: CGFloat, height: CGFloat, strips: [PlayheadStripBacking] = []
    ) -> some View {
        // The x-positioning lives in a leaf that alone reads the per-event
        // transport/window state, so a scroll or anchor event re-runs only
        // the leaf (one representable update), not this section body.
        TimelinePlayheadOverlayView(
            controller: controller,
            part: part,
            playheadDragX: playheadDragX,
            waveformWidth: waveformWidth,
            height: height,
            strips: strips,
            // The line takes its own clicks, ahead of the strips and the
            // loop edges' handles beneath it.
            onDrag: part == .line ? { x, isEnded in
                isEnded
                    ? handlePlayheadDragEnded(x: x, waveformWidth: waveformWidth)
                    : handlePlayheadDragChanged(x: x, waveformWidth: waveformWidth)
            } : nil
        )
        // Clipped by the layer view's masksToBounds, so a position off
        // either edge never draws.
        .frame(width: waveformWidth, height: height, alignment: .topLeading)
    }

    /// What the line's keylines repeat of each strip, in lane order. None
    /// while lanes are being reordered: the strips slide to open a gap, and
    /// keylines at the resting rows would cut the wrong text.
    private var playheadStripBackings: [PlayheadStripBacking] {
        guard reorderDraggingID == nil, reorderRevealingID == nil else { return [] }
        let activeID = controller.session.activeTrackID
        return controller.session.tracks.map { track in
            PlayheadStripBacking(isActive: track.id == activeID, isHovered: track.id == hoveredStripTrackID)
        }
    }

    /// Comfortable ruler grab target a bit wider than the visible grabber.
    private static let rulerPlayheadHitWidth: CGFloat = 22
    /// Match the loop edge resize handles in the waveform lanes.
    private static let lanePlayheadHitWidth: CGFloat = 12

    /// Drag the playhead from a gesture surface in waveform coordinates. The
    /// visual follows the pointer as a preview; the seek happens once on
    /// mouse-up, so nothing scrubs live mid-drag. A plain click behaves like
    /// the lane click: deselect the loop when it lands outside it, then seek.
    private func playheadDragGesture(waveformWidth: CGFloat, in space: String) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
            .onChanged { value in
                handlePlayheadDragChanged(x: value.location.x, waveformWidth: waveformWidth)
            }
            .onEnded { value in
                handlePlayheadDragEnded(x: value.location.x, waveformWidth: waveformWidth)
            }
    }

    private func handlePlayheadDragChanged(x: CGFloat, waveformWidth: CGFloat) {
        if playheadDragX == nil {
            NSCursor.closedHand.set()
        }
        playheadDragX = clampedPlayheadDragX(x, waveformWidth: waveformWidth)
    }

    private func handlePlayheadDragEnded(x: CGFloat, waveformWidth: CGFloat) {
        playheadDragX = nil
        guard isComparisonActive else { return }
        commitPlayheadDrag(atX: x, waveformWidth: waveformWidth)
        // The playhead now sits under the pointer, so the grab cursor is the
        // right resting state. Record it centrally so the next pointer move
        // can reset it if the pointer is no longer on the grabber.
        timelineCursorShape = .playheadGrab
        NSCursor.openHand.set()
    }

    private func clampedPlayheadDragX(_ x: CGFloat, waveformWidth: CGFloat) -> CGFloat {
        min(max(x, 0), waveformWidth)
    }

    private func commitPlayheadDrag(atX x: CGFloat, waveformWidth: CGFloat) {
        let clampedX = clampedPlayheadDragX(x, waveformWidth: waveformWidth)
        let time = globalTime(atX: clampedX, width: waveformWidth)
        if let loop = controller.session.loopRegion, time < loop.start || time > loop.end {
            controller.deselectLoop()
        }
        controller.seek(to: time)
    }

    /// Build the value for one equatable lane. All observable reads
    /// (`controller.session`, `waveformStore`, `settings`) happen here in the
    /// container so the lane itself stays a pure value: a zoom step or a
    /// reorder gap move re-runs this cheap builder + an `==` check per lane, but
    /// never re-runs a lane's body unless one of its compared inputs changed.
    private func trackRowView(
        index: Int,
        sessionTrack: SessionTrack,
        laneHeight: CGFloat,
        wideWidth: CGFloat
    ) -> TrackRowView {
        let isBlind = controller.session.isBlindListeningModeEnabled
        return TrackRowView(
            trackStart: sessionTrack.loadedTrack.offsetSeconds,
            trackDuration: sessionTrack.loadedTrack.duration,
            // Blind listening feeds the lane a nil waveform so progress can't
            // leak identity through redraw timing (an invariant).
            waveform: isBlind ? nil : waveformStore.waveform(for: sessionTrack.id),
            isActive: controller.session.activeTrackID == sessionTrack.id,
            isBlind: isBlind,
            isMissing: sessionTrack.loadedTrack.isMissing,
            isRejected: sessionTrack.loadedTrack.isRejected,
            isRenderable: renderableRows.contains(index),
            laneHeight: laneHeight,
            wideWidth: wideWidth,
            showsDebugLabel: settings.showsComponentDebugLabels,
            controller: controller,
            viewportStore: laneViewportStore
        )
    }

    /// Build the value for one equatable lane strip, the same way as
    /// `trackRowView`: observable reads here, a pure value out.
    private func laneStripView(
        index: Int, sessionTrack: SessionTrack, width: CGFloat, isDragPreview: Bool = false
    ) -> LaneStripView {
        let track = sessionTrack.loadedTrack
        let trackID = sessionTrack.id
        let isBlind = controller.session.isBlindListeningModeEnabled
        let offsetMs = Int((track.offsetSeconds * 1000).rounded())
        return LaneStripView(
            index: index,
            trackID: trackID,
            fileURL: track.url,
            name: LaneStripText.name(for: track, index: index, isBlind: isBlind),
            format: LaneStripText.format(for: track, isBlind: isBlind, fields: settings.compareMetadataFields),
            offsetMs: offsetMs,
            isActive: controller.session.activeTrackID == trackID,
            isBlind: isBlind,
            isMissing: track.isMissing,
            isRejected: track.isRejected,
            isOffsetFocused: focusedOffsetTrackID == trackID,
            isHovered: !isDragPreview && hoveredStripTrackID == trackID,
            offsetConfiguration: settings.offsetConfiguration,
            indexBadgeAppearance: settings.indexBadgeAppearance,
            showsDebugLabel: settings.showsComponentDebugLabels,
            width: width,
            menuActions: LaneStripMenuActions(
                isBlind: isBlind,
                hasOffset: offsetMs != 0,
                isMissing: track.isMissing,
                isRejected: track.isRejected,
                remove: {
                    if isComparisonActive { coordinator.removeVersion(trackID, undoManager: undoManager) }
                },
                revealInFinder: {
                    if isComparisonActive { NSWorkspace.shared.activateFileViewerSelecting([track.url]) }
                },
                resetOffset: {
                    if isComparisonActive { coordinator.setOffset(trackID, seconds: 0) }
                },
                locate: {
                    if isComparisonActive { locateVersion(trackID) }
                },
                toggleRejection: {
                    if isComparisonActive { coordinator.toggleRejection(versionIDs: [trackID], undoManager: undoManager) }
                }
            ),
            onHoverChange: { hovered in
                if hovered {
                    hoveredStripTrackID = trackID
                } else if hoveredStripTrackID == trackID {
                    hoveredStripTrackID = nil
                }
            },
            onSelect: {
                if isComparisonActive { controller.selectActiveTrack(trackID) }
            },
            onSetOffsetMs: {
                if isComparisonActive { coordinator.setOffset(trackID, seconds: Double($0) / 1000) }
            },
            onResetAllOffsets: {
                if isComparisonActive { coordinator.resetAllComparisonOffsets() }
            },
            onOffsetFocusChange: { focused in
                if focused {
                    focusedOffsetTrackID = trackID
                } else if focusedOffsetTrackID == trackID {
                    focusedOffsetTrackID = nil
                }
            },
            onDragBegan: { preview in
                clearReturningLanePreview()
                clearLandingLanePreview()
                reorderRevealingID = nil
                reorderDraggingID = trackID
                preparedReorderSlot = nil
                reorderDragPreview = preview
                laneReorderDropView.activate(in: laneDropAnchor)
            },
            onDragEnded: { source, screenPoint, operation in
                let isLanding = !operation.isEmpty && laneReorderDropView.isLanding
                if !isLanding { laneReorderDropView.deactivate() }
                if operation.isEmpty {
                    clearLandingLanePreview()
                    if reorderDraggingID == trackID { returnDraggedLane(trackID, from: screenPoint, source: source) }
                }
                reorderDragPreview = nil
                reorderDraggingID = nil
                reorderTargetIndex = nil
                preparedReorderSlot = nil
                if !isLanding, reorderLanding == nil, reorderReturningPreview == nil {
                    reorderRevealingID = nil
                }
            },
            makeDragImage: isDragPreview ? nil : { source in
                laneDragImage(index: index, sessionTrack: sessionTrack, width: width, source: source)
            }
        )
    }

    private func revealLandedLane(_ preview: LaneDragPreview, frame: NSRect, in host: NSView) {
        let view = RowDragImageView(frame: frame, image: preview.image)
        clearLandingLanePreview()
        reorderLanding = view
        host.addSubview(view, positioned: .above, relativeTo: nil)
        // The native image is still at the destination until AppKit finishes this drop.
        view.display()
        CATransaction.flush()
        revealLiveLane {
            if reorderLanding === view { clearLandingLanePreview() }
        }
    }

    private func revealLiveLane(onCompletion: @escaping () -> Void) {
        // Keep the preview over the lane until SwiftUI has drawn it at full opacity.
        withAnimation(.linear(duration: 0.06), completionCriteria: .removed) {
            reorderRevealingID = nil
        } completion: {
            onCompletion()
        }
    }

    private func clearLandingLanePreview() {
        reorderLanding?.removeFromSuperview()
        reorderLanding = nil
    }

    private func returnDraggedLane(_ trackID: SessionTrack.ID, from screenPoint: NSPoint, source: NSView) {
        guard !reduceMotion, isComparisonActive,
              controller.session.tracks.contains(where: { $0.id == trackID }),
              let preview = reorderDragPreview,
              let frames = preview.returnFrames(from: screenPoint, source: source) else { return }

        // The window can draw the preview above controls outside the lane scroll view.
        let view = RowDragImageView(frame: frames.start, image: preview.image)
        frames.host.addSubview(view, positioned: .above, relativeTo: nil)
        reorderReturningPreview = view
        reorderRevealingID = trackID
        // Present the replacement's first frame before AppKit removes its drag image.
        view.display()
        CATransaction.flush()
        view.animateReturn(to: frames.destination.origin, fadeAtEdge: frames.offscreen) { [weak view] in
            guard let view else { return }
            guard reorderReturningPreview === view else {
                view.removeFromSuperview()
                return
            }
            if frames.offscreen {
                reorderRevealingID = nil
                clearReturningLanePreview()
                return
            }
            revealLiveLane {
                guard reorderReturningPreview === view else { return }
                view.fadeOutAndRemove { [weak view] in
                    guard let view, reorderReturningPreview === view else { return }
                    reorderReturningPreview = nil
                }
            }
        }
    }

    private func clearReturningLanePreview() {
        reorderReturningPreview?.removeFromSuperview()
        reorderReturningPreview = nil
    }

    private func laneDragImage(index: Int, sessionTrack: SessionTrack, width: CGFloat, source: NSView) -> NSImage? {
        let appearance = source.effectiveAppearance
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let renderer = ImageRenderer(content:
            VStack(spacing: 0) {
                trackRowView(
                    index: index, sessionTrack: sessionTrack,
                    laneHeight: CompareLaneLayout.laneHeight, wideWidth: width * 2
                )
                .clipped()
                .overlay(alignment: .topLeading) {
                    laneStripView(index: index, sessionTrack: sessionTrack, width: width, isDragPreview: true)
                }
                laneDivider
            }
            .frame(width: width, height: CompareLaneLayout.laneStep)
            .background(Theme.timelineWellShade)
            .background(Color(nsColor: .windowBackgroundColor))
            .environmentObject(settings)
            .environment(\.colorScheme, isDark ? .dark : .light)
        )
        renderer.scale = source.window?.backingScaleFactor ?? 2
        renderer.isOpaque = true
        var image: NSImage?
        appearance.performAsCurrentDrawingAppearance {
            image = renderer.nsImage
        }
        return image
    }

    /// Geometry for the windowed waveform lanes. Each lane draws a
    /// 2×-viewport window anchored to a half-viewport grid in *absolute*
    /// timeline time; a leaf slides it with a plain `offset` as the timeline
    /// scrolls (`shiftX`, kept out of here) and rasterizes only when the window
    /// crosses a grid boundary.
    ///
    /// Crucially, EVERY field here varies with zoom (the quantum is
    /// `visibleSpan/2`, and the ticks are mapped through the span). So these
    /// must NOT be `TrackRowView` equatable inputs — if they were, a zoom step
    /// would flip every row's `==` and force the non-lazy VStack to re-lay-out
    /// all rows (the WP-6 bug). Instead the viewport lives in a shared
    /// `LaneViewportStore` that only the lane leaf observes, so a zoom step
    /// re-runs the N fixed-frame lane leaves, never the row bodies.
    struct LaneViewport: Equatable {
        var windowStart: TimeInterval
        var windowSpan: TimeInterval
        var majorTickXs: [CGFloat]
        var zeroTickX: CGFloat

        static let empty = LaneViewport(windowStart: 0, windowSpan: 0, majorTickXs: [], zeroTickX: 0)
    }

    private func makeLaneViewport(waveformWidth: CGFloat) -> LaneViewport {
        let span = visibleSpan
        // The grid-quantized window start is STORED on the controller (updated
        // with an equality guard whenever the visible window moves) rather than
        // derived from `visibleStart` here: reading raw `visibleStart` in the
        // container body would register a per-scroll-event Observation
        // dependency and re-run the whole track list per event.
        let windowStart = controller.laneWindowStart
        let windowSpan = span * 2
        let windowEnd = windowStart + windowSpan
        // Ticks are mapped over the drawn window width (2× the visible lane
        // width) so they line up with the lane frame; `wideWidth` itself is
        // geometry (fixed on zoom) and travels to the lane as a row input.
        let wideWidth = waveformWidth * 2
        func windowX(_ time: TimeInterval) -> CGFloat {
            CGFloat((time - windowStart) / windowSpan) * wideWidth
        }

        // Same tick computation the header draws, over the window's (clamped)
        // range, with the marker budget scaled by the clamped-span ratio so
        // the chosen interval matches the header's and the faint lane guides
        // stay aligned with the labeled ticks.
        let clampedStart = max(windowStart, controller.session.timelineStart)
        let clampedEnd = min(windowEnd, controller.session.timelineEnd)
        let targetCount = max(1, Int((
            Double(timelineHeaderTargetMarkerCount) * (clampedEnd - clampedStart) / span
        ).rounded()))
        let ruler = TimelineHeaderMarker.ruler(
            timelineStart: clampedStart,
            timelineEnd: clampedEnd,
            targetMarkerCount: targetCount,
            leadingMajorTicks: 1
        )

        return LaneViewport(
            windowStart: windowStart,
            windowSpan: windowSpan,
            majorTickXs: ruler.majorTicks.map { windowX($0.time) },
            zeroTickX: windowX(0)
        )
    }

    // MARK: - Loop selection

    /// The interaction layer, selection rectangle, and resize handles for the
    /// loop, spanning all lanes edge to edge. Clipped so an off-screen loop
    /// never spills past the lanes. The lane strips sit above it, so only
    /// their badge/title/format and offset field shadow it.
    private func loopSelectionOverlay(waveformWidth: CGFloat, contentHeight: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            // One lane-wide gesture classifies its mouse-down against the live
            // playhead position, then locks into playhead-drag or loop-selection
            // mode. The closures' transport/window reads aren't observation-tracked.
            Color.clear
                .contentShape(Rectangle())
                .gesture(laneInteractionGesture(
                    waveformWidth: waveformWidth,
                    rowStep: CompareLaneLayout.laneStep,
                    in: Self.loopColumnSpace
                ))

            // Selection rectangle + resize handles. Their x-positioning depends
            // on the per-scroll-event visible window, so it lives in a leaf that
            // alone reads it; the gesture LOGIC stays here in closures.
            loopOverlayContent(.selection, waveformWidth: waveformWidth, contentHeight: contentHeight)
        }
        .frame(width: waveformWidth, height: contentHeight, alignment: .topLeading)
        .clipped()
        .coordinateSpace(name: Self.loopColumnSpace)
    }

    /// The loop's edges and their resize handles, over the lane strips: the
    /// edges with a keyline in each strip's colour where they cross one,
    /// like the playhead line, and the handles taking clicks there before
    /// the strips' controls do.
    private func loopEdgesOverlay(waveformWidth: CGFloat, contentHeight: CGFloat) -> some View {
        loopOverlayContent(.edges, waveformWidth: waveformWidth, contentHeight: contentHeight)
            .frame(width: waveformWidth, height: contentHeight, alignment: .topLeading)
            .clipped()
            .coordinateSpace(name: Self.loopColumnSpace)
    }

    private func loopOverlayContent(
        _ layer: LoopOverlayContentView.Layer, waveformWidth: CGFloat, contentHeight: CGFloat
    ) -> LoopOverlayContentView {
        LoopOverlayContentView(
            controller: controller,
            layer: layer,
            waveformWidth: waveformWidth,
            height: contentHeight,
            draftRange: loopDraft.map { min($0.start, $0.current)...max($0.start, $0.current) },
            displayedLoop: loopDraft == nil ? displayedLoopRegion : nil,
            strips: layer == .edges ? playheadStripBackings : [],
            onHandleChanged: { isStart, value in
                handleLoopHandleChanged(
                    isStart: isStart, startX: value.startLocation.x, x: value.location.x,
                    waveformWidth: waveformWidth
                )
            },
            onHandleEnded: { isStart, value in
                handleLoopHandleEnded(
                    isStart: isStart, startX: value.startLocation.x, location: value.location,
                    waveformWidth: waveformWidth
                )
            }
        )
    }

    private func handleLoopHandleChanged(isStart: Bool, startX: CGFloat, x: CGFloat, waveformWidth: CGFloat) {
        // Don't start resizing on a jitter-sized movement, so a plain click
        // stays a click (handled below).
        guard loopResizeDraft != nil || abs(x - startX) > Self.loopDragThreshold else { return }
        let time = globalTime(atX: x, width: waveformWidth)
        isStart ? updateLoopResizeDraft(start: time) : updateLoopResizeDraft(end: time)
    }

    private func handleLoopHandleEnded(isStart: Bool, startX: CGFloat, location: CGPoint, waveformWidth: CGFloat) {
        if loopResizeDraft == nil {
            // A plain click on the handle: it sits over the lane's own
            // gesture and would otherwise swallow it — run the same
            // click-to-seek (and deselect-if-outside) behaviour as the lane.
            handleLoopSelectionEnded(
                startX: startX, location: location,
                waveformWidth: waveformWidth, rowStep: CompareLaneLayout.laneStep
            )
        } else {
            let time = globalTime(atX: location.x, width: waveformWidth)
            isStart ? commitLoopResize(start: time) : commitLoopResize(end: time)
        }
    }


    private var displayedLoopRegion: LoopRegion? {
        loopResizeDraft ?? controller.session.loopRegion
    }

    private func resizedLoopRegion(start: TimeInterval? = nil, end: TimeInterval? = nil) -> LoopRegion? {
        guard let current = displayedLoopRegion else { return nil }
        return LoopRegion.normalized(
            start: start ?? current.start,
            end: end ?? current.end,
            timelineStart: controller.session.timelineStart,
            timelineEnd: controller.session.timelineEnd
        )
    }

    private func updateLoopResizeDraft(start: TimeInterval? = nil, end: TimeInterval? = nil) {
        guard let region = resizedLoopRegion(start: start, end: end) else { return }
        loopResizeDraft = region
    }

    private func commitLoopResize(start: TimeInterval? = nil, end: TimeInterval? = nil) {
        defer { loopResizeDraft = nil }
        guard isComparisonActive, let region = resizedLoopRegion(start: start, end: end) else { return }
        controller.resizeLoop(start: region.start, end: region.end)
    }

    /// The lanes use one gesture surface so the live playhead can win at
    /// mouse-down without requiring a SwiftUI hit target to animate every
    /// frame. Once chosen, the mode stays fixed until mouse-up.
    private func laneInteractionGesture(
        waveformWidth: CGFloat,
        rowStep: CGFloat,
        in space: String
    ) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
            .onChanged { value in
                let mode = laneDragMode ?? resolvedLaneDragMode(
                    startX: value.startLocation.x,
                    waveformWidth: waveformWidth
                )
                if laneDragMode == nil {
                    laneDragMode = mode
                }

                switch mode {
                case .playhead:
                    handlePlayheadDragChanged(x: value.location.x, waveformWidth: waveformWidth)
                case .loopSelection:
                    handleLoopSelectionChanged(value: value, waveformWidth: waveformWidth)
                }
            }
            .onEnded { value in
                let mode = laneDragMode ?? resolvedLaneDragMode(
                    startX: value.startLocation.x,
                    waveformWidth: waveformWidth
                )
                laneDragMode = nil

                switch mode {
                case .playhead:
                    handlePlayheadDragEnded(x: value.location.x, waveformWidth: waveformWidth)
                case .loopSelection:
                    handleLoopSelectionEnded(
                        startX: value.startLocation.x, location: value.location,
                        waveformWidth: waveformWidth, rowStep: rowStep
                    )
                }
            }
    }

    private func resolvedLaneDragMode(startX: CGFloat, waveformWidth: CGFloat) -> TimelineLaneDragMode {
        TimelineLaneGesturePolicy.dragMode(
            startX: startX,
            playheadX: xPosition(for: controller.displayTransportPosition(), width: waveformWidth),
            playheadHitWidth: Self.lanePlayheadHitWidth
        )
    }

    private func handleLoopSelectionChanged(value: DragGesture.Value, waveformWidth: CGFloat) {
        let dx = abs(value.location.x - value.startLocation.x)
        if loopDraft != nil || dx > Self.loopDragThreshold {
            loopDraft = LoopDraft(
                start: globalTime(atX: value.startLocation.x, width: waveformWidth),
                current: globalTime(atX: value.location.x, width: waveformWidth)
            )
        }
    }

    private func handleLoopSelectionEnded(
        startX: CGFloat, location: CGPoint, waveformWidth: CGFloat, rowStep: CGFloat
    ) {
        guard isComparisonActive else { return }
        if loopDraft != nil {
            loopDraft = nil
            if let region = LoopRegion.normalized(
                start: globalTime(atX: startX, width: waveformWidth),
                end: globalTime(atX: location.x, width: waveformWidth),
                timelineStart: controller.session.timelineStart,
                timelineEnd: controller.session.timelineEnd
            ) {
                controller.beginLoop(region)
            }
        } else {
            let t = globalTime(atX: location.x, width: waveformWidth)
            let shiftHeld = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                || NSEvent.modifierFlags.contains(.shift)
            if shiftHeld {
                // Shift-click: select the range between the playhead and the click.
                if let region = LoopRegion.normalized(
                    start: controller.displayTransportPosition(),
                    end: t,
                    timelineStart: controller.session.timelineStart,
                    timelineEnd: controller.session.timelineEnd
                ) {
                    controller.beginLoop(region)
                }
            } else {
                // A plain click: seek, deselecting first if it lands outside the loop.
                if let trackID = waveformTrackID(atY: location.y, rowStep: rowStep) {
                    controller.selectActiveTrack(trackID)
                }
                if let loop = controller.session.loopRegion, t < loop.start || t > loop.end {
                    controller.deselectLoop()
                }
                controller.seek(to: t)
            }
        }
    }

    private func waveformTrackID(atY y: CGFloat, rowStep: CGFloat) -> SessionTrack.ID? {
        guard let index = WaveformTrackSelectionPolicy.trackIndex(
            atY: y,
            rowStep: rowStep,
            trackCount: controller.session.tracks.count
        ) else {
            return nil
        }
        return controller.session.tracks[index].id
    }

    private func backgroundStyle(for highlight: TrackDropHighlight) -> some ShapeStyle {
        if highlight == .dropTarget {
            return AnyShapeStyle(Theme.primary.opacity(0.16))
        }
        return AnyShapeStyle(Color.clear)
    }

    private func setupMouseMonitor() {
        let clickMonitor = MouseMonitor { event in
            guard isComparisonActive, let window = event.window, window === mainWindow else { return }
            let locationInWindow = event.locationInWindow

            if event.type == .mouseMoved {
                // No timeline cursor feedback is shown while the window isn't
                // key (interaction requires activating it first), so skip all
                // per-move cursor work rather than pay it for an inactive window.
                guard window.isKeyWindow else { return }

                // Timeline cursor feedback (playhead grabber, loop resize
                // handles) is driven from here, in window coordinates —
                // SwiftUI hover tracking is unreliable underneath the
                // NSView-based timeline scroll overlay.
                updateTimelineCursor(for: event)

                // Recover from a stuck iBeam cursor; gate on the cursor state
                // before paying for the hit test.
                if NSCursor.current === NSCursor.iBeam {
                    let hoveredView = window.contentView?.hitTest(locationInWindow)
                    if CursorResetPolicy.shouldUseArrowCursor(currentCursor: NSCursor.current, hitView: hoveredView) {
                        NSCursor.arrow.set()
                    }
                }
                return
            }

            let clickedView = window.contentView?.hitTest(locationInWindow)

            if CursorResetPolicy.shouldUseArrowCursor(currentCursor: NSCursor.current, hitView: clickedView) {
                NSCursor.arrow.set()
            }

            if NumericControlFocusPolicy.shouldClearEditingFocus(
                firstResponder: window.firstResponder,
                clickedView: clickedView
            ) {
                window.makeFirstResponder(nil)
            }
        }
        clickMonitor.start()
        mouseMonitor = clickMonitor
    }

    // MARK: - Timeline cursor management

    struct TimelineCursorGeometry: Equatable {
        var sectionFrame: CGRect
        var waveformWidth: CGFloat
    }

    enum TimelineCursorShape {
        case standard
        case playheadGrab
        case loopResize
    }

    /// Pointer distance (points) from a loop edge within which the resize
    /// cursor shows; matches the resize handles' hit strip half-width.
    private static let loopResizeCursorRange: CGFloat = 6

    /// Decide which timeline cursor applies at the pointer and apply it on
    /// transitions only. Runs on every mouse-move; the math is a handful of
    /// float compares against the captured section geometry.
    private func updateTimelineCursor(for event: NSEvent) {
        // An active playhead drag owns the cursor (closed hand) for its duration.
        guard playheadDragX == nil else { return }
        guard
            let geometry = timelineCursorGeometry,
            let window = event.window,
            window === mainWindow,
            let contentView = window.contentView
        else {
            setTimelineCursor(.standard)
            return
        }

        var point = contentView.convert(event.locationInWindow, from: nil)
        if !contentView.isFlipped {
            point.y = contentView.bounds.height - point.y
        }

        let columnX = point.x - geometry.sectionFrame.minX
        let y = point.y - geometry.sectionFrame.minY

        guard
            geometry.sectionFrame.contains(point),
            columnX >= 0, columnX <= geometry.waveformWidth,
            controller.session.isPlayable
        else {
            setTimelineCursor(.standard)
            return
        }

        let seatBottom = CompareLaneLayout.seatBottom
        let playheadX = xPosition(for: controller.displayTransportPosition(), width: geometry.waveformWidth)

        // The grabber band along the bottom of the ruler.
        if y >= seatBottom - PlayheadGeometry.handleHeight, y <= seatBottom {
            if abs(columnX - playheadX) <= Self.rulerPlayheadHitWidth / 2 {
                setTimelineCursor(.playheadGrab)
                return
            }
        }

        // The lanes: the playhead line, which draws over everything there
        // and takes its own clicks (`TimelinePlayheadHitPolicy`), then the
        // loop resize handles at the loop edges. Both draw over the lane
        // strips and take their clicks there, so they come first.
        if y > seatBottom, abs(columnX - playheadX) <= Self.lanePlayheadHitWidth / 2 {
            setTimelineCursor(.playheadGrab)
            return
        }

        if y > seatBottom, let loop = displayedLoopRegion {
            let startX = xPosition(for: loop.start, width: geometry.waveformWidth)
            let endX = xPosition(for: loop.end, width: geometry.waveformWidth)
            if abs(columnX - startX) <= Self.loopResizeCursorRange
                || abs(columnX - endX) <= Self.loopResizeCursorRange {
                setTimelineCursor(.loopResize)
                return
            }
        }

        // Elsewhere a lane strip's badge/title/format and offset field keep
        // their own cursor.
        setTimelineCursor(.standard)
    }

    private func setTimelineCursor(_ shape: TimelineCursorShape) {
        switch shape {
        case .standard:
            // Push arrow only on the transition out of a timeline cursor so
            // the manager never fights other controls' cursors (the offset
            // fields' iBeam) while the pointer is elsewhere.
            guard timelineCursorShape != .standard else { return }
            timelineCursorShape = .standard
            NSCursor.arrow.set()
        case .playheadGrab:
            reassertTimelineCursor(NSCursor.openHand, shape: shape)
        case .loopResize:
            reassertTimelineCursor(NSCursor.resizeLeftRight, shape: shape)
        }
    }

    /// AppKit's cursor-rect machinery (the timeline scroll overlay, view
    /// boundary crossings) can quietly reset the cursor to arrow after this
    /// manager sets it, so inside a timeline hot zone the cursor is
    /// re-asserted on every mouse move rather than only on shape transitions.
    private func reassertTimelineCursor(_ cursor: NSCursor, shape: TimelineCursorShape) {
        timelineCursorShape = shape
        if NSCursor.current !== cursor {
            cursor.set()
        }
    }

    private func handleTimelineScroll(_ visibleStart: TimeInterval) {
        guard isComparisonActive else { return }
        controller.scrollTimeline(toVisibleStart: visibleStart)
    }

    private func handleTimelineMagnify(_ magnification: Double, atFraction fraction: Double) {
        guard isComparisonActive else { return }
        controller.magnifyTimeline(by: magnification, atFraction: fraction)
    }

}

private struct LaneDropAnchorView: NSViewRepresentable {
    let view: NSView
    let receiver: LaneReorderDropView
    let target: TrackListDropDelegate

    func makeCoordinator() -> LaneReorderDropView { receiver }
    func makeNSView(context: Context) -> NSView { view }

    func updateNSView(_ nsView: NSView, context: Context) {
        receiver.target = target
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: LaneReorderDropView) {
        coordinator.deactivate()
        coordinator.target = nil
    }
}

/// A native receiver above the visible lane list, installed during a lane drag.
private final class LaneReorderDropView: NSView {
    var target: TrackListDropDelegate?
    private weak var laneList: NSView?
    private var previewToLand: LaneDragPreview?
    private var landedFrame: NSRect?

    var isLanding: Bool { landedFrame != nil }

    func activate(in laneList: NSView) {
        guard let host = laneList.window?.contentView else { return }
        self.laneList = laneList
        frame = host.convert(laneList.visibleRect, from: laneList)
        host.addSubview(self, positioned: .above, relativeTo: nil)
        registerForDraggedTypes([NSPasteboard.PasteboardType(TrackReorderDrag.contentType.identifier)])
    }

    func deactivate() {
        unregisterDraggedTypes()
        removeFromSuperview()
        laneList = nil
        previewToLand = nil
        landedFrame = nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        target?.isReordering == true ? super.hitTest(point) : nil
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        updateGap(for: sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if let event = NSApp.currentEvent { _ = laneList?.autoscroll(with: event) }
        if let host = superview, let laneList {
            let visibleLanes = host.convert(laneList.visibleRect, from: laneList)
            if frame != visibleLanes { frame = visibleLanes }
        }
        return updateGap(for: sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        target?.closeGap()
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let target, let location = dropLocation(for: sender), target.prepareReorder(at: location) else { return false }
        previewToLand = target.landingPreview()
        sender.animatesToDestination = previewToLand != nil
        return true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let target, let laneList, let location = dropLocation(for: sender),
              let slot = target.performReorder(at: location, animatesLanding: previewToLand != nil) else { return false }
        if let preview = previewToLand {
            let destination = preview.landingFrame(for: slot, rowStep: target.rowStep, in: laneList.bounds)
            landedFrame = destination
            sender.enumerateDraggingItems(options: [], for: laneList, classes: [NSPasteboardItem.self], searchOptions: [:]) {
                item, _, _ in preview.place(item, atLaneOrigin: destination.origin)
            }
        }
        return true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        defer { deactivate() }
        if let preview = previewToLand, let landedFrame, let laneList, let host = superview {
            target?.revealLanding(preview, host.convert(landedFrame, from: laneList), host)
        }
    }

    private func updateGap(for sender: any NSDraggingInfo) -> NSDragOperation {
        guard let target, target.isReordering, let location = dropLocation(for: sender) else { return [] }
        target.updateGap(at: location)
        return .move
    }

    private func dropLocation(for sender: any NSDraggingInfo) -> CGPoint? {
        guard let laneList else { return nil }
        let point = laneList.convert(sender.draggingLocation, from: nil)
        return CGPoint(x: point.x - laneList.bounds.minX, y: laneList.bounds.maxY - point.y)
    }
}

/// Where a lane sits during a reorder drag: hidden while it is lifted (the
/// preview stands in for it) and shifted to open the gap. Applied around
/// the equatable lane and strip, never inside them, so a gap move only
/// changes these modifiers and never re-runs a lane or strip body.
private struct ReorderPlacement: ViewModifier {
    var isLifted: Bool
    var offsetY: CGFloat
    var gapGeneration: Int
    var reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .offset(y: offsetY)
            .animation(reduceMotion ? nil : .snappy(duration: 0.26), value: gapGeneration)
            .opacity(isLifted ? 0 : 1)
    }
}

/// The lane strip's text (A2 §8). The title is the version's title tag, else
/// its filename without the extension — milestone 3's version-row rule. The
/// format shows the enabled container, sample rate and bit rate. Blind Listening Mode
/// shows `Track n` and no format, as the pre-A2 info column did.
enum LaneStripText {
    /// Shown in place of the format when the version's file can't be found.
    static let missingFile = "File Not Found"

    static func name(for track: LoadedTrack, index: Int, isBlind: Bool) -> String {
        isBlind ? "Track \(index + 1)" : PlaylistRowText.versionName(tag: track.title, url: track.url)
    }

    static func format(for track: LoadedTrack, isBlind: Bool, fields: Set<TrackMetadataField>) -> String {
        guard !isBlind else { return "" }
        var parts = PlaylistRowText.formatParts(
            fileFormat: track.fileFormatDescription,
            sampleRate: track.sampleRate,
            bitRate: track.bitRate,
            fields: fields
        )
        if fields.contains(.trackLength) {
            let length = PlaylistRowText.duration(track.duration)
            if !length.isEmpty { parts.append(length) }
        }
        return parts.joined(separator: " • ")
    }

    static func toolTip(name: String, details: String, isBlind: Bool, isTruncated: Bool) -> String? {
        guard !isBlind, isTruncated else { return nil }
        return details.isEmpty ? name : "\(name)\n\(details)"
    }
}

/// GarageBand-style playhead grabber: a downward pentagon ("home plate") with a flat, softly
/// rounded top, straight vertical sides through the upper body, then a taper to a small flat tip
/// at the bottom-center. The flat tip matches the 2pt playhead line so the two read as one
/// continuous playhead.
private struct PlayheadHandle: Shape {
    /// Width of the flat bottom tip; sized to the playhead line so they overlap seamlessly.
    var tipWidth: CGFloat = 2
    /// Corner radius of the two flat top corners.
    var topCornerRadius: CGFloat = 2

    func path(in rect: CGRect) -> Path {
        var path = Path()
        // Fraction of the height that stays a straight-sided rectangle before tapering.
        let shoulderY = rect.minY + rect.height * 0.62
        let halfTip = min(tipWidth, rect.width) / 2
        let r = min(topCornerRadius, rect.width / 2)

        // Top edge with rounded top corners.
        path.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.addArc(
            center: CGPoint(x: rect.maxX - r, y: rect.minY + r),
            radius: r, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false
        )
        // Straight right side down to the shoulder, then taper in to the flat tip.
        path.addLine(to: CGPoint(x: rect.maxX, y: shoulderY))
        path.addLine(to: CGPoint(x: rect.midX + halfTip, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX - halfTip, y: rect.maxY))
        // Back up the tapered left side and straight left side.
        path.addLine(to: CGPoint(x: rect.minX, y: shoulderY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addArc(
            center: CGPoint(x: rect.minX + r, y: rect.minY + r),
            radius: r, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false
        )
        path.closeSubpath()
        return path
    }
}

/// A transparent horizontal `NSScrollView` overlay for the timeline. AppKit owns
/// the scroll physics, including native rubber-band bounce, while SwiftUI keeps
/// drawing the waveform from the reported visible time window.
private struct TimelineScrollOverlay: NSViewRepresentable {
    let visibleStart: TimeInterval
    let visibleSpan: TimeInterval
    let contentStart: TimeInterval
    let contentEnd: TimeInterval
    /// Native scroll offset mapped back to the visible timeline start.
    let onScroll: (TimeInterval) -> Void
    let onScrollGestureEnded: () -> Void
    /// Whether the native timeline scroll view is still moving.
    let onScrollActivityChanged: (Bool) -> Void
    /// Pinch: magnification delta, plus the cursor's `0...1` position.
    let onMagnify: (Double, Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onScroll: onScroll, onScrollGestureEnded: onScrollGestureEnded)
    }

    func makeNSView(context: Context) -> TimelineScrollNSView {
        let view = TimelineScrollNSView()
        view.onMagnify = onMagnify
        view.onScrollActivityChanged = onScrollActivityChanged
        view.onScrollGestureEnded = onScrollGestureEnded
        context.coordinator.attach(to: view)
        configure(view)
        return view
    }

    func updateNSView(_ nsView: TimelineScrollNSView, context: Context) {
        nsView.onMagnify = onMagnify
        nsView.onScrollActivityChanged = onScrollActivityChanged
        nsView.onScrollGestureEnded = onScrollGestureEnded
        context.coordinator.onScroll = onScroll
        context.coordinator.onScrollGestureEnded = onScrollGestureEnded
        configure(nsView)
    }

    private func configure(_ scrollView: TimelineScrollNSView) {
        scrollView.configureTimeline(
            visibleStart: visibleStart,
            visibleSpan: visibleSpan,
            contentStart: contentStart,
            contentEnd: contentEnd
        )
    }

    @MainActor
    final class Coordinator: NSObject {
        var onScroll: (TimeInterval) -> Void
        var onScrollGestureEnded: () -> Void
        private weak var scrollView: TimelineScrollNSView?

        init(onScroll: @escaping (TimeInterval) -> Void, onScrollGestureEnded: @escaping () -> Void) {
            self.onScroll = onScroll
            self.onScrollGestureEnded = onScrollGestureEnded
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func attach(to scrollView: TimelineScrollNSView) {
            self.scrollView = scrollView
            scrollView.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(boundsDidChange(_:)),
                name: NSView.boundsDidChangeNotification,
                object: scrollView.contentView
            )
        }

        @objc private func boundsDidChange(_ notification: Notification) {
            guard let scrollView, !scrollView.isApplyingProgrammaticSync else { return }
            let visibleStart = TimelineScrollGeometry.visibleStart(
                scrollOffset: scrollView.contentView.bounds.origin.x,
                contentStart: scrollView.timelineContentStart,
                contentEnd: scrollView.timelineContentEnd,
                visibleSpan: scrollView.timelineVisibleSpan,
                pointsPerSecond: scrollView.timelinePointsPerSecond
            )
            scrollView.noteNativeHorizontalScrollDidMove()
            scrollView.isReportingNativeScroll = true
            onScroll(visibleStart)
            DispatchQueue.main.async { [weak scrollView] in
                scrollView?.isReportingNativeScroll = false
            }
        }
    }
}

final class TimelineScrollNSView: NSScrollView {
    var onMagnify: ((Double, Double) -> Void)?
    var onScrollGestureEnded: (() -> Void)?
    var timelineVisibleStart: TimeInterval = 0
    var onScrollActivityChanged: ((Bool) -> Void)?
    var timelineContentStart: TimeInterval = 0
    var timelineContentEnd: TimeInterval = 0
    var timelineVisibleSpan: TimeInterval = 0
    var timelinePointsPerSecond: Double = 0
    var isReportingNativeScroll = false
    var isApplyingProgrammaticSync = false
    private var lockedScrollAxis: ScrollAxis?
    private var nativeScrollSettleWorkItem: DispatchWorkItem?
    private var isNativeHorizontalScrollActive = false

    private enum ScrollAxis {
        case horizontal
        case vertical
    }

    /// Short debounce after the last native movement so inertial scrolling can
    /// settle before playback auto-follow resumes.
    private static let nativeScrollSettleDelay: TimeInterval = 0.12

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        drawsBackground = false
        hasHorizontalScroller = true
        hasVerticalScroller = false
        horizontalScrollElasticity = .allowed
        verticalScrollElasticity = .none
        usesPredominantAxisScrolling = true
        autohidesScrollers = true
        borderType = .noBorder
        documentView = NSView(frame: .zero)
    }

    override func layout() {
        super.layout()
        synchronizeTimelineGeometry()
    }

    func configureTimeline(
        visibleStart: TimeInterval,
        visibleSpan: TimeInterval,
        contentStart: TimeInterval,
        contentEnd: TimeInterval
    ) {
        timelineVisibleStart = visibleStart
        timelineVisibleSpan = visibleSpan
        timelineContentStart = contentStart
        timelineContentEnd = contentEnd
        synchronizeTimelineGeometry()
    }

    private func synchronizeTimelineGeometry() {
        let viewportWidth = max(bounds.width, 0)
        let viewportHeight = max(bounds.height, 0)
        let contentSpan = max(timelineContentEnd - timelineContentStart, 0)
        let pointsPerSecond = TimelineScrollGeometry.pointsPerSecond(
            viewportWidth: Double(viewportWidth),
            visibleSpan: timelineVisibleSpan
        )
        let documentWidth = TimelineScrollGeometry.documentWidth(
            contentSpan: contentSpan,
            visibleSpan: timelineVisibleSpan,
            viewportWidth: Double(viewportWidth)
        )
        timelinePointsPerSecond = pointsPerSecond

        let documentFrame = NSRect(
            x: 0,
            y: 0,
            width: CGFloat(max(documentWidth, Double(viewportWidth))),
            height: viewportHeight
        )
        if isReportingNativeScroll {
            if documentView?.frame != documentFrame {
                documentView?.frame = documentFrame
            }
            return
        }

        let x = TimelineScrollGeometry.scrollOffset(
            visibleStart: timelineVisibleStart,
            contentStart: timelineContentStart,
            pointsPerSecond: pointsPerSecond
        )
        let needsDocumentFrameUpdate = documentView?.frame != documentFrame
        let needsScrollUpdate = abs(contentView.bounds.origin.x - CGFloat(x)) > 0.5
        guard needsDocumentFrameUpdate || needsScrollUpdate else { return }

        performProgrammaticSync {
            if needsDocumentFrameUpdate {
                documentView?.frame = documentFrame
            }

            guard needsScrollUpdate else { return }
            contentView.scroll(to: NSPoint(x: CGFloat(x), y: 0))
            reflectScrolledClipView(contentView)
        }
    }

    func performProgrammaticSync(_ update: () -> Void) {
        isApplyingProgrammaticSync = true
        update()
        DispatchQueue.main.async { [weak self] in
            self?.isApplyingProgrammaticSync = false
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            nativeScrollSettleWorkItem?.cancel()
            nativeScrollSettleWorkItem = nil
            setNativeHorizontalScrollActive(false)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    // Only claim the events we handle. `NSApp.currentEvent` lets `hitTest`
    // decide per-event: scroll/magnify route to us, everything else (clicks,
    // drags, vertical scroll) falls through to the views below. Scroll gestures
    // are axis-locked until the gesture ends so horizontal movement during an
    // in-flight vertical scroll cannot steal the event stream from the track
    // list's ScrollView.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let scrollerHit = horizontalScrollerHitTest(at: point) {
            return scrollerHit
        }

        guard let event = NSApp.currentEvent else { return nil }
        switch event.type {
        case .magnify, .beginGesture, .endGesture, .smartMagnify:
            return self
        case .scrollWheel:
            if scrollGestureBegan(event) || !scrollGestureHasPhase(event) {
                lockedScrollAxis = nil
            }
            // Do not clear the lock on gesture end here: hitTest can run more
            // than once for the same event (extra passes happen while a field
            // editor is active), and the ended event has zero deltas — a second
            // pass without the lock would return nil and the scroll view would
            // never see the gesture end, leaving the rubber band stretched.
            // `scrollWheel(with:)` clears the lock exactly once per event, and
            // the next gesture's began clears any stale lock anyway.
            return scrollAxis(for: event) == .horizontal ? self : nil
        default:
            return nil
        }
    }

    private func horizontalScrollerHitTest(at point: NSPoint) -> NSView? {
        guard let horizontalScroller else { return nil }
        let pointInSelf = superview.map { convert(point, from: $0) } ?? point
        let pointInScroller = horizontalScroller.convert(pointInSelf, from: self)
        guard horizontalScroller.bounds.contains(pointInScroller) else { return nil }
        let hitView = super.hitTest(point)
        guard hitView === horizontalScroller || hitView?.isDescendant(of: horizontalScroller) == true else {
            return nil
        }
        return hitView
    }

    override func scrollWheel(with event: NSEvent) {
        if scrollGestureBegan(event) || !scrollGestureHasPhase(event) {
            lockedScrollAxis = nil
        }
        super.scrollWheel(with: event)
        if scrollGestureEnded(event) {
            lockedScrollAxis = nil
            onScrollGestureEnded?()
        }
    }

    private func scrollAxis(for event: NSEvent) -> ScrollAxis? {
        if let lockedScrollAxis {
            return lockedScrollAxis
        }

        let horizontalDelta = abs(event.scrollingDeltaX)
        let verticalDelta = abs(event.scrollingDeltaY)
        guard horizontalDelta > 0 || verticalDelta > 0 else { return nil }

        let axis: ScrollAxis = horizontalDelta > verticalDelta ? .horizontal : .vertical
        if scrollGestureInProgress(event) {
            lockedScrollAxis = axis
        }
        return axis
    }

    private func scrollGestureHasPhase(_ event: NSEvent) -> Bool {
        event.phase != [] || event.momentumPhase != []
    }

    private func scrollGestureBegan(_ event: NSEvent) -> Bool {
        event.phase.contains(.began) || event.momentumPhase.contains(.began)
    }

    private func scrollGestureInProgress(_ event: NSEvent) -> Bool {
        let phase = event.momentumPhase != [] ? event.momentumPhase : event.phase
        return phase != [] && !phase.contains(.ended) && !phase.contains(.cancelled)
    }

    private func scrollGestureEnded(_ event: NSEvent) -> Bool {
        event.phase.contains(.ended)
            || event.phase.contains(.cancelled)
            || event.momentumPhase.contains(.ended)
            || event.momentumPhase.contains(.cancelled)
    }

    func noteNativeHorizontalScrollDidMove() {
        nativeScrollSettleWorkItem?.cancel()
        setNativeHorizontalScrollActive(true)

        let workItem = DispatchWorkItem { [weak self] in
            self?.setNativeHorizontalScrollActive(false)
        }
        nativeScrollSettleWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.nativeScrollSettleDelay,
            execute: workItem
        )
    }

    private func setNativeHorizontalScrollActive(_ isActive: Bool) {
        guard isNativeHorizontalScrollActive != isActive else { return }
        isNativeHorizontalScrollActive = isActive
        onScrollActivityChanged?(isActive)
    }

    /// Multiplier applied to the raw trackpad pinch delta. Higher = zoom
    /// changes faster per unit of finger movement.
    private static let zoomSensitivity = 1.5

    override func magnify(with event: NSEvent) {
        let visibleBounds = contentView.bounds
        let width = visibleBounds.width
        guard width > 0 else { return }
        let windowLocation = window?.mouseLocationOutsideOfEventStream ?? event.locationInWindow
        let location = contentView.convert(windowLocation, from: nil)
        let fraction = TimelineScrollGeometry.viewportFraction(
            locationX: Double(location.x),
            visibleOriginX: Double(visibleBounds.origin.x),
            viewportWidth: Double(width)
        )
        onMagnify?(Double(event.magnification) * Self.zoomSensitivity, fraction)
    }
}

struct MainWindowConfigurationView: NSViewRepresentable {
    let configure: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        configureWindow(for: view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        configureWindow(for: view)
    }

    private func configureWindow(for view: NSView) {
        Task { @MainActor in
            guard let window = view.window else { return }
            configure(window)
        }
    }
}

struct InactiveWindowInteractionShield: NSViewRepresentable {
    weak var window: NSWindow?

    func makeNSView(context: Context) -> ShieldView {
        let view = ShieldView()
        view.targetWindow = window
        return view
    }

    func updateNSView(_ view: ShieldView, context: Context) {
        view.targetWindow = window
    }

    final class ShieldView: NSView {
        weak var targetWindow: NSWindow?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard !Self.shouldPassThrough(event: NSApp.currentEvent) else { return nil }
            return super.hitTest(point)
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            !Self.shouldPassThrough(event: event)
        }

        override func mouseDown(with event: NSEvent) {
            activateWindow()
        }

        override func rightMouseDown(with event: NSEvent) {
            activateWindow()
        }

        override func otherMouseDown(with event: NSEvent) {
            activateWindow()
        }

        override func scrollWheel(with event: NSEvent) {
            activateWindow()
        }

        private func activateWindow() {
            NSApp.activate(ignoringOtherApps: true)
            (targetWindow ?? window)?.makeKeyAndOrderFront(nil)
        }

        private static func shouldPassThrough(event: NSEvent?) -> Bool {
            event?.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) == true
        }
    }
}

/// Dims a mode's content (control bar, list or lanes, bottom bar) while the
/// main window is in the background, like an inactive AppKit window. Both
/// modes use it; the cover above them stays at full colour.
struct WindowActivityAppearanceModifier: ViewModifier {
    let isActive: Bool

    func body(content: Content) -> some View {
        content
            .saturation(isActive ? 1.0 : 0.6)
            .opacity(isActive ? 1.0 : 0.58)
            .overlay {
                if !isActive {
                    Color(nsColor: .windowBackgroundColor)
                        .opacity(0.16)
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.12), value: isActive)
    }
}

extension View {
    func windowActivityAppearance(isActive: Bool) -> some View {
        modifier(WindowActivityAppearanceModifier(isActive: isActive))
    }
}


private struct IntegerInputField: NSViewRepresentable {
    @Binding var value: Int
    let configuration: NumericControlConfiguration
    var font: NSFont = .systemFont(ofSize: NSFont.smallSystemFontSize)
    var onFocusChange: (Bool) -> Void = { _ in }
    /// The text while it is being edited (typed or stepped), and `nil` when
    /// editing ends, so a host can size itself to what is being typed.
    var onEditingTextChange: (String?) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            value: $value,
            configuration: configuration
        )
    }

    func makeNSView(context: Context) -> NSTextField {
        let textField = NumericInputTextField(frame: .zero)
        textField.alignment = .right
        // Borderless and transparent so the field blends into the composite
        // offset box that surrounds it; the box supplies the border.
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = font
        textField.delegate = context.coordinator
        textField.stringValue = "\(value)"
        textField.onFocusChange = onFocusChange
        return textField
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.updateBinding($value)
        context.coordinator.configuration = configuration
        context.coordinator.onEditingTextChange = onEditingTextChange
        (nsView as? NumericInputTextField)?.onFocusChange = onFocusChange
        let clamped = configuration.clamped(value)
        if clamped != value {
            DispatchQueue.main.async {
                self.value = clamped
            }
        }
        if !context.coordinator.isEditing, nsView.currentEditor() == nil {
            context.coordinator.refreshCommittedValue(clamped)
            if nsView.stringValue != "\(clamped)" {
                nsView.stringValue = "\(clamped)"
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        @Binding private var value: Int
        var configuration: NumericControlConfiguration
        private var editState: NumericControlEditState
        private(set) var isEditing = false
        private var isCancellingEdit = false
        var onEditingTextChange: (String?) -> Void = { _ in }

        init(
            value: Binding<Int>,
            configuration: NumericControlConfiguration
        ) {
            _value = value
            self.configuration = configuration
            editState = NumericControlEditState(committedValue: value.wrappedValue)
        }

        @MainActor
        func controlTextDidBeginEditing(_ obj: Notification) {
            beginEditing(displayedText: (obj.object as? NSTextField)?.stringValue ?? "\(value)")
        }

        private func beginEditing(displayedText: String) {
            guard !isEditing else { return }
            editState.beginEditing(
                displayedText: displayedText,
                fallbackValue: value,
                configuration: configuration
            )
            isEditing = true
            isCancellingEdit = false
        }

        @MainActor
        func control(_ control: NSControl, textShouldEndEditing fieldEditor: NSText) -> Bool {
            if isEditing && !isCancellingEdit {
                editState.updatePendingText(fieldEditor.string)
            }
            return true
        }

        @MainActor
        func controlTextDidEndEditing(_ obj: Notification) {
            guard let textField = obj.object as? NSTextField else { return }
            defer {
                isEditing = false
                isCancellingEdit = false
                onEditingTextChange(nil)
            }
            if isCancellingEdit {
                _ = editState.cancelledValue()
            } else if editState.pendingText != nil {
                let committedValue = editState.commitPendingText(fallbackValue: value, configuration: configuration)
                value = committedValue
                textField.stringValue = "\(committedValue)"
                return
            }
            textField.stringValue = "\(configuration.clamped(value))"
        }

        @MainActor
        func controlTextDidChange(_ obj: Notification) {
            guard let textField = obj.object as? NSTextField else { return }
            let text = (textField.currentEditor() as? NSTextView)?.string ?? textField.stringValue
            editState.updatePendingText(text)
            onEditingTextChange(text)
        }

        func updateBinding(_ binding: Binding<Int>) {
            _value = binding
        }

        func refreshCommittedValue(_ value: Int) {
            editState.refreshCommittedValue(value)
        }

        @MainActor
        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveUpAndModifySelection(_:)),
                 #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveDownAndModifySelection(_:)):
                beginEditing(displayedText: (control as? NSTextField)?.stringValue ?? "\(value)")
                let movesUp = commandSelector == #selector(NSResponder.moveUp(_:))
                    || commandSelector == #selector(NSResponder.moveUpAndModifySelection(_:))
                let steppedValue = editState.stepEditingText(
                    currentText: textView.string,
                    fallbackValue: value,
                    configuration: configuration,
                    direction: movesUp ? 1 : -1,
                    largeStep: NumericControlConfiguration.isLargeStepCommand(commandSelector)
                )
                textView.insertText(
                    "\(steppedValue)",
                    replacementRange: NSRange(location: 0, length: textView.string.utf16.count)
                )
                return true
            case #selector(NSResponder.insertNewline(_:)):
                control.window?.makeFirstResponder(nil)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                isCancellingEdit = true
                control.window?.makeFirstResponder(nil)
                return true
            default:
                return false
            }
        }
    }

    private final class NumericInputTextField: NSTextField {
        /// Reports focus so the composite box wrapping this borderless field can
        /// draw its own highlight (the field's native focus ring is disabled).
        var onFocusChange: ((Bool) -> Void)?

        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted {
                onFocusChange?(true)
            }
            return accepted
        }

        override func textDidEndEditing(_ notification: Notification) {
            super.textDidEndEditing(notification)
            onFocusChange?(false)
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard NumericInputKeyEquivalentPolicy.routesToFieldEditor(event: event),
                  let fieldEditor = currentEditor() as? NSTextView
            else {
                return super.performKeyEquivalent(with: event)
            }

            fieldEditor.interpretKeyEvents([event])
            return true
        }
    }
}

/// One lane's visuals — the active tint and the waveform lane — as a
/// standalone, `Equatable` value view (`.equatable()` at the call site).
///
/// The whole point is isolation: a zoom step re-runs the container body and a
/// reorder gap move bumps parent `@State`, but the container only reconstructs
/// these cheap values and runs `==` per lane. Unless a *compared* input
/// changed, SwiftUI skips this body. Three things are deliberately kept OUT of
/// the compared surface so they can update without re-running the body:
///   - the per-scroll-event lane slide AND the zoom-varying lane window
///     (window bounds + tick guides), both handled inside the `LaneView` leaf
///     (which reads `controller.visibleStart` and `viewportStore` itself), so
///     scroll and zoom re-run only that fixed-frame leaf, not the row;
///   - the reorder gap `offset(y:)`/`opacity`/animation, applied by the
///     container around this view (`ReorderPlacement`).
/// `laneHeight` changes only on window resize or when versions are added or
/// removed. `controller` and `viewportStore` are stored but excluded from `==`.
///
/// The lane's info strip is a separate layer (`LaneStripView`) above the
/// lanes' gesture surface, so its controls take clicks; this view never
/// hit-tests.
private struct TrackRowView: View, Equatable {
    var trackStart: TimeInterval
    var trackDuration: TimeInterval
    /// Nil while blind listening (so progress can't leak identity) or before
    /// generation starts. Array `==` short-circuits on shared storage, so the
    /// common case is O(1).
    var waveform: Waveform?
    var isActive: Bool
    var isBlind: Bool
    var isMissing: Bool
    /// Changes only on a rejection edit, never on scroll or zoom.
    var isRejected: Bool
    /// Whether this lane may rasterize (it intersects the vertical viewport
    /// ± overscan). Culled lanes draw nothing.
    var isRenderable: Bool
    /// The drawn lane, without its divider.
    var laneHeight: CGFloat
    /// Drawn width of the 2× lane window. Geometry-driven (2× the lane
    /// width), so it changes on window resize but NOT on zoom — safe as an
    /// equatable input.
    var wideWidth: CGFloat
    var showsDebugLabel: Bool

    /// References forwarded to the lane leaf; never read in this body. The
    /// zoom-varying window/ticks live in `viewportStore` (observed only by the
    /// leaf), so they can't be equatable inputs here — see `LaneViewport`.
    var controller: PlaybackController
    var viewportStore: LaneViewportStore

    nonisolated static func == (lhs: TrackRowView, rhs: TrackRowView) -> Bool {
        lhs.trackStart == rhs.trackStart
            && lhs.trackDuration == rhs.trackDuration
            && lhs.waveform == rhs.waveform
            && lhs.isActive == rhs.isActive
            && lhs.isBlind == rhs.isBlind
            && lhs.isMissing == rhs.isMissing
            && lhs.isRejected == rhs.isRejected
            && lhs.isRenderable == rhs.isRenderable
            && lhs.laneHeight == rhs.laneHeight
            && lhs.wideWidth == rhs.wideWidth
            && lhs.showsDebugLabel == rhs.showsDebugLabel
    }

    var body: some View {
        let presentation = LanePresentation(isBlind: isBlind, isMissing: isMissing, isRejected: isRejected)
        // The lane is a self-observing leaf: it reads the shared viewport
        // (zoom) and the live scroll position (`shiftX`) itself, so zoom and
        // scroll re-run only this fixed-frame leaf, never the row body. Its
        // frame is `wideWidth × laneHeight` (both fixed on zoom), so its
        // re-runs never propagate layout up into the VStack.
        LaneView(
            controller: controller,
            viewportStore: viewportStore,
            waveform: waveform,
            isActive: isActive,
            presentation: presentation,
            isRenderable: isRenderable,
            trackStart: trackStart,
            trackDuration: trackDuration,
            wideWidth: wideWidth,
            laneHeight: laneHeight,
            showsDebugLabel: showsDebugLabel
        )
        // The 0:00 marker and a tick guide land on the lane's first point
        // whenever the timeline starts at 0:00; the active tint shows there.
        .mask(TimelineLeadingEdgeMask())
        .frame(height: laneHeight)
        // Rejected and missing lanes (culling §5.4, §9.1): neutral hatching
        // across the whole lane, fixed in place (it never scrolls or zooms).
        .background {
            if presentation.showsNeutralHatch { LaneHatching() }
        }
        // Active lane (A2 §8): a primary tint, with no leading accent bar. It
        // stays on an active rejected lane.
        .background(isActive ? Theme.activeLaneFill : Color.clear)
        .allowsHitTesting(false)
    }
}

/// A lane's info strip (A2 §8): a band across the top of the lane, in the
/// space above the waveform, holding the index badge, the version's title
/// and format, and its offset field. The band (canvas option F,
/// `Theme.laneStripBand`) fills the strip's full width and height and
/// brightens while the pointer is anywhere over the strip, marking where a
/// click switches tracks and a drag starts; the badge and the offset field
/// sit the same 8 pt in from each edge. Every input is per-track static
/// data — nothing varies with scroll or zoom — so, like `TrackRowView`, it
/// is an equatable value (`.equatable()` at the call site) and its closures
/// are excluded from `==`.
///
/// It sits above the lanes' gesture surface; the playhead line draws over
/// it, with keylines in the band's colour where it crosses
/// (`PlayheadKeyline`). The whole strip is the drag source (a click selects
/// the lane, a drag reorders it) except the offset field, which takes its
/// own clicks; the waveform below seeks and selects loops.
private struct LaneStripView: View, Equatable {
    var index: Int
    var trackID: SessionTrack.ID
    var fileURL: URL
    var name: String
    var format: String
    var offsetMs: Int
    var isActive: Bool
    var isBlind: Bool
    var isMissing: Bool
    /// Changes only on a rejection edit, never on scroll or zoom.
    var isRejected: Bool
    var isOffsetFocused: Bool
    /// The pointer is over the strip: its band brightens.
    var isHovered: Bool
    var offsetConfiguration: NumericControlConfiguration
    var indexBadgeAppearance: IndexBadgeAppearance
    var showsDebugLabel: Bool
    var width: CGFloat

    var menuActions: LaneStripMenuActions
    var onHoverChange: (Bool) -> Void
    var onSelect: () -> Void
    var onSetOffsetMs: (Int) -> Void
    var onResetAllOffsets: () -> Void = {}
    var onOffsetFocusChange: (Bool) -> Void
    var onDragBegan: (LaneDragPreview?) -> Void
    var onDragEnded: (NSView, NSPoint, NSDragOperation) -> Void
    var makeDragImage: ((NSView) -> NSImage?)?

    @State private var isInfoTruncated = false

    /// Gap between the badge, title and format, and before the offset field.
    static let spacing: CGFloat = 6
    /// The badge sits as far in from the lane's leading edge as the offset
    /// field does from its trailing edge (canvas option F).
    static let leadingInset: CGFloat = 8
    static let trailingInset: CGFloat = 8
    static let titleFontSize: CGFloat = 11.5
    static let formatFontSize: CGFloat = 10

    nonisolated static func == (lhs: LaneStripView, rhs: LaneStripView) -> Bool {
        lhs.index == rhs.index
            && lhs.trackID == rhs.trackID
            && lhs.fileURL == rhs.fileURL
            && lhs.name == rhs.name
            && lhs.format == rhs.format
            && lhs.offsetMs == rhs.offsetMs
            && lhs.isActive == rhs.isActive
            && lhs.isBlind == rhs.isBlind
            && lhs.isMissing == rhs.isMissing
            && lhs.isRejected == rhs.isRejected
            && lhs.isOffsetFocused == rhs.isOffsetFocused
            && lhs.isHovered == rhs.isHovered
            && lhs.offsetConfiguration == rhs.offsetConfiguration
            && lhs.indexBadgeAppearance == rhs.indexBadgeAppearance
            && lhs.showsDebugLabel == rhs.showsDebugLabel
            && lhs.width == rhs.width
    }

    var body: some View {
        HStack(spacing: Self.spacing) {
            identity
                .padding(.leading, Self.leadingInset)
                .frame(height: CompareLaneLayout.stripFrameHeight)

            Spacer(minLength: 0)

            if !isBlind {
                LaneOffsetField(
                    offsetMs: offsetMs,
                    isFocused: isOffsetFocused,
                    configuration: offsetConfiguration,
                    isDragPreview: makeDragImage == nil,
                    onSetOffsetMs: onSetOffsetMs,
                    onResetAllOffsets: onResetAllOffsets,
                    onFocusChange: onOffsetFocusChange
                )
            }
        }
        .padding(.trailing, Self.trailingInset)
        // Centred between the divider above the lane and the waveform.
        .frame(height: CompareLaneLayout.stripFrameHeight)
        // The band's hover comes from an AppKit tracking area across the
        // whole strip, which never takes a click.
        .background {
            Rectangle()
                .fill(Theme.laneStripBand(isActive: isActive, isHovered: isHovered))
                .overlay {
                    if makeDragImage != nil { HoverSensor(onHover: onHoverChange) }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        // Drag anywhere on the strip but the offset field to reorder, or out
        // of the window to copy the version's audio file onto Finder /
        // another app / another Takes window. A plain click makes the lane
        // active. The playhead line and the loop edges sit above and take
        // their own clicks where they cross it.
        .background {
            if let makeDragImage {
                TrackRowDragSource(
                    fileURL: fileURL,
                    trackID: trackID,
                    toolTip: LaneStripText.toolTip(
                        name: name, details: isMissing ? LaneStripText.missingFile : format,
                        isBlind: isBlind, isTruncated: isInfoTruncated
                    ),
                    onSelect: onSelect,
                    onDragBegan: onDragBegan,
                    onDragEnded: onDragEnded,
                    makeDragImage: makeDragImage
                )
            }
        }
        .componentDebugLabel("Lane Strip", enabled: showsDebugLabel, color: .green)
        .onPreferenceChange(LaneStripTruncation.self) { isInfoTruncated = $0 }
        .frame(
            height: makeDragImage == nil ? CompareLaneLayout.stripFrameHeight : CompareLaneLayout.laneHeight,
            alignment: .top
        )
        .overlay {
            if makeDragImage != nil {
                LaneContextMenu(actions: menuActions)
                    .accessibilityHidden(true)
            }
        }
    }

    /// Badge, title and format. Their own hit testing is off so their clicks
    /// reach the drag source behind them. The title outranks the format, so
    /// the format truncates first; titles truncate in the middle (§13).
    private var identity: some View {
        HStack(spacing: Self.spacing) {
            // A rejected lane's broken heart replaces its index (culling §9.1);
            // blind listening shows it too: it says only that this lane was
            // rejected, never which file it is.
            if isRejected {
                RejectionBadgeView(side: TrackIndexBadgeView.side)
            } else {
                TrackIndexBadgeView(index: index, isActive: isActive, appearance: indexBadgeAppearance)
            }

            Text(name)
                .font(.system(size: Self.titleFontSize, weight: .semibold))
                .foregroundStyle(isDimmed ? AnyShapeStyle(Color(nsColor: PlaylistRowPalette.dimmedTitle)) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .truncationMode(.middle)
                .modifier(ReportLaneStripTruncation())
                .layoutPriority(1)

            if isMissing {
                // In place of the format, blind or not: the lane is silent.
                Label(LaneStripText.missingFile, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: Self.formatFontSize))
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(Color(nsColor: PlaylistRowPalette.warningFill))
                    .lineLimit(1)
                    .modifier(ReportLaneStripTruncation())
            } else if !format.isEmpty {
                Text(format)
                    .font(.system(size: Self.formatFontSize))
                    .foregroundStyle(isDimmed ? AnyShapeStyle(Color(nsColor: PlaylistRowPalette.dimmedDetail)) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .modifier(ReportLaneStripTruncation())
            }
        }
        .allowsHitTesting(false)
    }

    /// Rejected and missing lanes dim their strip alike, as the playlist does.
    private var isDimmed: Bool { isRejected || isMissing }
}

private enum LaneStripTruncation: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

private struct ReportLaneStripTruncation: ViewModifier {
    func body(content: Content) -> some View {
        content.overlay {
            GeometryReader { displayed in
                content.fixedSize(horizontal: true, vertical: false)
                    .hidden()
                    .background {
                        GeometryReader { full in
                            Color.clear.preference(key: LaneStripTruncation.self, value: displayed.size.width < full.size.width)
                        }
                    }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// The rejection indicator in a lane strip: the playlist's broken heart
/// (`RejectedMark`), in place of the lane's index badge.
struct RejectionBadgeView: View {
    var side: CGFloat

    var body: some View {
        Image(nsImage: RejectedMark.image(size: side))
            .frame(width: side, height: side)
            .accessibilityLabel(PlaylistRowText.rejectedAccessibilityValue)
    }
}

/// Chooses what fills the waveform band and whether the lane has a neutral
/// hatch behind it.
enum LanePresentation: Equatable {
    case waveform
    case rejectedWaveform
    case blindHatch
    case neutralHatch

    init(isBlind: Bool, isMissing: Bool, isRejected: Bool) {
        if isMissing || (isBlind && isRejected) {
            self = .neutralHatch
        } else if isBlind {
            self = .blindHatch
        } else if isRejected {
            self = .rejectedWaveform
        } else {
            self = .waveform
        }
    }

    var showsNeutralHatch: Bool { self == .neutralHatch || self == .rejectedWaveform }
}

/// Rejected and missing lanes' hatching (culling §9.1): thin neutral
/// stripes, 2 pt on and 6 pt off, across the whole lane.
struct LaneHatching: View {
    static let stripeWidth: CGFloat = 2
    static let period: CGFloat = 8

    var body: some View {
        Canvas { context, size in
            context.fill(Self.stripes(in: size), with: .color(Color(nsColor: Theme.laneHatch)))
        }
        .accessibilityHidden(true)
    }

    /// Parallelogram stripes running top-left to bottom-right, one every
    /// `period` along the x axis, covering `size`.
    static func stripes(
        in size: CGSize, stripeWidth: CGFloat = Self.stripeWidth, period: CGFloat = Self.period
    ) -> Path {
        var path = Path()
        let height = size.height
        var x = -height
        while x < size.width {
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x + stripeWidth, y: 0))
            path.addLine(to: CGPoint(x: x + stripeWidth + height, y: height))
            path.addLine(to: CGPoint(x: x + height, y: height))
            path.closeSubpath()
            x += period
        }
        return path
    }
}

/// The lane strip's offset field (A2 §8): `0 ms` in a 17 pt box that grows
/// and shrinks with the number, as it is typed too. Typed entry, clamping and
/// ↑/↓ stepping (⇧ for large steps) come from `IntegerInputField`;
/// double-clicking "ms" resets the offset to zero. While
/// it edits, its field editor is the first responder, so
/// `GlobalShortcutFocusPolicy` keeps the global shortcuts off, and a click
/// anywhere else ends the edit (`NumericControlFocusPolicy`).
struct LaneOffsetField: View {
    var offsetMs: Int
    var isFocused: Bool
    var configuration: NumericControlConfiguration
    var isDragPreview = false
    var onSetOffsetMs: (Int) -> Void
    var onResetAllOffsets: () -> Void = {}
    var onFocusChange: (Bool) -> Void

    /// The text while the field is being edited, so the box grows and shrinks
    /// with what is typed; nil otherwise, when it fits the committed value.
    @State private var editingText: String?
    /// The pointer is over the box: the "Offset" label shows to its left.
    @State private var isHovered = false

    static let height: CGFloat = 17
    static let cornerRadius: CGFloat = 4
    static let horizontalPadding: CGFloat = 5
    static let labelSpacing: CGFloat = 4
    static let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)

    /// The field's width for `text`: what a borderless text-field cell in the
    /// field's font needs to show it whole (its insets included), plus a point
    /// for the caret. Empty text keeps one digit's room.
    @MainActor
    static func fieldWidth(for text: String) -> CGFloat {
        measuringCell.stringValue = text.isEmpty ? "0" : text
        return ceil(measuringCell.cellSize.width) + 1
    }

    @MainActor
    private static let measuringCell: NSTextFieldCell = {
        let cell = NSTextFieldCell(textCell: "")
        cell.isBordered = false
        cell.drawsBackground = false
        cell.font = font
        return cell
    }()

    var body: some View {
        HStack(spacing: Self.labelSpacing) {
            // Hovering the box names it. The label takes room in the strip's
            // row rather than drawing over it, so a long title or format
            // truncates to make space instead of running under the label.
            if isHovered {
                Text("Offset")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            box
                .overlay {
                    if !isDragPreview { HoverSensor { isHovered = $0 } }
                }
        }
        .fixedSize()
    }

    private var box: some View {
        let binding = Binding(
            get: { offsetMs },
            set: { onSetOffsetMs($0) }
        )
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        return HStack(spacing: 3) {
            if isDragPreview {
                Text("\(offsetMs)")
                    .font(Font(Self.font))
                    .frame(width: Self.fieldWidth(for: "\(offsetMs)"), alignment: .trailing)
            } else {
                IntegerInputField(
                    value: binding,
                    configuration: configuration,
                    font: Self.font,
                    onFocusChange: onFocusChange,
                    onEditingTextChange: { editingText = $0 }
                )
                .frame(width: Self.fieldWidth(for: editingText ?? "\(offsetMs)"))
                .accessibilityLabel("Offset in milliseconds")
            }

            Text("ms")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    // Option-double-click resets every lane's offset.
                    if NSEvent.modifierFlags.contains(.option) {
                        onResetAllOffsets()
                    } else {
                        binding.wrappedValue = 0
                    }
                }
                .accessibilityLabel("Offset units")
                .accessibilityHint("Double click to reset offset to zero milliseconds. Option-double-click resets all offsets.")
        }
        .padding(.horizontal, Self.horizontalPadding)
        .frame(height: Self.height)
        .background { shape.fill(Theme.laneOffsetFieldFill) }
        // Focused: the hairline gives way to a solid ring in the app's
        // indigo, plus a soft matching glow so the live field is unmissable.
        .overlay {
            shape.strokeBorder(
                isFocused ? Theme.primary : Theme.laneOffsetFieldBorder,
                lineWidth: isFocused ? 1.5 : 1
            )
        }
        .shadow(color: isFocused ? Theme.primary.opacity(0.55) : .clear, radius: 3)
        .animation(.easeOut(duration: 0.12), value: isFocused)
        .fixedSize()
    }
}

/// Reports the pointer entering and leaving its frame through an AppKit
/// tracking area, and never takes a click, so it can sit over controls —
/// an AppKit text field among them, where SwiftUI hover is unreliable —
/// without stealing their events.
struct HoverSensor: NSViewRepresentable {
    var trackingActivity: NSTrackingArea.Options = .activeInKeyWindow
    var onHover: (Bool) -> Void

    func makeNSView(context: Context) -> HoverSensorView {
        HoverSensorView(trackingActivity: trackingActivity)
    }

    func updateNSView(_ view: HoverSensorView, context: Context) {
        view.onHover = onHover
    }

    final class HoverSensorView: NSView {
        var onHover: ((Bool) -> Void)?
        private var isInside = false
        private let trackingActivity: NSTrackingArea.Options

        init(trackingActivity: NSTrackingArea.Options) {
            self.trackingActivity = trackingActivity
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, trackingActivity, .inVisibleRect],
                owner: self
            ))
        }

        override func mouseEntered(with event: NSEvent) { setInside(true) }
        override func mouseExited(with event: NSEvent) { setInside(false) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { setInside(false) }
        }

        private func setInside(_ inside: Bool) {
            guard inside != isInside else { return }
            isInside = inside
            onHover?(inside)
        }
    }
}

/// Shared, self-observing source for the zoom-varying lane window (window
/// bounds + tick guides). Only the lane leaves read it, so a zoom step (which
/// changes every field) re-runs those N fixed-frame leaves instead of every
/// row body — the WP-6 fix. The container writes it via an equality-guarded
/// `.onChange` on the computed `LaneViewport`.
@MainActor
@Observable
final class LaneViewportStore {
    var viewport: ContentView.LaneViewport = .empty
}

/// Masks the first point of the ruler and the lanes, so a notch, tick guide
/// or 0:00 marker that lands exactly on the window's left edge isn't drawn
/// as a stray line there (it does whenever the timeline starts at 0:00 and
/// is zoomed to fit). Lines one point in from the edge draw as usual, and the
/// transparent strip reveals the surface below, active-lane tint included.
private struct TimelineLeadingEdgeMask: View {
    /// The masked strip at the leading edge.
    static let width: CGFloat = 1

    var body: some View {
        HStack(spacing: 0) {
            Color.clear
                .frame(width: Self.width)
            Color.white
        }
    }
}

/// One lane: the pre-rendered waveform window, positioned for the live scroll
/// (`shiftX`) and drawn from the shared zoom-varying window (`viewportStore`).
///
/// A self-observing leaf. It reads `viewportStore.viewport` (zoom / grid
/// boundary) and `controller.visibleStart`/`visibleSpan` (per scroll event),
/// so both zoom and scroll re-run only this body — never the equatable row
/// around it. Its outer frame is `wideWidth × laneHeight`, both fixed on zoom
/// AND scroll, so a re-run never propagates layout up into the VStack; the
/// waveform moves purely by transforms inside that fixed frame.
/// `WaveformLaneView` stays `.equatable()`, so its Canvas redraws only when the
/// window actually changes (boundary or zoom), not on an intra-window scroll.
private struct LaneView: View {
    var controller: PlaybackController
    var viewportStore: LaneViewportStore
    // Per-row, zoom-invariant inputs (captured when the row body last ran).
    var waveform: Waveform?
    var isActive: Bool
    var presentation: LanePresentation
    var isRenderable: Bool
    var trackStart: TimeInterval
    var trackDuration: TimeInterval
    var wideWidth: CGFloat
    var laneHeight: CGFloat
    var showsDebugLabel: Bool

    var body: some View {
        let viewport = viewportStore.viewport
        // Matches `makeLaneViewport`: `shiftX` maps the live scroll position
        // into the visible (half-window) width.
        let span = max(controller.visibleSpan, 0.001)
        let waveformWidth = wideWidth / 2
        let shiftX = CGFloat((controller.visibleStart - viewport.windowStart) / span) * waveformWidth
        Color.clear
            .frame(height: laneHeight)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .topLeading) {
                WaveformLaneView(
                    width: wideWidth,
                    height: laneHeight,
                    waveform: waveform,
                    presentation: presentation,
                    isActive: isActive,
                    isRenderable: isRenderable,
                    trackStart: trackStart,
                    trackDuration: trackDuration,
                    visibleStart: viewport.windowStart,
                    visibleSpan: viewport.windowSpan,
                    majorTickXs: viewport.majorTickXs,
                    zeroTickX: viewport.zeroTickX,
                    showsDebugLabel: showsDebugLabel
                )
                .equatable()
                .frame(width: wideWidth, height: laneHeight)
                .offset(x: -shiftX)
            }
            .clipped()
    }
}

/// The timeline header ruler — moving time labels and tick notches. It
/// legitimately redraws on every scroll event (it IS the moving ruler), so it
/// is a self-observing leaf: only this view's body reads the visible window,
/// and the header/section around it stays untouched per event.
private struct TimelineHeaderRulerView: View {
    var controller: PlaybackController
    var width: CGFloat
    var targetMarkerCount: Int
    /// Minimum on-screen spacing (points) between minor ticks before they are hidden.
    var minorTickMinSpacing: Double
    var headerHeight: CGFloat

    // Ruler notches hang from the bottom edge toward the lanes (A2 §8): major
    // (labeled) notches 19 pt, minor 8 pt (v2.9.0's heights). Labels sit
    // 4 pt right of their notch with their digits' tops level with its top;
    // the playhead grabber may overlap them. Geometry lives in
    // `TimelineRulerMetrics`.
    private var tickColor: Color { Theme.timelineRulerTick }

    var body: some View {
        let visibleStart = controller.visibleStart
        let visibleEnd = controller.visibleEnd
        let rulerStart = max(visibleStart, controller.session.timelineStart)
        let rulerEnd = min(visibleEnd, controller.session.timelineEnd)
        let ruler = TimelineHeaderMarker.ruler(
            timelineStart: rulerStart,
            timelineEnd: rulerEnd,
            targetMarkerCount: targetMarkerCount,
            // Keep the just-off-screen major tick so its label clips at the left edge while scrolling
            // rather than blinking out (mirrors the right-edge clipping in TimelineHeaderLabelLayout).
            leadingMajorTicks: 1
        )

        // Drop minor ticks once they would pack closer than this; keeps the ruler from turning into
        // a gray blur at narrow widths or high subdivision counts.
        let visibleSpan = visibleEnd - visibleStart
        let minorSpacing = visibleSpan > 0 ? ruler.minorInterval / visibleSpan * Double(width) : 0
        let showMinorTicks = minorSpacing >= minorTickMinSpacing

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(.background.opacity(0.01))

            if ruler.majorTicks.isEmpty {
                Text("00:00")
                    .font(TimelineRulerMetrics.labelFont)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .frame(height: TimelineRulerMetrics.labelHeight)
                    .padding(.leading, 8)
                    .padding(.top, TimelineRulerMetrics.labelTopInset)
            } else {
                if showMinorTicks {
                    ForEach(ruler.minorTicks, id: \.self) { tickTime in
                        minorTick(at: tickTime, visibleStart: visibleStart, visibleEnd: visibleEnd)
                    }
                }
                ForEach(ruler.majorTicks, id: \.time) { marker in
                    majorMarker(marker, visibleStart: visibleStart, visibleEnd: visibleEnd)
                }
            }
        }
        .clipped()
        .accessibilityLabel("Timeline")
    }

    private func xPosition(for time: TimeInterval, visibleStart: TimeInterval, visibleEnd: TimeInterval) -> CGFloat {
        CGFloat(
            TransportMapping.normalizedPosition(
                globalTime: time,
                timelineStart: visibleStart,
                timelineEnd: visibleEnd
            )
        ) * width
    }

    private func minorTick(at time: TimeInterval, visibleStart: TimeInterval, visibleEnd: TimeInterval) -> some View {
        notch(at: xPosition(for: time, visibleStart: visibleStart, visibleEnd: visibleEnd),
              height: TimelineRulerMetrics.minorTickHeight)
            .accessibilityHidden(true)
    }

    private func majorMarker(_ marker: TimelineHeaderMarker, visibleStart: TimeInterval, visibleEnd: TimeInterval) -> some View {
        let tickX = xPosition(for: marker.time, visibleStart: visibleStart, visibleEnd: visibleEnd)
        let labelWidth: CGFloat = 60

        return ZStack(alignment: .topLeading) {
            if let labelOrigin = TimelineRulerMetrics.labelOrigin(tickX: tickX, rulerWidth: width) {
                Text(marker.label)
                    .font(TimelineRulerMetrics.labelFont)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    // Natural height, so the short line below doesn't shrink
                    // the type through the scale factor.
                    .fixedSize(horizontal: false, vertical: true)
                    // A 10 pt line, as the canvas draws it: the 10 pt type's
                    // natural line (about 12 pt) is centred on it, and the
                    // inset puts the digits' tops level with the notch's.
                    .frame(width: labelWidth, height: TimelineRulerMetrics.labelHeight, alignment: .leading)
                    .offset(x: labelOrigin.x, y: labelOrigin.y)
            }

            notch(at: tickX, height: TimelineRulerMetrics.majorTickHeight)
        }
        .frame(width: width, height: headerHeight, alignment: .topLeading)
        .accessibilityLabel(marker.label)
    }

    /// A notch hanging from the ruler's bottom edge.
    private func notch(at x: CGFloat, height: CGFloat) -> some View {
        let frame = TimelineRulerMetrics.tickFrame(x: x, height: height, rulerHeight: headerHeight)
        return Rectangle()
            .fill(tickColor)
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
            .frame(width: width, height: headerHeight, alignment: .topLeading)
    }
}

/// Leaf wrapper for the scroll/magnify event overlay: it must be fed the live
/// scroll position (its event math depends on it), so it alone re-runs per
/// scroll event — one cheap representable update — instead of the section that
/// mounts it.
private struct TimelineScrollOverlayLeaf: View {
    var controller: PlaybackController
    var onScroll: (TimeInterval) -> Void
    var onScrollGestureEnded: () -> Void
    var onMagnify: (Double, Double) -> Void

    var body: some View {
        TimelineScrollOverlay(
            visibleStart: controller.visibleStart,
            visibleSpan: max(controller.visibleSpan, 0.001),
            contentStart: controller.session.timelineStart,
            contentEnd: controller.session.timelineEnd,
            onScroll: onScroll,
            onScrollGestureEnded: onScrollGestureEnded,
            onScrollActivityChanged: { controller.setTimelineScrollActive($0) },
            onMagnify: onMagnify
        )
    }
}

/// Leaf around `TimelinePlayheadVisual` so only this body — a single
/// representable update re-seating the CALayer tween — re-runs when the
/// visible window or a transport anchor changes, not the whole section
/// overlay. The CALayer system itself is untouched: steady playback still
/// costs zero main-thread work between anchor events.
private struct TimelinePlayheadOverlayView: View {
    var controller: PlaybackController
    var part: PlayheadPart
    /// While a playhead drag is in flight: the preview x across the lanes.
    var playheadDragX: CGFloat?
    var waveformWidth: CGFloat
    /// The grabber's overlay spans the section; the line's spans the lanes.
    var height: CGFloat
    /// The keylines part's keylines, one per lane strip; empty for the others.
    var strips: [PlayheadStripBacking] = []
    /// Drags of the line: the x, and whether the drag ended. Nil for the
    /// grabber and the keylines, which take no clicks.
    var onDrag: ((CGFloat, Bool) -> Void)?

    var body: some View {
        let position = controller.displayTransportPosition()
        TimelinePlayheadVisual(
            part: part,
            currentX: playheadDragX ?? xPosition(for: position),
            endX: xPosition(for: controller.session.playbackEnd),
            remaining: max(0, controller.session.playbackEnd - position),
            isPlaying: controller.session.isPlaying && playheadDragX == nil,
            height: height,
            strips: strips,
            // A loop tints the strips it spans; playback stays inside it, so
            // the keylines carry the tint whenever the playhead is in it.
            isInLoop: controller.session.loopRegion.map { position >= $0.start && position <= $0.end } ?? false,
            laneCount: controller.session.tracks.count,
            onDrag: onDrag
        )
        // The grabber is purely decorative; the line takes clicks only where
        // it crosses a lane strip (`PlayheadLayerView.hitTest`).
        .allowsHitTesting(onDrag != nil)
    }

    private func xPosition(for globalTime: TimeInterval) -> CGFloat {
        CGFloat(
            TransportMapping.normalizedPosition(
                globalTime: globalTime,
                timelineStart: controller.visibleStart,
                timelineEnd: controller.visibleEnd
            )
        ) * waveformWidth
    }
}

/// The loop selection rectangle and resize handles. A leaf because their
/// x-positions track the per-scroll-event visible window; the gesture LOGIC
/// (draft thresholds, commit, click-to-seek fallthrough) stays in
/// `ContentView` closures, so behavior is unchanged. Mounted inside the
/// container's `loopColumnSpace` so the handle drags report the same
/// coordinates as before.
private struct LoopOverlayContentView: View {
    /// The loop draws in two layers: its tint below the lane strips, its
    /// edges and resize handles above them, so the handles take clicks over
    /// the strips' controls.
    enum Layer {
        case selection
        case edges
    }

    var controller: PlaybackController
    var layer: Layer
    var waveformWidth: CGFloat
    var height: CGFloat
    /// In-progress drag selection (absolute seconds); takes priority over the loop.
    var draftRange: ClosedRange<TimeInterval>?
    /// The resize preview or committed loop; `nil` while drag-selecting (the
    /// caller suppresses it so the draft owns the rectangle and no grips show).
    var displayedLoop: LoopRegion?
    /// The edges' keylines, one per lane strip; none for the selection.
    var strips: [PlayheadStripBacking]
    var onHandleChanged: (_ isStart: Bool, _ value: DragGesture.Value) -> Void
    var onHandleEnded: (_ isStart: Bool, _ value: DragGesture.Value) -> Void

    /// The edge rod's width (`LoopEdgeGeometry`), centred on each end.
    static let rodWidth: CGFloat = LoopEdgeGeometry.rodWidth

    var body: some View {
        // The only per-scroll-event reads: this leaf re-runs, the tree above
        // it doesn't.
        let visibleStart = controller.visibleStart
        let visibleEnd = controller.visibleEnd

        ZStack(alignment: .topLeading) {
            if let range = loopTimeRange {
                let x0 = xPosition(for: range.lowerBound, visibleStart: visibleStart, visibleEnd: visibleEnd)
                let x1 = xPosition(for: range.upperBound, visibleStart: visibleStart, visibleEnd: visibleEnd)
                let lower = LoopEdgeGeometry.edgeX(min(x0, x1))
                let upper = max(lower + 1, LoopEdgeGeometry.edgeX(max(x0, x1)))
                switch layer {
                case .selection:
                    Rectangle()
                        .fill(Theme.secondary.opacity(0.16))
                        .frame(width: upper - lower, height: height)
                        .offset(x: lower)
                        .allowsHitTesting(false)
                case .edges:
                    // Grip tabs only once the loop is committed/resizable —
                    // while drag-selecting, the edges stay plain lines.
                    let showsGrips = displayedLoop != nil
                    Group {
                        // Each rod is centred on its end, like the playhead
                        // line on its time, so it straddles the tint's edge.
                        edgeKeylines(rodMinX: lower - Self.rodWidth / 2, loopRange: lower...upper)
                        edgeKeylines(rodMinX: upper - Self.rodWidth / 2, loopRange: lower...upper)
                        loopEdge(showsGrip: showsGrips)
                            .frame(height: height)
                            .offset(x: lower - Self.edgeWidth / 2)
                        loopEdge(showsGrip: showsGrips)
                            .frame(height: height)
                            .offset(x: upper - Self.edgeWidth / 2)
                    }
                    .allowsHitTesting(false)
                }
            }

            // During resize, the preview loop is passed in as `displayedLoop`
            // so playback is rebound only once on mouse-up.
            if layer == .edges, let loop = displayedLoop {
                resizeHandle(
                    atX: LoopEdgeGeometry.edgeX(
                        xPosition(for: loop.start, visibleStart: visibleStart, visibleEnd: visibleEnd)
                    ),
                    isStart: true
                )
                resizeHandle(
                    atX: LoopEdgeGeometry.edgeX(
                        xPosition(for: loop.end, visibleStart: visibleStart, visibleEnd: visibleEnd)
                    ),
                    isStart: false
                )
            }
        }
    }

    /// One edge's keylines over each lane strip: the strip's surface,
    /// `PlayheadKeyline.inset` either side of the rod, tinted on the part
    /// inside the loop as the strip is.
    @ViewBuilder
    private func edgeKeylines(rodMinX: CGFloat, loopRange: ClosedRange<CGFloat>) -> some View {
        let minX = rodMinX - PlayheadKeyline.inset
        let maxX = rodMinX + Self.rodWidth + PlayheadKeyline.inset
        let insideMin = max(minX, loopRange.lowerBound)
        let insideMax = min(maxX, loopRange.upperBound)
        ForEach(Array(strips.enumerated()), id: \.offset) { index, strip in
            let y = CGFloat(index) * CompareLaneLayout.laneStep
            ZStack(alignment: .topLeading) {
                LaneStripSurface(strip: strip, isInLoop: false)
                    .frame(width: maxX - minX, height: CompareLaneLayout.stripFrameHeight)
                if insideMax > insideMin {
                    LaneStripSurface(strip: strip, isInLoop: true)
                        .frame(width: insideMax - insideMin, height: CompareLaneLayout.stripFrameHeight)
                        .offset(x: insideMin - minX)
                }
            }
            .offset(x: minX, y: y)
        }
    }

    /// Time span of the rectangle: the drag draft, else the displayed loop.
    private var loopTimeRange: ClosedRange<TimeInterval>? {
        if let draftRange { return draftRange }
        if let displayedLoop { return displayedLoop.start...displayedLoop.end }
        return nil
    }

    private func xPosition(for time: TimeInterval, visibleStart: TimeInterval, visibleEnd: TimeInterval) -> CGFloat {
        CGFloat(
            TransportMapping.normalizedPosition(
                globalTime: time,
                timelineStart: visibleStart,
                timelineEnd: visibleEnd
            )
        ) * waveformWidth
    }

    private func resizeHandle(atX x: CGFloat, isStart: Bool) -> some View {
        let hitWidth: CGFloat = 12
        // Cursor feedback (resizeLeftRight) is handled by the mouse-monitor
        // cursor manager — SwiftUI hover doesn't fire reliably underneath the
        // NSView-based timeline scroll overlay.
        return Rectangle()
            .fill(Color.white.opacity(0.001))
            .frame(width: hitWidth, height: height)
            .contentShape(Rectangle())
            .offset(x: x - hitWidth / 2)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(ContentView.loopColumnSpace))
                    .onChanged { value in
                        onHandleChanged(isStart, value)
                    }
                    .onEnded { value in
                        onHandleEnded(isStart, value)
                    }
            )
    }

    /// Grab handle drawn at each loop edge: a slim accent rod inside a soft
    /// accent halo, plus (once the loop is committed) a centered grip tab with
    /// two engraved notches. Deliberately unlike the flat solid playhead line
    /// and its ruler grabber, so the edges read as draggable resize handles
    /// and stay distinguishable when the playhead sits on top of them.
    private func loopEdge(showsGrip: Bool) -> some View {
        ZStack {
            Capsule()
                .fill(Theme.secondary)
                .shadow(color: Theme.secondary.opacity(0.85), radius: 3)
                .frame(width: 2)

            if showsGrip {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .fill(Theme.secondary)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .stroke(.white.opacity(0.35), lineWidth: 0.75)
                    )
                    .overlay(
                        HStack(spacing: 2) {
                            Capsule().frame(width: 1, height: 10)
                            Capsule().frame(width: 1, height: 10)
                        }
                        .foregroundStyle(.black.opacity(0.35))
                    )
                    .frame(width: 9, height: 24)
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
            }
        }
        .frame(width: Self.edgeWidth)
    }

    /// The edge's frame: the grip tab's width, centred on the rod.
    static let edgeWidth: CGFloat = 9
}

/// The surface under a lane strip's text, for keylines that cut a gap
/// through it: the window background, the lanes' well shade, the active
/// lane's fill, the strip's band and, inside a loop, its tint. Solid colours
/// stand in for the window's material.
private struct LaneStripSurface: View {
    var strip: PlayheadStripBacking
    var isInLoop: Bool

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            Theme.timelineWellShade
            if strip.isActive { Theme.activeLaneFill }
            Theme.laneStripBand(isActive: strip.isActive, isHovered: strip.isHovered)
            if isInLoop { Theme.secondary.opacity(0.16) }
        }
    }
}

/// The lane strip's 15 pt index badge (A2 §8): filled with the primary color
/// when the lane is active (white number), a neutral fill otherwise
/// (secondary number). The bevel and shadow come from `IndexBadgeAppearance`.
private struct TrackIndexBadgeView: View {
    var index: Int
    var isActive: Bool
    var appearance: IndexBadgeAppearance

    static let side: CGFloat = 15
    static let cornerRadius: CGFloat = 4

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        let badge = appearance
        return Text("\(index + 1)")
            .font(.system(size: 10, weight: .bold).monospacedDigit())
            .foregroundStyle(isActive ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
            .frame(width: Self.side, height: Self.side)
            .background {
                shape.fill(isActive ? AnyShapeStyle(Theme.primary) : AnyShapeStyle(Theme.indexBadgeInactiveFill))
            }
            // A crisp beveled rim all around: bright along the top edge fading to a
            // dark bottom edge, so the badge reads as a raised, chiseled button.
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            .white.opacity(badge.bevelTopOpacity),
                            .white.opacity(badge.bevelTopOpacity * 0.24),
                            .black.opacity(badge.bevelBottomOpacity)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: badge.bevelWidth
                )
            }
            .clipShape(shape)
            .shadow(color: .black.opacity(badge.shadowOpacity), radius: CGFloat(badge.shadowRadius), y: CGFloat(badge.shadowY))
            .accessibilityHidden(true)
    }
}

/// One track's waveform lane: the peak-envelope Canvas (or the blind-listening
/// placeholder), the major-tick guides, and the 0:00 marker.
///
/// Deliberately a standalone view over plain value inputs, compared with
/// `Equatable` (`.equatable()` at the call site): transport ticks, other
/// tracks' waveform generation progress, and unrelated session changes
/// structurally cannot reach it — SwiftUI skips the body (and the Canvas
/// redraw) unless one of these inputs actually changed. Keep observable
/// objects and closures out of its stored properties.
private struct WaveformLaneView: View, Equatable {
    var width: CGFloat
    /// The drawn lane's height; the waveform sits in the band below the
    /// lane strip (`CompareLaneLayout.waveformBand`).
    var height: CGFloat
    /// The waveform to draw, or `nil` while blind listening (so waveform
    /// progress can't leak identity through redraw timing) or before
    /// generation starts.
    var waveform: Waveform?
    var presentation: LanePresentation
    var isActive: Bool
    /// Whether the lane intersects the vertical viewport (± overscan) and may
    /// kick renders; culled lanes keep showing their last image.
    var isRenderable: Bool
    var trackStart: TimeInterval
    var trackDuration: TimeInterval
    var visibleStart: TimeInterval
    var visibleSpan: TimeInterval
    /// Guide x-positions for the ruler's labeled major ticks, computed once by
    /// the parent for all lanes (they share the viewport and width).
    var majorTickXs: [CGFloat]
    var zeroTickX: CGFloat
    var showsDebugLabel: Bool

    var body: some View {
        let band = CompareLaneLayout.waveformBand(laneHeight: height)
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(.background.opacity(0.01))

            // Faint major-tick guides behind the waveform, aligned with the
            // ruler's labeled ticks above. They run the full lane height,
            // behind the strip.
            ForEach(Array(majorTickXs.enumerated()), id: \.offset) { _, tickX in
                Rectangle()
                    .fill(Theme.hairline.opacity(0.5))
                    .frame(width: 1, height: height)
                    .offset(x: tickX)
                    .accessibilityHidden(true)
            }

            switch presentation {
            case .neutralHatch:
                // TrackRowView draws the neutral hatch across the lane.
                EmptyView()
            case .blindHatch:
                blindHatch
                    .frame(width: width, height: band.height)
                    .offset(y: band.minY)
            case .waveform, .rejectedWaveform:
                // The peak envelope is drawn SYNCHRONOUSLY every frame straight
                // from the 5a pyramid (WP-7): the `Canvas` draw closure runs
                // during the frame's render pass, so the correct waveform for the
                // CURRENT window is drawn in the same frame the window changes —
                // no async image pipeline to fall behind, no blank/stale-stretch
                // gap during zoom or scroll.
                waveformContent
                    .frame(width: width, height: band.height)
                    .offset(y: band.minY)
            }

            Rectangle()
                .fill(.secondary.opacity(0.25))
                .frame(width: 1, height: height)
                .offset(x: zeroTickX)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
        // Lane visuals must NEVER hit-test: `.clipped()` clips drawing but NOT
        // hit testing, and this subtree is 2× the viewport wide and slid left
        // by up to a viewport width, so it extends invisibly past the lane's
        // edges. All lane interaction lives on the loop overlay, the lane
        // strips and the scroll overlay.
        .allowsHitTesting(false)
        .componentDebugLabel("Waveform Lane", enabled: showsDebugLabel, color: .purple)
    }

    /// Envelope tint (A2 §8): primary for the active lane,
    /// `Theme.waveformInactive` otherwise, at v2.9.0's strengths (85% and 70%).
    /// `isActive` is a color-only distinction, so an A/B switch only re-tints —
    /// the pyramid path build is identical either way.
    private var tint: Color {
        isActive && presentation == .waveform ? Theme.primary.opacity(0.85) : Theme.waveformInactive.opacity(0.7)
    }

    /// The real-waveform branch (never reached while blind). Drawn synchronously
    /// so the current window is always correct; `WaveformLaneView` is equatable
    /// and depends on the window (zoom / grid boundary) but not on
    /// `transportPosition`, so the Canvas redraws exactly when the window or the
    /// waveform changes — not on playback ticks or an intra-window scroll (that
    /// stays a free `.offset` translate in `LaneView`).
    @ViewBuilder
    private var waveformContent: some View {
        if let waveform {
            if !waveform.peaks.isEmpty {
                Canvas { context, size in
                    // Vertical visibility culling (5b): a non-renderable lane
                    // skips the fill entirely. With synchronous drawing, only
                    // lanes inside the vertical viewport (± overscan) do any
                    // path work, so cost scales with visible lanes, not track
                    // count.
                    guard isRenderable else { return }
                    LaneWaveformRenderer.fillEnvelope(
                        in: context,
                        size: size,
                        waveform: waveform,
                        trackStart: trackStart,
                        trackDuration: trackDuration,
                        visibleStart: visibleStart,
                        visibleSpan: visibleSpan,
                        color: tint
                    )
                }
            } else if !waveform.isComplete {
                // Registered but not yet generated (peaks empty, not complete):
                // a static dimmed midline hairline reads as "queued". No
                // animation — continuous motion is CA-only per project rule.
                Rectangle()
                    .fill(tint)
                    .opacity(0.35)
                    .frame(height: 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Completed with no peaks (unreadable file): draw nothing.
                Color.clear
            }
        } else {
            // No waveform registered yet: stay empty so the envelope appears
            // with a clean cut, never a flash.
            Color.clear
        }
    }

    /// The masked band uses the waveform's active and inactive colours.
    private var blindTint: Color {
        isActive ? Theme.primary : Theme.waveformInactive
    }

    /// The blind branch: a redaction-bar diagonal hatch, static Canvas
    /// drawing (no animation, no async/cached image — same rule as the
    /// real-waveform branch).
    private var blindHatch: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let rect = CGRect(origin: .zero, size: size)
            let band = Path(roundedRect: rect, cornerRadius: 4)
            context.fill(band, with: .color(blindTint.opacity(0.08)))

            context.clip(to: band)
            context.fill(LaneHatching.stripes(in: size, stripeWidth: 4, period: 12), with: .color(blindTint.opacity(0.30)))
        }
        .accessibilityLabel("Masked waveform")
    }

}

/// Synchronous peak-envelope drawing for a lane. `waveformPath` builds the
/// O(viewport px) filled path from the 5a pyramid; `fillEnvelope` fills it into
/// a `Canvas`'s `GraphicsContext` during the frame's render pass (WP-7 — no
/// async pipeline, no cached `NSImage`).
enum LaneWaveformRenderer {
    #if DEBUG
    private static let renderLog = Logger(subsystem: "com.nigelwarren.Takes", category: "waveform-render")
    #endif

    /// Synchronously fill one lane's peak envelope for the CURRENT window into a
    /// `Canvas` graphics context, tinted by `color`. Called inside the Canvas
    /// draw closure, so the correct waveform is drawn in the same frame the
    /// window changes; path build is O(viewport px) via the pyramid, cheap
    /// enough to run every frame across the (culled) visible lanes.
    static func fillEnvelope(
        in context: GraphicsContext,
        size: CGSize,
        waveform: Waveform,
        trackStart: TimeInterval,
        trackDuration: TimeInterval,
        visibleStart: TimeInterval,
        visibleSpan: TimeInterval,
        color: Color
    ) {
        #if DEBUG
        // Perf probe for the WP-5 pyramid + WP-7 synchronous draw: one
        // debug-level line per lane draw with the wall time of path build +
        // fill. Watch in Console with subsystem com.nigelwarren.Takes, category
        // waveform-render.
        let drawStartedAt = CACurrentMediaTime()
        defer {
            let milliseconds = (CACurrentMediaTime() - drawStartedAt) * 1000
            renderLog.debug("lane draw \(Int(size.width))pt in \(milliseconds, format: .fixed(precision: 2)) ms")
        }
        #endif

        let path = waveformPath(
            for: waveform,
            in: size,
            trackStart: trackStart,
            trackDuration: trackDuration,
            visibleStart: visibleStart,
            visibleSpan: visibleSpan
        )
        if path.isEmpty { return }
        context.fill(path, with: .color(color))
    }

    /// Builds a filled, center-mirrored peak envelope across the visible window.
    ///
    /// The output is always the window width, never the (potentially enormous)
    /// full track width, so the work stays O(window px) regardless of zoom and
    /// a partially generated waveform still fills in left-to-right.
    ///
    /// Buckets are pooled into fixed `[k·stride, (k+1)·stride)` groups anchored
    /// to the *file* (bucket index 0), never to the screen, and each group is
    /// drawn as one vertex at its true sub-pixel x. This is what keeps scrolling
    /// stable: if pooling were aligned to the on-screen pixel grid, then as
    /// playback advances `visibleStart` each frame, every fixed pixel column
    /// would gain/lose a peak bucket at a slightly different moment and the
    /// envelope would shimmer. File-anchored groups have fixed peaks, so a
    /// scroll only slides their x — the shape translates cleanly. `stride` is
    /// chosen so a group is ≈ 1 pixel wide (≥ 1 bucket), preserving transients.
    static func waveformPath(
        for waveform: Waveform,
        in size: CGSize,
        trackStart: TimeInterval,
        trackDuration: TimeInterval,
        visibleStart: TimeInterval,
        visibleSpan: TimeInterval
    ) -> Path {
        let bucketCount = waveform.bucketCount
        guard bucketCount > 0, !waveform.peaks.isEmpty, size.width > 0, size.height > 0,
              trackDuration > 0, visibleSpan > 0 else {
            return Path()
        }

        let width = size.width
        let midline = size.height / 2
        // A visible floor so silent passages still read as a thin line.
        let minHalfHeight: CGFloat = 0.5

        // Portion of the visible window the track actually covers.
        let trackEnd = trackStart + trackDuration
        let overlapStart = max(visibleStart, trackStart)
        let overlapEnd = min(visibleStart + visibleSpan, trackEnd)
        guard overlapEnd > overlapStart else { return Path() }

        // Pick the pyramid level whose buckets-per-pixel lands in [1, 2): each
        // level halves the previous, so walk down until fewer than two of its
        // buckets cover one pixel (or the pyramid runs out). This keeps the
        // build O(viewport px) at ANY zoom — a zoomed-out window pools a few
        // hundred coarse buckets instead of walking every base bucket.
        let bucketsAcrossViewport = visibleSpan / trackDuration * Double(bucketCount)
        var bucketsPerPixel = bucketsAcrossViewport / Double(width)
        var levelIndex = 0
        while bucketsPerPixel >= 2, levelIndex < waveform.reducedLevels.count {
            levelIndex += 1
            bucketsPerPixel /= 2
        }
        // Base buckets per bucket of the chosen level.
        let levelScale = 1 << levelIndex
        let peaks = levelIndex == 0 ? waveform.peaks : waveform.reducedLevels[levelIndex - 1]
        guard !peaks.isEmpty else { return Path() }
        let available = peaks.count
        // ceil(ceil(n/2)/2)… collapses to ceil(n/2^k), so the full-file bucket
        // count at this level is a single ceil-division.
        let levelBucketCount = (bucketCount + levelScale - 1) / levelScale

        // x for a (fractional) BASE bucket index, mapped through the window.
        func x(forBaseBucket bucket: Double) -> CGFloat {
            CGFloat((trackStart + bucket / Double(bucketCount) * trackDuration - visibleStart) / visibleSpan) * width
        }

        // Level buckets per drawn vertex ≈ level buckets per pixel — 1 or 2 by
        // construction while pyramid levels remain.
        let bucketStride = max(1, Int(bucketsPerPixel.rounded()))

        // File-anchored group range overlapping the visible region, padded one
        // group each side so the envelope crosses the clip edges smoothly.
        // Level buckets pool fixed base-bucket ranges, so groups of them are
        // just as file-anchored as base buckets — the anti-shimmer argument
        // above applies unchanged at any level.
        let firstBaseBucket = Int((overlapStart - trackStart) / trackDuration * Double(bucketCount))
        let lastBaseBucket = Int((overlapEnd - trackStart) / trackDuration * Double(bucketCount))
        let firstGroup = firstBaseBucket / (levelScale * bucketStride) - 1
        let lastGroup = lastBaseBucket / (levelScale * bucketStride) + 1

        // (x, half-height) vertices forming the top edge of the envelope.
        var vertices: [(x: CGFloat, half: CGFloat)] = []
        vertices.reserveCapacity(lastGroup - firstGroup + 1)
        for group in firstGroup...lastGroup {
            guard group >= 0 else { continue }
            let bucketLow = group * bucketStride
            guard bucketLow < available else { break }
            let bucketHigh = min(bucketLow + bucketStride, levelBucketCount)
            let upper = min(bucketHigh, available)
            guard upper > bucketLow else { break }

            var peak: Float = 0
            for index in bucketLow..<upper where peaks[index] > peak {
                peak = peaks[index]
            }
            // Vertex at the group's center in base-bucket units; the last
            // level bucket may cover fewer base buckets, so clamp to the file.
            let baseLow = Double(bucketLow * levelScale)
            let baseHigh = min(Double(bucketHigh * levelScale), Double(bucketCount))
            vertices.append((x(forBaseBucket: (baseLow + baseHigh) / 2), max(CGFloat(peak) * midline, minHalfHeight)))
        }

        guard !vertices.isEmpty else { return Path() }

        var path = Path()
        // Top edge, left to right.
        for (index, vertex) in vertices.enumerated() {
            let point = CGPoint(x: vertex.x, y: midline - vertex.half)
            index == 0 ? path.move(to: point) : path.addLine(to: point)
        }
        // Bottom edge, right to left, mirroring the top.
        for index in stride(from: vertices.count - 1, through: 0, by: -1) {
            path.addLine(to: CGPoint(x: vertices[index].x, y: midline + vertices[index].half))
        }
        path.closeSubpath()
        return path
    }
}

/// One part of the playhead's visual layer (`PlayheadPart`): the grabber,
/// the line or its keylines, hosted in an AppKit layer tree and moved by ONE
/// `CABasicAnimation` per transport anchor event.
///
/// SwiftUI animations on macOS interpolate on the main thread every frame, so
/// both a `TimelineView`-driven playhead and a SwiftUI-animated offset cost
/// real CPU for the whole duration of playback. A Core Animation position
/// animation runs entirely in the render server: the parent re-evaluates only
/// on observation (play, pause, seek, loop wrap, zoom, scroll, resize),
/// `updateNSView` re-seats the tween, and between those events the app's main
/// thread does zero playhead work. Hit testing is disabled by the caller;
/// interaction lives in the scrub strip.
private struct TimelinePlayheadVisual: NSViewRepresentable {
    var part: PlayheadPart
    var currentX: CGFloat
    var endX: CGFloat
    var remaining: TimeInterval
    var isPlaying: Bool
    /// The line's length; the other parts ignore it.
    var height: CGFloat
    /// The keylines, one per lane strip; the other parts ignore them.
    var strips: [PlayheadStripBacking]
    var isInLoop: Bool
    var laneCount: Int
    var onDrag: ((CGFloat, Bool) -> Void)?

    func makeNSView(context: Context) -> PlayheadLayerView {
        PlayheadLayerView(part: part)
    }

    func updateNSView(_ view: PlayheadLayerView, context: Context) {
        view.laneCount = laneCount
        view.onDrag = onDrag
        view.setKeylines(strips: strips, isInLoop: isInLoop)
        view.apply(
            currentX: currentX,
            endX: endX,
            remaining: remaining,
            isPlaying: isPlaying,
            lineHeight: height
        )
    }
}

/// The parts of the playhead, hosted in separate layer views that ride the
/// same tween: the grabber over the ruler, above the whole section; in the
/// lanes' scroll content, the line over the strips and the loop edges, and
/// its keylines beneath the loop edges, so a keyline cuts through a strip's
/// text but never through a loop edge it passes.
enum PlayheadPart {
    case grabber
    case line
    case keylines
}

/// Layer-backed host for the playhead visuals. The grabber art is the SwiftUI
/// `PlayheadGrabberArt` rasterized once per appearance into the grabber
/// layer's contents, so the art stays identical to the rest of the design
/// system without any per-frame SwiftUI involvement.
final class PlayheadLayerView: NSView {
    let part: PlayheadPart
    /// Zero-size anchor layer that carries the line or the grabber; the slide
    /// animation moves only this layer's x position.
    private let carrier = CALayer()
    private let line = CALayer()
    private let grabber = CALayer()
    /// The keylines part's keylines, one per lane strip.
    private let keylines = CALayer()
    private var strips: [PlayheadStripBacking] = []
    private var isInLoop = false

    /// Padding around the rasterized grabber art so its drop shadow isn't
    /// clipped by the image bounds.
    private static let grabberPadding: CGFloat = 4

    /// Inputs of the last `apply`, kept to re-seat after appearance or
    /// geometry changes.
    private var lastCurrentX: CGFloat = 0
    private var lastEndX: CGFloat = 0
    private var lastRemaining: TimeInterval = 0
    private var lastIsPlaying = false
    private var lastLineHeight: CGFloat = 0
    /// Host time the current tween was seated at, so re-seats (appearance or
    /// layout changes mid-playback) can re-derive where the playhead is now.
    private var seatedAt: CFTimeInterval = 0

    init(part: PlayheadPart) {
        self.part = part
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        carrier.anchorPoint = .zero
        carrier.bounds = .zero
        line.anchorPoint = .zero
        grabber.anchorPoint = .zero
        keylines.anchorPoint = .zero
        keylines.frame = .zero
        switch part {
        case .line: carrier.addSublayer(line)
        case .keylines: carrier.addSublayer(keylines)
        case .grabber: carrier.addSublayer(grabber)
        }
        layer?.addSublayer(carrier)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// Drags of the line; nil for the grabber and the keylines.
    var onDrag: ((CGFloat, Bool) -> Void)?
    var laneCount = 0
    private var isDragging = false

    /// The line draws over the lane strips and the loop edges, so it takes a
    /// left click on it (`TimelinePlayheadHitPolicy`) before the strip's
    /// controls, a loop edge's resize handle or the lanes' gesture. It reads
    /// its live on-screen x from the presentation layer, so it follows the
    /// playing tween without any per-frame work. Away from the line, and for
    /// the grabber and keylines, it steps aside. (SwiftUI's
    /// `allowsHitTesting(false)` alone does not stop an AppKit-hosted view
    /// from hit-testing.)
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard part == .line, onDrag != nil,
              let event = NSApp.currentEvent, event.type == .leftMouseDown,
              !event.modifierFlags.contains(.control) else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        let liveX = (carrier.presentation() ?? carrier).position.x
        return TimelinePlayheadHitPolicy.claims(local, laneCount: laneCount, playheadX: liveX) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        isDragging = true
        onDrag?(convert(event.locationInWindow, from: nil).x, false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        onDrag?(convert(event.locationInWindow, from: nil).x, false)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        onDrag?(convert(event.locationInWindow, from: nil).x, true)
    }

    /// Rebuild the keylines when the strips under them change (a lane
    /// switch, a hover, a reorder, a loop). Never per frame: they move with
    /// the line's tween.
    func setKeylines(strips: [PlayheadStripBacking], isInLoop: Bool) {
        guard part == .keylines, strips != self.strips || isInLoop != self.isInLoop else { return }
        self.strips = strips
        self.isInLoop = isInLoop
        rebuildKeylines()
    }

    /// Each keyline repeats the surface under its strip's text, bottom to
    /// top: the window background, the lanes' well shade, the active lane's
    /// fill, the band, and the loop's tint. Solid colours stand in for the
    /// window's material, which the keylines can't sample.
    private func rebuildKeylines() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        keylines.sublayers?.forEach { $0.removeFromSuperlayer() }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let base = NSColor.windowBackgroundColor.cgColor
            let well = NSColor(Theme.timelineWellShade).cgColor
            let activeFill = NSColor(Theme.activeLaneFill).cgColor
            let loopTint = NSColor(Theme.secondary.opacity(0.16)).cgColor
            for (strip, frame) in zip(strips, PlayheadKeyline.frames(laneCount: strips.count)) {
                let backing = CALayer()
                backing.frame = frame
                backing.backgroundColor = base
                var fills = [well]
                if strip.isActive { fills.append(activeFill) }
                fills.append(NSColor(Theme.laneStripBand(isActive: strip.isActive, isHovered: strip.isHovered)).cgColor)
                if isInLoop { fills.append(loopTint) }
                for fill in fills {
                    let layer = CALayer()
                    layer.frame = CGRect(origin: .zero, size: frame.size)
                    layer.backgroundColor = fill
                    backing.addSublayer(layer)
                }
                keylines.addSublayer(backing)
            }
        }
        CATransaction.commit()
    }

    func apply(
        currentX: CGFloat,
        endX: CGFloat,
        remaining: TimeInterval,
        isPlaying: Bool,
        lineHeight: CGFloat
    ) {
        lastCurrentX = currentX
        lastEndX = endX
        lastRemaining = remaining
        lastIsPlaying = isPlaying
        lastLineHeight = lineHeight
        seatedAt = CACurrentMediaTime()
        seat()
    }

    private func seat() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        switch part {
        case .line:
            // Inside the lanes' scroll content, which starts at the ruler's
            // bottom edge.
            line.frame = PlayheadGeometry.lineFrame(lineHeight: lastLineHeight)
        case .keylines:
            break
        case .grabber:
            grabber.frame = PlayheadGeometry.grabberFrame(
                seatBottom: CompareLaneLayout.seatBottom,
                padding: Self.grabberPadding
            )
        }

        carrier.removeAnimation(forKey: "slide")
        if lastIsPlaying, lastRemaining > 0, lastEndX != lastCurrentX {
            // If this seat is a re-derivation (appearance/layout change mid
            // playback), the playhead has moved since `apply`; start from
            // where it is now.
            let elapsed = CACurrentMediaTime() - seatedAt
            let fraction = min(max(elapsed / lastRemaining, 0), 1)
            let fromX = lastCurrentX + (lastEndX - lastCurrentX) * fraction
            carrier.position = CGPoint(x: lastEndX, y: 0)
            let slide = CABasicAnimation(keyPath: "position.x")
            slide.fromValue = fromX
            slide.toValue = lastEndX
            slide.duration = max(lastRemaining - elapsed, 0)
            slide.timingFunction = CAMediaTimingFunction(name: .linear)
            carrier.add(slide, forKey: "slide")
        } else {
            // Whole-pixel position while parked so the 2pt line stays crisp.
            carrier.position = CGPoint(x: lastCurrentX.rounded(), y: 0)
        }

        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearanceDependentContent()
        seat()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshAppearanceDependentContent()
        seat()
    }

    private func refreshAppearanceDependentContent() {
        switch part {
        case .line:
            effectiveAppearance.performAsCurrentDrawingAppearance {
                line.backgroundColor = NSColor(Theme.secondary).cgColor
            }
            return
        case .keylines:
            rebuildKeylines()
            return
        case .grabber:
            break
        }

        let renderer = ImageRenderer(
            content: PlayheadGrabberArt()
                .frame(
                    width: PlayheadGeometry.handleWidth,
                    height: PlayheadGeometry.handleHeight
                )
                .padding(Self.grabberPadding)
                .environment(\.colorScheme, effectiveAppearance.isDark ? .dark : .light)
        )
        renderer.scale = window?.backingScaleFactor ?? 2
        grabber.contents = renderer.cgImage
    }
}

/// GarageBand-style grabber art: a downward pentagon (flat top, straight sides,
/// converging to a small flat tip) with beveled dimension and grip lines.
/// Positioning is applied by the caller; `PlayheadLayerView` rasterizes it
/// into a layer so it never re-renders during playback.
private struct PlayheadGrabberArt: View {
    @Environment(\.colorScheme) private var colorScheme

    /// Light-mode-only lift for the playhead handle. Tweak this constant here;
    /// it does not affect the shared theme tokens used elsewhere.
    private static let lightModeHandleFill = Color(red: 0.90, green: 0.59, blue: 0.14)

    private var handleFill: Color {
        colorScheme == .light ? Self.lightModeHandleFill : Theme.secondary
    }

    var body: some View {
        PlayheadHandle(tipWidth: 2)
            .fill(handleFill)
            // Gloss cap over the upper body plus a shadowed taper, the same
            // top-lit treatment as the transport buttons' faces.
            .overlay {
                PlayheadHandle(tipWidth: 2)
                    .fill(
                        LinearGradient(
                            stops: [
                                .init(color: .white.opacity(0.20), location: 0),
                                .init(color: .white.opacity(0.14), location: 0.38),
                                .init(color: .clear, location: 0.55),
                                .init(color: .black.opacity(0.18), location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }
            // Beveled rim: a bright lit top edge falling into shadow at the
            // tip, mirroring the transport buttons' bevel rings.
            .overlay {
                PlayheadHandle(tipWidth: 2)
                    .stroke(
                        LinearGradient(
                            colors: [.white.opacity(0.80), .white.opacity(0.12), .black.opacity(0.35)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
            }
            .overlay {
                // Two engraved grip lines: dark grooves with a light catch on
                // their lower lip, cut into the glossy cap.
                HStack(spacing: 3) {
                    Capsule().frame(width: 1, height: 6)
                    Capsule().frame(width: 1, height: 6)
                }
                .foregroundStyle(.black.opacity(0.32))
                .shadow(color: .white.opacity(0.45), radius: 0.2, y: 0.6)
                // Sit the grips in the rectangular upper body, above the tapered tip.
                .offset(y: -1)
            }
            // Slight lift off the ruler, like the raised transport controls.
            .shadow(color: .black.opacity(0.30), radius: 1, y: 0.5)
    }
}
