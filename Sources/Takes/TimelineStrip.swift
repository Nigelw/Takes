import AppKit
import SwiftUI

// MARK: - Progress line and minimap

/// Where the playlist's progress and compare's minimap are drawn.
enum TimelineStripStyle {
    /// LED cells in Showcase's readout.
    case led
    /// A thin line in Compact's header.
    case line
}

/// The strip's geometry and pointer rules, apart from its layers.
struct TimelineStripGeometry: Equatable {
    var width: CGFloat
    var start: TimeInterval
    var end: TimeInterval
    /// The range the lanes show; `nil` when they show everything, and for
    /// the playlist's progress.
    var visible: ClosedRange<TimeInterval>?

    /// The box stays wide enough to see, and to drag, at high zoom.
    static let minimumBoxWidth: CGFloat = 6
    /// Travel that turns a click on the box into a drag of it.
    static let dragThreshold: CGFloat = 3

    var span: TimeInterval { max(end - start, 0) }

    func x(at time: TimeInterval) -> CGFloat {
        span > 0 ? CGFloat(min(max((time - start) / span, 0), 1)) * width : 0
    }

    func time(atX x: CGFloat) -> TimeInterval {
        width > 0 ? start + TimeInterval(min(max(x / width, 0), 1)) * span : start
    }

    /// The horizontal extent of a time range.
    func extent(of range: ClosedRange<TimeInterval>, minimumWidth: CGFloat = 0) -> (x: CGFloat, width: CGFloat) {
        let lower = x(at: range.lowerBound)
        let extent = min(max(x(at: range.upperBound) - lower, minimumWidth), width)
        return (min(lower, width - extent), extent)
    }

    var box: (x: CGFloat, width: CGFloat)? {
        visible.map { extent(of: $0, minimumWidth: Self.minimumBoxWidth) }
    }

    func boxContains(x: CGFloat) -> Bool {
        box.map { x >= $0.x && x <= $0.x + $0.width } ?? false
    }

    /// The visible range's start after dragging the box by `distance`.
    func visibleStart(draggedBy distance: CGFloat, from original: TimeInterval) -> TimeInterval {
        guard let visible, width > 0 else { return original }
        let length = visible.upperBound - visible.lowerBound
        return min(max(original + TimeInterval(distance / width) * span, start), max(end - length, start))
    }
}

/// The playlist's progress in Compact: a thin line that fills as it plays,
/// and the seek control. Showcase uses `DotMatrixProgressBar`.
struct PlaybackProgressLine: NSViewRepresentable {
    let controller: PlaybackController
    let seek: (TimeInterval) -> Void

    func makeNSView(context: Context) -> TimelineStripView { TimelineStripView(style: .line, showsMap: false) }
    func updateNSView(_ view: TimelineStripView, context: Context) {
        let session = controller.session
        view.configure(
            geometry: .init(width: 0, start: session.timelineStart, end: session.timelineEnd),
            position: controller.displayTransportPosition(), playbackEnd: session.playbackEnd,
            playing: session.isPlaying, loop: nil
        )
        view.seek = seek
    }
}

/// Compare's minimap: the whole timeline, a box around the range the lanes
/// show, the loop, and the playhead. Clicking seeks and dragging the box
/// scrolls the lanes. Zoomed to fit it has no box, and dragging seeks.
///
/// A leaf: it reads the visible window, which changes on every scroll event,
/// so nothing around it re-renders with the lanes. The playhead moves on Core
/// Animation between transport anchor events, as the lanes' playhead does.
struct TimelineMinimap: NSViewRepresentable {
    let controller: PlaybackController
    let style: TimelineStripStyle
    let seek: (TimeInterval) -> Void

    func makeNSView(context: Context) -> TimelineStripView { TimelineStripView(style: style, showsMap: true) }
    func updateNSView(_ view: TimelineStripView, context: Context) {
        let session = controller.session
        let isFit = controller.visibleSpan <= 0
            || TimelineViewport.isFit(visibleSpan: controller.visibleSpan, contentSpan: session.duration)
        view.configure(
            geometry: .init(
                width: 0, start: session.timelineStart, end: session.timelineEnd,
                visible: isFit ? nil : controller.visibleStart...controller.visibleEnd
            ),
            position: controller.displayTransportPosition(), playbackEnd: session.playbackEnd,
            playing: session.isPlaying, loop: session.loopRegion.map { $0.start...max($0.start, $0.end) }
        )
        view.seek = seek
        view.scroll = { controller.scrollTimeline(toVisibleStart: $0) }
        view.setScrolling = { controller.setTimelineScrollActive($0) }
    }
}

final class TimelineStripView: NSView {
    private let style: TimelineStripStyle
    private let showsMap: Bool

    /// The whole timeline, then the same shape brighter where the lanes are
    /// looking (LED only) and in the loop, each masked to its range.
    private let rail = CAShapeLayer()
    private let inView = CAShapeLayer()
    private let inViewMask = CALayer()
    private let loopRange = CAShapeLayer()
    private let loopMask = CALayer()
    /// The playlist's played part.
    private let fill = CALayer()
    private let box = CALayer()
    private let head = CALayer()

    private var geometry = TimelineStripGeometry(width: 0, start: 0, end: 0)
    private var position: TimeInterval = 0
    private var playbackEnd: TimeInterval = 0
    private var playing = false
    private var loop: ClosedRange<TimeInterval>?
    private var anchorTime: CFTimeInterval = 0
    /// What the cells' path was built for; scrolling the lanes redraws the
    /// strip on every event, and the path depends only on its size.
    private var barShape: (width: CGFloat, scale: CGFloat, path: CGPath)?
    private var isHovered = false
    private var hoverArea: NSTrackingArea?
    private var pointer: Pointer?

    var seek: (TimeInterval) -> Void = { _ in }
    var scroll: (TimeInterval) -> Void = { _ in }
    var setScrolling: (Bool) -> Void = { _ in }

    private enum Pointer {
        /// Every move seeks.
        case seeking
        /// Down on the box: a click there still seeks, on release.
        case pressedBox(x: CGFloat)
        case draggingBox(x: CGFloat, visibleStart: TimeInterval)
    }

    private static let lineHeight: CGFloat = 3
    private static let headWidth: CGFloat = 2
    private var markHeight: CGFloat { style == .led ? ControlBarReadoutMetrics.stripHeight : 11 }

    init(style: TimelineStripStyle, showsMap: Bool) {
        self.style = style
        self.showsMap = showsMap
        super.init(frame: .zero)
        wantsLayer = true
        inViewMask.backgroundColor = .black
        loopMask.backgroundColor = .black
        inView.mask = inViewMask
        loopRange.mask = loopMask
        fill.anchorPoint = CGPoint(x: 0, y: 0.5)
        fill.cornerRadius = Self.lineHeight / 2
        box.borderWidth = 1
        box.cornerRadius = 3
        head.cornerRadius = Self.headWidth / 2
        for sublayer in [rail, inView, loopRange, fill, box, head] { layer?.addSublayer(sublayer) }
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Playback Position")
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    /// A click takes focus from a text field, but Tab never stops here.
    override var canBecomeKeyView: Bool { false }

    /// `geometry.width` comes from the view's own bounds.
    func configure(geometry: TimelineStripGeometry, position: TimeInterval, playbackEnd: TimeInterval,
                   playing: Bool, loop: ClosedRange<TimeInterval>?) {
        self.geometry = geometry
        self.position = position
        self.playbackEnd = playbackEnd
        self.playing = playing
        self.loop = loop
        anchorTime = CACurrentMediaTime()
        setAccessibilityEnabled(geometry.span > 0)
        redraw()
    }

    override func layout() { super.layout(); redraw() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); redraw() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); redraw() }

    private var currentPosition: TimeInterval {
        let live = position + (playing ? CACurrentMediaTime() - anchorTime : 0)
        return min(max(live, geometry.start), playing ? max(playbackEnd, position) : max(geometry.end, geometry.start))
    }

    // MARK: Drawing

    private func redraw() {
        geometry.width = bounds.width
        guard bounds.width > 0 else { return }
        let scale = window?.backingScaleFactor ?? 2
        func snapped(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let isLED = style == .led
        let barHeight = isLED ? ControlBarReadoutMetrics.meterHeight : Self.lineHeight
        let bar = CGRect(x: 0, y: snapped((bounds.height - barHeight) / 2), width: bounds.width, height: barHeight)
        let markY = snapped((bounds.height - markHeight) / 2)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path: CGPath
        if let barShape, barShape.width == bar.width, barShape.scale == scale {
            path = barShape.path
        } else {
            path = isLED
                ? DotMatrixProgressView.barGeometry(width: bar.width, metrics: ControlBarReadoutMetrics.meterMetrics,
                                                    barHeight: barHeight, scale: scale).litMask
                : CGPath(roundedRect: CGRect(origin: .zero, size: bar.size), cornerWidth: barHeight / 2,
                         cornerHeight: barHeight / 2, transform: nil)
            barShape = (bar.width, scale, path)
        }
        for shape in [rail, inView, loopRange] {
            shape.frame = bar
            shape.path = path
            shape.contentsScale = scale
        }
        applyColors()

        inView.isHidden = !isLED || geometry.visible == nil
        box.isHidden = geometry.box == nil
        if let extent = geometry.box {
            inViewMask.frame = CGRect(x: extent.x, y: 0, width: extent.width, height: barHeight)
            box.frame = CGRect(x: snapped(extent.x), y: markY, width: snapped(extent.width), height: markHeight)
        }
        loopRange.isHidden = loop == nil
        if let loop {
            let extent = geometry.extent(of: loop, minimumWidth: 1)
            loopMask.frame = CGRect(x: extent.x, y: 0, width: extent.width, height: barHeight)
        }

        let hasTimeline = geometry.span > 0
        head.isHidden = !showsMap || !hasTimeline
        fill.isHidden = showsMap || !hasTimeline
        head.bounds = CGRect(x: 0, y: 0, width: Self.headWidth, height: markHeight)
        fill.bounds.size.height = barHeight
        fill.position = CGPoint(x: 0, y: bar.midY)
        let current = currentPosition
        let x = markX(at: current), endX = markX(at: playbackEnd)
        head.position = CGPoint(x: x, y: markY + markHeight / 2)
        fill.bounds.size.width = x
        head.removeAnimation(forKey: "progress")
        fill.removeAnimation(forKey: "progress")
        let remaining = playbackEnd - current
        if playing, remaining > 0 {
            let moving: CALayer = showsMap ? head : fill
            let animation = CABasicAnimation(keyPath: showsMap ? "position.x" : "bounds.size.width")
            animation.fromValue = x
            animation.toValue = endX
            animation.duration = remaining
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false
            moving.add(animation, forKey: "progress")
        }
        CATransaction.commit()
    }

    /// Keeps the whole playhead inside the strip at both ends.
    private func markX(at time: TimeInterval) -> CGFloat {
        let x = geometry.x(at: time)
        return showsMap ? min(max(x, Self.headWidth / 2), max(bounds.width - Self.headWidth / 2, 0)) : x
    }

    private func applyColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        func resolved(_ color: NSColor) -> NSColor {
            var result = color
            effectiveAppearance.performAsCurrentDrawingAppearance { result = color.usingColorSpace(.sRGB) ?? color }
            return result
        }
        let ink = resolved(style == .led ? NSColor(Theme.readoutGlow) : .labelColor)
        let accent = style == .led ? ink : resolved(NSColor(Theme.secondary))
        func alpha(_ color: NSColor, _ value: CGFloat) -> CGColor { color.withAlphaComponent(value).cgColor }

        switch style {
        case .led:
            rail.fillColor = alpha(ink, isHovered ? 0.32 : 0.2)
            inView.fillColor = alpha(ink, 0.42)
            box.borderColor = alpha(ink, 0.7)
            box.backgroundColor = alpha(ink, 0.12)
            head.backgroundColor = isDark ? CGColor(srgbRed: 0.851, green: 0.984, blue: 1, alpha: 1) : ink.cgColor
            head.shadowColor = ink.cgColor
            head.shadowOpacity = isDark ? 1 : 0
            head.shadowRadius = 2.5
            head.shadowOffset = .zero
            head.shadowPath = CGPath(rect: CGRect(x: 0, y: 0, width: Self.headWidth, height: markHeight), transform: nil)
        case .line:
            rail.fillColor = alpha(ink, isHovered ? 0.24 : 0.15)
            fill.backgroundColor = alpha(ink, 0.65)
            box.borderColor = alpha(ink, 0.42)
            box.backgroundColor = alpha(ink, 0.10)
            head.backgroundColor = accent.cgColor
        }
        loopRange.fillColor = alpha(accent, style == .led ? 0.85 : 0.75)
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        applyColors()
        CATransaction.commit()
    }

    private func x(of event: NSEvent) -> CGFloat { convert(event.locationInWindow, from: nil).x }

    override func mouseDown(with event: NSEvent) {
        guard geometry.span > 0 else { return }
        window?.makeFirstResponder(self)
        let x = x(of: event)
        if geometry.boxContains(x: x) {
            pointer = .pressedBox(x: x)
        } else {
            pointer = .seeking
            seek(geometry.time(atX: x))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let x = x(of: event)
        switch pointer {
        case .seeking:
            seek(geometry.time(atX: x))
        case let .pressedBox(startX):
            guard abs(x - startX) >= TimelineStripGeometry.dragThreshold, let visible = geometry.visible else { return }
            pointer = .draggingBox(x: startX, visibleStart: visible.lowerBound)
            setScrolling(true)
            scroll(geometry.visibleStart(draggedBy: x - startX, from: visible.lowerBound))
        case let .draggingBox(startX, visibleStart):
            scroll(geometry.visibleStart(draggedBy: x - startX, from: visibleStart))
        case nil:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch pointer {
        case let .pressedBox(x): seek(geometry.time(atX: x))
        case .draggingBox: setScrolling(false)
        case .seeking, nil: break
        }
        pointer = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        // Leaving compare mid-drag must not leave playback follow suspended.
        if newWindow == nil, case .draggingBox = pointer { setScrolling(false); pointer = nil }
    }

    // MARK: Accessibility

    override func accessibilityValue() -> Any? { currentPosition.formattedSignedTimestamp }
    override func accessibilityPerformIncrement() -> Bool { step(by: 1) }
    override func accessibilityPerformDecrement() -> Bool { step(by: -1) }
    private func step(by seconds: TimeInterval) -> Bool {
        guard geometry.span > 0 else { return false }
        seek(min(max(currentPosition + seconds, geometry.start), geometry.end))
        return true
    }
}
