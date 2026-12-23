import AppKit
import SwiftUI

// MARK: - Layout change

/// A change between two layouts, or of Showcase's bar height, while the
/// window resizes. `progress` runs from 0 at `from` to 1 at `to`.
struct LayoutMorph: Equatable {
    let from: WorkspaceVisibility
    let to: WorkspaceVisibility
    let progress: CGFloat

    func value(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * progress }
}

/// Where the cover sits in the window, and the height it takes from the
/// content below. One cover view moves between the layouts' places.
struct CoverPlacement: Equatable {
    var rect: CGRect
    var reservedHeight: CGFloat

    /// Showcase: across the top, or above the top edge when hidden.
    /// Compact: the header's right end, or past the window's right edge.
    init(_ visibility: WorkspaceVisibility, windowWidth: CGFloat, showcaseHeight: CGFloat, showcaseFraction: CGFloat) {
        switch visibility.layout {
        case .showcase:
            reservedHeight = showcaseHeight * showcaseFraction
            rect = CGRect(x: 0, y: reservedHeight - showcaseHeight, width: windowWidth, height: showcaseHeight)
        case .compact:
            let side = CompactHeaderMetrics.height
            reservedHeight = 0
            rect = CGRect(x: windowWidth - (visibility.showsArtwork ? side : 0), y: 0, width: side, height: side)
        }
    }

    init(from: CoverPlacement, to: CoverPlacement, morph: LayoutMorph) {
        reservedHeight = morph.value(from.reservedHeight, to.reservedHeight)
        rect = CGRect(x: morph.value(from.rect.minX, to.rect.minX), y: morph.value(from.rect.minY, to.rect.minY),
                      width: morph.value(from.rect.width, to.rect.width), height: morph.value(from.rect.height, to.rect.height))
    }
}

extension EnvironmentValues {
    @Entry var layoutMorph: LayoutMorph?
}

// MARK: - Control bar

/// The control bar in either layout. Playlist and compare supply the same
/// parts, so a layout looks and measures the same in both: Showcase's row of
/// large buttons over the framed readout, or Compact's header.
struct WorkspaceControlBar<Leading: View, Center: View, Trailing: View, Strip: View>: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.layoutMorph) private var morph

    let controller: PlaybackController
    let title: String
    let artist: String
    /// Shuffle or Blind.
    @ViewBuilder let leading: (TransportButtonSize) -> Leading
    /// Play and its neighbours. `false` leaves out Previous, which Compact
    /// drops in a narrow window.
    @ViewBuilder let center: (TransportButtonSize, Bool) -> Center
    @ViewBuilder let trailing: (TransportButtonSize) -> Trailing
    /// The playlist's progress or compare's minimap.
    @ViewBuilder let strip: (TimelineStripStyle) -> Strip

    var body: some View {
        // Each layout keeps its place in the stack, so a change between them
        // crossfades the two bars.
        ZStack(alignment: .top) {
            if let visibility = shownVisibility(in: .showcase) {
                showcaseBar(visibility).opacity(opacity(of: .showcase))
            }
            if let visibility = shownVisibility(in: .compact) {
                compactHeader(visibility).opacity(opacity(of: .compact))
            }
        }
        .frame(height: morph.map { $0.value(barHeight($0.from), barHeight($0.to)) }, alignment: .top)
        .clipped()
        .allowsHitTesting(morph == nil)
    }

    /// What `layout`'s bar shows, or `nil` when it isn't on screen.
    private func shownVisibility(in layout: WorkspaceVisibility.Layout) -> WorkspaceVisibility? {
        guard let morph else {
            return settings.windowVisibility.layout == layout ? settings.windowVisibility : nil
        }
        if morph.from.layout == morph.to.layout {
            // Only the readout comes or goes: it slides behind the bar's
            // bottom edge.
            guard morph.to.layout == layout else { return nil }
            return morph.from.showsTrackInfo ? morph.from : morph.to
        }
        let visibility = morph.from.layout == layout ? morph.from : morph.to
        return visibility.showsControlBar ? visibility : nil
    }

    private func opacity(of layout: WorkspaceVisibility.Layout) -> CGFloat {
        guard let morph, morph.from.layout != morph.to.layout else { return 1 }
        return morph.to.layout == layout ? morph.progress : 1 - morph.progress
    }

    private func barHeight(_ visibility: WorkspaceVisibility) -> CGFloat {
        TakesWindowPolicy.controlBarHeight(for: visibility) - ControlBarDivider.height
    }

    private func showcaseBar(_ visibility: WorkspaceVisibility) -> some View {
        ControlBarLayout(showsReadout: visibility.showsTrackInfo) {
            leading(.regular).shown(visibility.showsModeButtons)
        } center: {
            center(.regular, true)
        } trailing: {
            trailing(.regular).shown(visibility.showsModeButtons)
        } readout: {
            ControlBarReadout(controller: controller, title: title) { strip(.led) }
                .componentDebugLabel("Readout", enabled: settings.showsComponentDebugLabels, color: .orange)
        }
        .transformEnvironment(\.controlBarTopPadding) { padding in
            // Outside a layout change the padding follows the artwork toggle.
            if morph != nil { padding = TakesWindowPolicy.controlBarTopPadding(showsArtwork: visibility.showsArtwork) }
        }
    }

    private func compactHeader(_ visibility: WorkspaceVisibility) -> some View {
        CompactHeader(
            controller: controller, visibility: visibility, title: title, artist: artist,
            leading: { leading(.mini) }, center: { center(.mini, $0) }, trailing: { trailing(.mini) },
            strip: { strip(.line) }
        )
    }
}

private extension View {
    /// Keeps a hidden control's place in the row.
    func shown(_ isShown: Bool) -> some View {
        opacity(isShown ? 1 : 0).disabled(!isShown).accessibilityHidden(!isShown)
    }
}

// MARK: - Compact header

enum CompactHeaderMetrics {
    /// The header and the square cover at its right end.
    static let height: CGFloat = 96
    /// Under the titlebar: the name and buttons, then the time, progress
    /// and side buttons (32 + 32 + 5 + 22 + 5).
    static let topPadding: CGFloat = 32
    static let nameRowHeight: CGFloat = 32
    static let rowSpacing: CGFloat = 5
    static let progressRowHeight: CGFloat = 22
    static let columnSpacing: CGFloat = 12
    static let buttonSpacing: CGFloat = 10
    /// Side buttons: a 16 pt glyph with 5 pt of extra hit area each side.
    static let sideSlotSize = CGSize(width: 26, height: 22)
    static let sideSlotOutset: CGFloat = 5
    /// Narrower than this beside the cover, the playlist's Previous button
    /// makes way for the track name.
    static let minimumWidthForPrevious: CGFloat = 200

    static func contentWidth(windowWidth: CGFloat, showsArtwork: Bool) -> CGFloat {
        max(windowWidth - (showsArtwork ? height : 0) - 2 * ControlBarMetrics.edgeInset, 0)
    }
}

/// Compact's header: the track's name and artist beside the buttons, and a
/// line with the time, progress, Shuffle or Blind, and Repeat. The window
/// draws the cover over its right end (`CoverPlacement`).
private struct CompactHeader<Leading: View, Center: View, Trailing: View, Strip: View>: View {
    private typealias Metrics = CompactHeaderMetrics

    let controller: PlaybackController
    let visibility: WorkspaceVisibility
    let title: String
    let artist: String
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let center: (Bool) -> Center
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let strip: () -> Strip

    private var showsModeButtons: Bool { visibility.showsPlayer && visibility.showsModeButtons }

    var body: some View {
        GeometryReader { proxy in
            let width = Metrics.contentWidth(windowWidth: proxy.size.width, showsArtwork: visibility.showsArtwork)
            let showsPrevious = width >= Metrics.minimumWidthForPrevious
            Group {
                if visibility.showsTrackInfo {
                    VStack(spacing: Metrics.rowSpacing) {
                        nameRow(showsPrevious: showsPrevious).frame(height: Metrics.nameRowHeight)
                        progressRow.frame(height: Metrics.progressRowHeight)
                    }
                } else {
                    buttonsOnly(showsPrevious: showsPrevious)
                        .frame(height: Metrics.nameRowHeight + Metrics.rowSpacing + Metrics.progressRowHeight)
                }
            }
            .frame(width: width)
            .padding(.leading, ControlBarMetrics.edgeInset)
            .padding(.top, Metrics.topPadding)
        }
        .frame(height: Metrics.height)
        .background(Theme.controlBarLift.allowsHitTesting(false))
        // The header doubles as the titlebar.
        .background(WindowDragArea())
        .overlay(FileDropShade(color: Theme.controlBarFileDropShade))
    }

    private func nameRow(showsPrevious: Bool) -> some View {
        HStack(spacing: Metrics.columnSpacing) {
            VStack(alignment: .leading, spacing: 1) {
                MarqueeText(text: title.isEmpty ? ControlBarReadoutTitle.empty : title)
                    .frame(height: 17)
                    .opacity(title.isEmpty ? 0.65 : 1)
                    .accessibilityElement()
                    .accessibilityLabel("Title")
                    .accessibilityValue(title.isEmpty ? "No track loaded" : title)
                if !artist.isEmpty {
                    Text(artist)
                        .font(.system(size: 12))
                        .foregroundStyle(.primary.opacity(0.7))
                        .lineLimit(1)
                        .frame(height: 15)
                        .accessibilityLabel("Artist")
                        .accessibilityValue(artist)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)
            if visibility.showsPlayer {
                HStack(spacing: Metrics.buttonSpacing) { center(showsPrevious) }
                    .fixedSize()
            }
        }
    }

    private var progressRow: some View {
        HStack(spacing: Metrics.columnSpacing - Metrics.sideSlotOutset) {
            HStack(spacing: 8) {
                CompactElapsedTime(controller: controller)
                strip()
            }
            if showsModeButtons {
                HStack(spacing: 0) {
                    leading()
                    trailing()
                }
                .padding(.trailing, -Metrics.sideSlotOutset)
            }
        }
    }

    /// Without the track info, one centred row of every button.
    private func buttonsOnly(showsPrevious: Bool) -> some View {
        HStack(spacing: Metrics.buttonSpacing) {
            if showsModeButtons { leading() }
            center(showsPrevious)
            if showsModeButtons { trailing() }
        }
        .frame(maxWidth: .infinity)
    }
}

/// The elapsed time in Compact: `0:48`. A leaf that re-renders once per
/// displayed second (`PlaybackController.elapsedReadoutText`).
private struct CompactElapsedTime: View {
    let controller: PlaybackController

    var body: some View {
        let elapsed = CompactElapsedText.text(controller.elapsedReadoutText)
        Text(elapsed)
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .allowsHitTesting(false)
            .accessibilityLabel("Elapsed Time")
            .accessibilityValue(elapsed)
    }
}

enum CompactElapsedText {
    /// The readout's `00:48` without the leading zero, as the playlist's
    /// durations are written.
    static func text(_ timestamp: String) -> String {
        let sign = timestamp.hasPrefix("-") ? "-" : ""
        let digits = timestamp.dropFirst(sign.count)
        guard digits.first == "0", digits.dropFirst().first?.isNumber == true else { return timestamp }
        return sign + digits.dropFirst()
    }
}

// MARK: - Scrolling text

/// One bold line that scrolls when it doesn't fit, as the readout's title
/// does, and fades out at its right edge.
private struct MarqueeText: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> TextMarqueeView { TextMarqueeView() }
    func updateNSView(_ view: TextMarqueeView, context: Context) {
        view.configure(text: text, reduceMotion: context.environment.accessibilityReduceMotion)
    }
}

final class TextMarqueeView: MarqueeView {
    static let fontSize: CGFloat = 13
    private static let fadeWidth: CGFloat = 18
    /// Between the two copies of a scrolling text.
    private static let gap: CGFloat = 28

    private struct Rendering: Equatable {
        var text: String
        var size: CGSize
        var scale: CGFloat
        var appearance: NSAppearance.Name
        var reduceMotion: Bool
    }

    private var text = ""
    private var reduceMotion = false
    private var rendering: Rendering?
    private let fade = CAGradientLayer()

    func configure(text: String, reduceMotion: Bool) {
        self.text = text
        self.reduceMotion = reduceMotion
        redraw()
    }

    override func redraw() {
        let scale = window?.backingScaleFactor ?? 2
        let next = Rendering(text: text, size: bounds.size, scale: scale, appearance: effectiveAppearance.name,
                             reduceMotion: reduceMotion)
        // Layout passes that change nothing leave a running scroll alone.
        guard bounds.width > 0, bounds.height > 0, next != rendering else { return }
        rendering = next

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: Self.fontSize, weight: .bold), .foregroundColor: NSColor.labelColor
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let textSize = string.size()
        let width = textSize.width.rounded(.up)
        let overflows = width > bounds.width
        let scrolls = overflows && !reduceMotion
        let cycle = width + Self.gap
        let size = CGSize(width: max(scrolls ? cycle + width : width, 1), height: bounds.height)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.removeAnimation(forKey: "marquee")
        content.contentsScale = scale
        content.bounds = CGRect(origin: .zero, size: size)
        content.position = .zero
        content.contents = image(size: size, scale: scale) {
            let y = (size.height - textSize.height) / 2
            string.draw(at: CGPoint(x: 0, y: y))
            if scrolls { string.draw(at: CGPoint(x: cycle, y: y)) }
        }
        fade.frame = bounds
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        fade.colors = [CGColor.black, CGColor.black, CGColor.clear]
        fade.locations = [0, NSNumber(value: Double(max(bounds.width - Self.fadeWidth, 0) / bounds.width)), 1]
        layer?.mask = overflows ? fade : nil
        if scrolls {
            let duration = CFTimeInterval(cycle / Self.scrollSpeed)
            scroll(from: 0, to: -cycle, scrollDuration: duration, period: Self.pause + duration)
        }
        CATransaction.commit()
    }

    private func image(size: CGSize, scale: CGFloat, draw: () -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: Int((size.width * scale).rounded(.up)), height: Int((size.height * scale).rounded(.up)),
                bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        effectiveAppearance.performAsCurrentDrawingAppearance(draw)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}

// MARK: - Layout button

/// The titlebar's segmented button beside the window buttons: the left half
/// switches layout, the right half opens the show/hide menu. It keeps the
/// same place in both layouts.
struct WorkspaceLayoutControl: View {
    static let height: CGFloat = 22
    /// Clear of the window buttons.
    static let leadingInset: CGFloat = 72
    private static let layoutSegmentWidth: CGFloat = 28
    private static let menuSegmentWidth: CGFloat = 19
    private static let separatorWidth: CGFloat = 1

    let visibility: WorkspaceVisibility
    let isComparison: Bool
    @Binding var isMenuOpen: Bool
    let switchLayout: () -> Void
    let toggle: (WorkspaceVisibility.Region) -> Void

    var body: some View {
        let title = visibility.layout.switchTitle
        HStack(spacing: 0) {
            Button(action: switchLayout) {
                WorkspaceLayoutGlyph(layout: visibility.layout.other)
                    .frame(width: 16, height: 16)
                    .frame(width: Self.layoutSegmentWidth, height: Self.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SegmentStyle())
            .help(title)
            .accessibilityLabel(title)
            Rectangle()
                .fill(.primary.opacity(0.22))
                .frame(width: Self.separatorWidth, height: 12)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .frame(width: Self.menuSegmentWidth, height: Self.height)
                .background(.primary.opacity(isMenuOpen ? 0.2 : 0))
                .accessibilityHidden(true)
                .overlay {
                    WorkspaceRegionMenu(
                        visibility: visibility, isComparison: isComparison,
                        menuOffset: Self.layoutSegmentWidth + Self.separatorWidth,
                        setOpen: { isMenuOpen = $0 }, toggle: toggle
                    )
                    .help("Show or Hide")
                }
        }
        .foregroundStyle(.primary.opacity(visibility.showsCover ? 1 : 0.75))
        .background(Surface(isOverArtwork: visibility.showsCover))
        .clipShape(Self.shape)
        .overlay(Self.shape.strokeBorder(.primary.opacity(visibility.showsCover ? 0.34 : 0.12), lineWidth: 0.5)
            .allowsHitTesting(false))
        // Over the cover it is dark glass with light glyphs in either
        // appearance, as the shade behind the window buttons is.
        .modifier(DarkOverArtwork(isActive: visibility.showsCover))
    }

    private static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 7, style: .continuous) }

    private struct SegmentStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.background(.primary.opacity(configuration.isPressed ? 0.2 : 0))
        }
    }

    private struct Surface: View {
        let isOverArtwork: Bool

        var body: some View {
            if isOverArtwork {
                Rectangle().fill(.ultraThinMaterial)
                    .overlay(Color(srgbHex: 0x222226).opacity(0.26))
            } else {
                Rectangle().fill(.primary.opacity(0.07))
            }
        }
    }

    private struct DarkOverArtwork: ViewModifier {
        let isActive: Bool
        @Environment(\.colorScheme) private var colorScheme

        func body(content: Content) -> some View {
            content.environment(\.colorScheme, isActive ? .dark : colorScheme)
        }
    }
}

/// Each layout in miniature, on a 24-unit grid: a tall window with the cover
/// above its controls, or a wide one with the cover on the right.
struct WorkspaceLayoutGlyph: View {
    let layout: WorkspaceVisibility.Layout

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 24, y: size.height / 24)
            var outline = Path(), cover = Path()
            switch layout {
            case .showcase:
                outline.addRoundedRect(in: CGRect(x: 4, y: 2, width: 16, height: 20), cornerSize: CGSize(width: 2.5, height: 2.5))
                outline.move(to: CGPoint(x: 8, y: 18.05))
                outline.addLine(to: CGPoint(x: 16, y: 18.05))
                cover.addRoundedRect(in: CGRect(x: 7, y: 5, width: 10, height: 10), cornerSize: CGSize(width: 1, height: 1))
            case .compact:
                outline.addRoundedRect(in: CGRect(x: 2.5, y: 5, width: 19, height: 14), cornerSize: CGSize(width: 2.5, height: 2.5))
                for y: CGFloat in [10, 14] {
                    outline.move(to: CGPoint(x: 5.5, y: y))
                    outline.addLine(to: CGPoint(x: 8, y: y))
                }
                cover.addRoundedRect(in: CGRect(x: 10.5, y: 8, width: 8, height: 8), cornerSize: CGSize(width: 1, height: 1))
            }
            context.stroke(outline, with: .foreground, style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
            context.fill(cover, with: .foreground)
        }
        .accessibilityHidden(true)
    }
}

extension WorkspaceVisibility.Layout {
    var switchTitle: String { self == .showcase ? "Switch to Compact Layout" : "Switch to Showcase Layout" }
}

extension WorkspaceVisibility.Region {
    func name(isComparison: Bool) -> String {
        switch self {
        case .artwork: "Artwork"
        case .player: "Controls"
        case .playlist: isComparison ? "Waveforms" : "Playlist"
        case .trackInfo: "Track and Progress"
        case .modeButtons: isComparison ? "Blind and Repeat" : "Shuffle and Repeat"
        }
    }

    func visibilityAction(isVisible: Bool, isComparison: Bool) -> String {
        "\(isVisible ? "Hide" : "Show") \(name(isComparison: isComparison))"
    }

    /// The View menu's shortcut: ⌥⌘A, ⌥⌘P, ⌥⌘L.
    var visibilityShortcut: KeyboardShortcut? {
        shortcutKey.map { KeyboardShortcut(KeyEquivalent($0), modifiers: [.command, .option]) }
    }

    fileprivate var shortcutKey: Character? {
        switch self {
        case .artwork: "a"
        case .player: "p"
        case .playlist: "l"
        case .trackInfo, .modeButtons: nil
        }
    }
}

/// The show/hide menu, opened on mouse-down like any pull-down. AppKit's
/// menu shows the View menu's shortcuts without registering them again.
private struct WorkspaceRegionMenu: NSViewRepresentable {
    let visibility: WorkspaceVisibility
    let isComparison: Bool
    /// From the control's left edge, where the menu lines up.
    let menuOffset: CGFloat
    let setOpen: (Bool) -> Void
    let toggle: (WorkspaceVisibility.Region) -> Void

    func makeNSView(context: Context) -> TriggerView { TriggerView() }
    func updateNSView(_ view: TriggerView, context: Context) { view.configuration = self }

    final class TriggerView: NSView {
        var configuration: WorkspaceRegionMenu?

        override init(frame: NSRect) {
            super.init(frame: frame)
            setAccessibilityElement(true)
            setAccessibilityRole(.menuButton)
            setAccessibilityLabel("Show or Hide")
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        /// It sits in the titlebar's band, where a press would otherwise
        /// drag the window.
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) { open() }
        override func accessibilityPerformPress() -> Bool { open(); return true }
        override func accessibilityPerformShowMenu() -> Bool { open(); return true }

        private func open() {
            guard let configuration else { return }
            let menu = NSMenu()
            menu.autoenablesItems = false
            for region in WorkspaceVisibility.Region.allCases {
                if region == .trackInfo { menu.addItem(.separator()) }
                let item = NSMenuItem(title: region.name(isComparison: configuration.isComparison),
                                      action: #selector(choose(_:)), keyEquivalent: region.shortcutKey.map(String.init) ?? "")
                item.keyEquivalentModifierMask = [.command, .option]
                item.target = self
                item.representedObject = region
                item.state = configuration.visibility[region] ? .on : .off
                item.isEnabled = configuration.visibility.canToggle(region)
                menu.addItem(item)
            }
            configuration.setOpen(true)
            menu.popUp(positioning: nil, at: CGPoint(x: -configuration.menuOffset, y: -5), in: self)
            configuration.setOpen(false)
        }

        @objc private func choose(_ item: NSMenuItem) {
            guard let region = item.representedObject as? WorkspaceVisibility.Region else { return }
            configuration?.toggle(region)
        }
    }
}
