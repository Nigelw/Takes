import AppKit
import SwiftUI

// MARK: - Layout change

/// A change between two layouts, while the window resizes. `progress` runs
/// from 0 at `from` to 1 at `to`.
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
        guard morph.from.showsArtwork || morph.to.showsArtwork else {
            // The two hidden places are on different edges, and the way
            // between them crosses the window.
            self = from
            return
        }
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
    /// Shuffle or Blind. Compact has it in the toolbar (`WorkspaceToolbar`),
    /// with Repeat.
    @ViewBuilder let leading: Leading
    /// Play and its neighbours. `false` leaves out Previous, which Compact
    /// drops in a narrow window.
    @ViewBuilder let center: (TransportButtonSize, Bool) -> Center
    @ViewBuilder let trailing: Trailing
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
        let visibility = morph.from.layout == layout ? morph.from : morph.to
        return visibility.showsControlBar ? visibility : nil
    }

    private func opacity(of layout: WorkspaceVisibility.Layout) -> CGFloat {
        guard let morph else { return 1 }
        return morph.to.layout == layout ? morph.progress : 1 - morph.progress
    }

    private func barHeight(_ visibility: WorkspaceVisibility) -> CGFloat {
        TakesWindowPolicy.controlBarHeight(for: visibility) - ControlBarDivider.height
    }

    private func showcaseBar(_ visibility: WorkspaceVisibility) -> some View {
        ControlBarLayout {
            leading
        } center: {
            center(.regular, true)
        } trailing: {
            trailing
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
            center: { center(.mini, $0) }, strip: { strip(.line) }
        )
    }
}

// MARK: - Compact header

enum CompactHeaderMetrics {
    /// The header and the square cover at its right end.
    static let height = topPadding + nameRowHeight + rowSpacing + progressRowHeight + 5
    /// Below the toolbar: the name and buttons, then the time and progress
    /// (38 + 32 + 5 + 22 + 5 = 102).
    static let topPadding = TakesWindowPolicy.toolbarHeight
    /// In line with the close button's left edge.
    static let leadingInset: CGFloat = 13
    static let nameRowHeight: CGFloat = 32
    static let rowSpacing: CGFloat = 5
    static let progressRowHeight: CGFloat = 22
    static let columnSpacing: CGFloat = 12
    static let buttonSpacing: CGFloat = 10
    /// Narrower than this beside the cover, the playlist's Previous button
    /// makes way for the track name.
    static let minimumWidthForPrevious: CGFloat = 200
    /// The side buttons need this much toolbar beside the cover. The toolbar
    /// itself runs out of room 6 pt later and would move them to an overflow
    /// menu, so they are hidden first. The menus still have them.
    static let minimumToolbarWidthForSideButtons: CGFloat = 218

    static func contentWidth(windowWidth: CGFloat, showsArtwork: Bool) -> CGFloat {
        max(windowWidth - (showsArtwork ? height : 0) - leadingInset - ControlBarMetrics.edgeInset, 0)
    }
}

/// Compact's header: the track's name and artist beside the playback buttons,
/// and a line with the time and progress, below the toolbar. Hiding Controls
/// hides only the playback buttons. The window draws the cover over its right
/// end (`CoverPlacement`).
private struct CompactHeader<Center: View, Strip: View>: View {
    private typealias Metrics = CompactHeaderMetrics

    let controller: PlaybackController
    let visibility: WorkspaceVisibility
    let title: String
    let artist: String
    @ViewBuilder let center: (Bool) -> Center
    @ViewBuilder let strip: () -> Strip

    var body: some View {
        GeometryReader { proxy in
            let width = Metrics.contentWidth(windowWidth: proxy.size.width, showsArtwork: visibility.showsArtwork)
            let showsPrevious = width >= Metrics.minimumWidthForPrevious
            VStack(spacing: Metrics.rowSpacing) {
                nameRow(showsPrevious: showsPrevious).frame(height: Metrics.nameRowHeight)
                progressRow.frame(height: Metrics.progressRowHeight)
            }
            .frame(width: width)
            .padding(.leading, Metrics.leadingInset)
            .padding(.top, Metrics.topPadding)
        }
        .frame(height: Metrics.height)
        .background(Theme.controlBarLift.allowsHitTesting(false))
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
        HStack(spacing: 8) {
            CompactElapsedTime(controller: controller)
            strip()
        }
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

// MARK: - Toolbar

/// The main window's toolbar: the layout button beside the window buttons,
/// and Compact's Shuffle or Blind, and Repeat at the other end. The toolbar
/// takes every click in its strip, so nothing drawn below it there can be a
/// control.
struct WorkspaceToolbar: ToolbarContent {
    let coordinator: PlaylistCoordinator
    let visibility: WorkspaceVisibility
    let showsLayoutControl: Bool
    let hasRoomForSideButtons: Bool
    let windowIsActive: Bool
    let isEnabled: Bool
    @Binding var isMenuOpen: Bool
    let switchLayout: () -> Void
    let toggle: (WorkspaceVisibility.Region) -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            ZStack {
                if showsLayoutControl {
                    WorkspaceLayoutControl(visibility: visibility, isMenuOpen: $isMenuOpen,
                                           switchLayout: switchLayout, toggle: toggle)
                        .windowActivityAppearance(isActive: windowIsActive)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: TakesWindowPolicy.titlebarControlsFadeDuration), value: showsLayoutControl)
            .frame(width: WorkspaceLayoutControl.width, height: WorkspaceLayoutControl.height)
        }
        .withoutSharedBackground()
        // Pushes the next item to the right end.
        ToolbarItem(placement: .primaryAction) { Spacer() }
            .withoutSharedBackground()
        ToolbarItem(placement: .primaryAction) {
            ToolbarSideButtons(
                coordinator: coordinator, isShown: visibility.layout == .compact && hasRoomForSideButtons,
                coverWidth: visibility.layout == .compact && visibility.showsArtwork ? CompactHeaderMetrics.height : 0,
                windowIsActive: windowIsActive, isEnabled: isEnabled
            )
        }
        .withoutSharedBackground()
    }
}

private extension ToolbarContent {
    /// The keys draw their own faces; macOS 26 would put glass behind them.
    @ToolbarContentBuilder func withoutSharedBackground() -> some ToolbarContent {
        if #available(macOS 26.0, *) { sharedBackgroundVisibility(.hidden) } else { self }
    }
}

/// Compact's Shuffle or Blind, and Repeat, 10 pt from the cover. The cover
/// reaches into the toolbar, so the item covers it too.
private struct ToolbarSideButtons: View {
    /// AppKit's own space after a toolbar's last item.
    private static let toolbarMargin: CGFloat = 8

    let coordinator: PlaylistCoordinator
    let isShown: Bool
    let coverWidth: CGFloat
    let windowIsActive: Bool
    let isEnabled: Bool
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let edgeInset = ControlBarMetrics.edgeInset - Self.toolbarMargin
        let inset = coverWidth + edgeInset
        let animation: Animation? = reduceMotion ? nil : .easeInOut(duration: TakesWindowPolicy.visibilityResizeDuration)
        ZStack {
            if isShown {
                buttons
                    .windowActivityAppearance(isActive: windowIsActive)
                    .disabled(!isEnabled)
                    .offset(x: -inset)
                    .animation(animation, value: inset)
                    .transition(.opacity)
            }
        }
        .animation(animation, value: isShown)
        .frame(width: TitlebarSideButtonsMetrics.width, height: WorkspaceLayoutControl.height)
        .geometryGroup()
        // The toolbar gives the item its new width at once, and keeps its
        // right end in place, so only the buttons' offset animates. Hidden,
        // it stays narrow enough to fit any window.
        .frame(width: TitlebarSideButtonsMetrics.width + (isShown ? inset : edgeInset), alignment: .trailing)
        .background(TitlebarGap())
        .transaction { $0.animation = nil }
    }

    @ViewBuilder private var buttons: some View {
        let showsLabels = settings.showsComponentDebugLabels
        if coordinator.mode == .playlist {
            let buttons = PlaylistSideButtons(coordinator: coordinator, showsDebugLabels: showsLabels)
            TitlebarSideButtons { buttons.shuffle(size: .mini) } trailing: { buttons.repeatMode(size: .mini) }
        } else {
            let buttons = CompareTransportButtons(coordinator: coordinator, showsDebugLabels: showsLabels)
            TitlebarSideButtons { buttons.blindListening(size: .mini) } trailing: { buttons.repeatMode(size: .mini) }
        }
    }
}

/// The empty part of a toolbar item. AppKit handles the rest of the toolbar,
/// but not a double-click inside an item.
private struct TitlebarGap: View {
    var body: some View {
        WindowDragArea()
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                guard let window = NSApp.currentEvent?.window ?? NSApp.keyWindow else { return }
                TitlebarDoubleClickAction.current.perform(in: window)
            })
    }
}

// MARK: - Layout button

/// The toolbar's segmented button beside the window buttons: the left half
/// switches layout, the right half opens the show/hide menu. It keeps the
/// same place in both layouts.
struct WorkspaceLayoutControl: View {
    nonisolated static let height: CGFloat = 22
    private nonisolated static let layoutSegmentWidth: CGFloat = 28
    private nonisolated static let menuSegmentWidth: CGFloat = 19
    nonisolated static let width = layoutSegmentWidth + TitlebarKeys.separatorWidth + menuSegmentWidth

    let visibility: WorkspaceVisibility
    @Binding var isMenuOpen: Bool
    @State private var pressed = false
    let switchLayout: () -> Void
    let toggle: (WorkspaceVisibility.Region) -> Void

    var body: some View {
        let title = visibility.layout.switchTitle
        HStack(spacing: 0) {
            Button(action: switchLayout) {
                WorkspaceLayoutGlyph(layout: visibility.layout.other)
                    .frame(width: 16, height: 16)
                    .frame(width: Self.layoutSegmentWidth, height: Self.height)
            }
            .buttonStyle(KeyStyle(pressed: pressed))
            .overlay {
                LayoutButtonTarget(pressed: $pressed, action: switchLayout)
                    .accessibilityHidden(true)
            }
            .help(title)
            .accessibilityLabel(title)
            Color.clear.frame(width: TitlebarKeys.separatorWidth, height: 1).allowsHitTesting(false)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .offset(y: isMenuOpen ? TransportButtonMotion.pressedGlyphOffset : 0)
                .frame(width: Self.menuSegmentWidth, height: Self.height)
                .titlebarKey(isMenuOpen ? .pressed : .raised)
                .accessibilityHidden(true)
                .overlay {
                    WorkspaceRegionMenu(
                        visibility: visibility,
                        menuOffset: Self.layoutSegmentWidth + TitlebarKeys.separatorWidth,
                        setOpen: { isMenuOpen = $0 }, toggle: toggle
                    )
                    .help("Show or Hide")
                }
        }
        .foregroundStyle(Theme.transportGlyph)
        .titlebarKeys(widths: (Self.layoutSegmentWidth, Self.menuSegmentWidth), isOverCover: visibility.showsCover,
                      animatesTrailing: false)
    }

    private struct KeyStyle: ButtonStyle {
        let pressed: Bool

        func makeBody(configuration: Configuration) -> some View {
            let isPressed = pressed || configuration.isPressed
            configuration.label
                .offset(y: isPressed ? TransportButtonMotion.pressedGlyphOffset : 0)
                .animation(TransportButtonMotion.press, value: isPressed)
                .contentShape(Rectangle())
                .titlebarKey(isPressed ? .pressed : .raised)
        }
    }
}

/// AppKit needs a button under the pointer to exclude the layout toggle
/// from window dragging. SwiftUI handles keyboard and accessibility actions.
private struct LayoutButtonTarget: NSViewRepresentable {
    @Binding var pressed: Bool
    let action: () -> Void

    final class Target: NSButton {
        var configuration: LayoutButtonTarget?
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            configuration?.pressed = isEnabled
        }

        override func mouseDragged(with event: NSEvent) {
            configuration?.pressed = isEnabled && bounds.contains(convert(event.locationInWindow, from: nil))
        }

        override func mouseUp(with event: NSEvent) {
            configuration?.pressed = false
            if isEnabled && bounds.contains(convert(event.locationInWindow, from: nil)) {
                configuration?.action()
            }
        }
    }

    func makeNSView(context: Context) -> Target {
        let button = Target(frame: .zero)
        button.isTransparent = true
        button.isBordered = false
        button.refusesFirstResponder = true
        button.setAccessibilityElement(false)
        return button
    }

    func updateNSView(_ button: Target, context: Context) {
        button.configuration = self
        button.isEnabled = context.environment.isEnabled
    }
}

enum TitlebarSideButtonsMetrics {
    static let slotSize = CGSize(width: 28, height: WorkspaceLayoutControl.height)
    static let width = 2 * slotSize.width + TitlebarKeys.separatorWidth
}

/// Compact's Shuffle or Blind, and Repeat, as a pair of titlebar keys
/// matching the layout button. A mode that is on is a lit well.
struct TitlebarSideButtons<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 0) {
            leading
            Color.clear.frame(width: TitlebarKeys.separatorWidth, height: 1).allowsHitTesting(false)
            trailing
        }
        .titlebarKeys(widths: (TitlebarSideButtonsMetrics.slotSize.width, TitlebarSideButtonsMetrics.slotSize.width))
    }
}

// MARK: - Titlebar keys

/// How one of the titlebar's keys looks: standing up, held down, or down and
/// lit because its mode is on.
enum TitlebarKeyState: Equatable {
    case raised
    case pressed
    case lit
}

/// The titlebar's buttons come in pairs of low-relief keys. Each key reports
/// its state (`titlebarKey`), and the pair draws both faces behind them
/// (`titlebarKeys`), because two lit keys share one well.
enum TitlebarKeys {
    nonisolated static let separatorWidth: CGFloat = 1
    fileprivate static let cornerRadius: CGFloat = 7

    /// Two wells side by side would each draw an edge along the separator.
    static func sharesWell(_ states: [TitlebarKeyState]) -> Bool { states == [.lit, .lit] }

    /// Dark uses the side buttons' own glow.
    static let lightGlow = [
        GlowLayer(color: Color(srgbHex: 0x786CFF), opacity: 0.55, radius: 1),
        GlowLayer(color: Theme.primary, opacity: 0.55, radius: 4),
    ]
}

private struct TitlebarKeyStates: PreferenceKey {
    static let defaultValue: [TitlebarKeyState] = []
    static func reduce(value: inout [TitlebarKeyState], nextValue: () -> [TitlebarKeyState]) { value += nextValue() }
}

extension View {
    /// Reports a key's state to the pair it belongs to.
    func titlebarKey(_ state: TitlebarKeyState) -> some View {
        preference(key: TitlebarKeyStates.self, value: [state])
    }

    fileprivate func titlebarKeys(
        widths: (CGFloat, CGFloat), isOverCover: Bool = false, animatesTrailing: Bool = true
    ) -> some View {
        backgroundPreferenceValue(TitlebarKeyStates.self) { states in
            TitlebarKeyFaces(states: states, widths: widths, isOverCover: isOverCover, animatesTrailing: animatesTrailing)
        }
    }
}

/// Both faces of a pair, and the groove around them.
private struct TitlebarKeyFaces: View {
    let states: [TitlebarKeyState]
    let widths: (CGFloat, CGFloat)
    let isOverCover: Bool
    /// Off for a key that opens a menu: SwiftUI's frame clock stops while the
    /// menu is open, so an animation would hang and then jump.
    let animatesTrailing: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let trailing = states.count > 1 ? states[1] : .raised
        let sharesWell = TitlebarKeys.sharesWell(states)
        HStack(spacing: 0) {
            key(states.first ?? .raised, edges: .leading, sharesWell: sharesWell).frame(width: widths.0)
                .animation(TransportButtonMotion.press, value: states)
            ZStack {
                Rectangle()
                    .fill(.black.opacity(isDark ? 0.3 : 0.12))
                    .opacity(sharesWell ? 0 : 1)
                well(.lit, edges: [], isJoined: true, fill: litEdge)
                    .overlay {
                        Rectangle()
                            .fill(isDark ? Color.white.opacity(0.09) : Theme.primary.opacity(0.28))
                            .frame(height: 12)
                    }
                    .opacity(sharesWell ? 1 : 0)
            }
            .frame(width: TitlebarKeys.separatorWidth)
            .animation(TransportButtonMotion.press, value: sharesWell)
            key(trailing, edges: .trailing, sharesWell: sharesWell).frame(width: widths.1)
                .animation(animatesTrailing ? TransportButtonMotion.press : nil, value: states)
        }
        .background {
            let outline = RoundedRectangle(cornerRadius: TitlebarKeys.cornerRadius, style: .continuous)
            if isOverCover {
                // The same glass as the playback controls over the cover.
                ArtworkControlsBackground(cornerRadius: TitlebarKeys.cornerRadius)
            } else {
                outline.inset(by: -0.25).stroke(.black.opacity(isDark ? 0.35 : 0.2), lineWidth: 0.5)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Every face stays in place and fades, so a press eases in and out as the
    /// playback buttons' does.
    private func key(_ state: TitlebarKeyState, edges: Edge.Set, sharesWell: Bool) -> some View {
        ZStack {
            raised(edges).opacity(state == .raised ? 1 : 0)
            well(.pressed, edges: edges, fill: wellFill(.pressed)).opacity(state == .pressed ? 1 : 0)
            well(.lit, edges: edges, isJoined: sharesWell, fill: wellFill(.lit)).opacity(state == .lit ? 1 : 0)
        }
    }

    private func shape(_ edges: Edge.Set) -> UnevenRoundedRectangle {
        let leading = edges.contains(.leading) ? TitlebarKeys.cornerRadius : 0
        let trailing = edges.contains(.trailing) ? TitlebarKeys.cornerRadius : 0
        return UnevenRoundedRectangle(topLeadingRadius: leading, bottomLeadingRadius: leading,
                                      bottomTrailingRadius: trailing, topTrailingRadius: trailing, style: .continuous)
    }

    /// A face lighter at the top, with a highlight along its top edge, or in
    /// light, a shade along the bottom one.
    private func raised(_ edges: Edge.Set) -> some View {
        let isDark = colorScheme == .dark
        let colors: [Color] = switch (isOverCover, isDark) {
        case (true, _): [.white.opacity(isDark ? 0.17 : 0.45), .white.opacity(isDark ? 0.08 : 0.15)]
        case (false, true): [.white.opacity(0.14), .white.opacity(0.07)]
        case (false, false): [.white, Color(srgbHex: 0xF6F6F8)]
        }
        let edge: [Color] = isDark
            ? [.white.opacity(isOverCover ? 0.3 : 0.18), .clear, .clear]
            : [.clear, .clear, .black.opacity(0.1)]
        return shape(edges)
            .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            .overlay(shape(edges).strokeBorder(LinearGradient(colors: edge, startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
    }

    /// `edges` are the pair's outer ones. A joined well runs on past the
    /// others, which moves its shadow there out of sight.
    private func well(_ state: TitlebarKeyState, edges: Edge.Set, isJoined: Bool = false, fill: some View) -> some View {
        let joinedEdges = Edge.Set.horizontal.subtracting(edges)
        let overrun: CGFloat = isJoined ? -4 : 0
        let isDark = colorScheme == .dark
        let isLitInLight = state == .lit && !isDark
        let shadow = isLitInLight ? Color(srgbHex: 0x4A3EC8).opacity(0.55) : .black.opacity(isDark ? 0.6 : 0.25)
        let shape = shape(edges)
        return fill
            .overlay {
                shape.stroke(shadow, lineWidth: 2)
                    .blur(radius: 1)
                    .offset(y: 0.5)
                    .padding(joinedEdges, overrun)
            }
            .overlay {
                if isLitInLight {
                    shape.strokeBorder(Theme.primary.opacity(0.45), lineWidth: 0.5)
                        .padding(joinedEdges, overrun)
                }
            }
            .clipShape(shape)
    }

    @ViewBuilder private func wellFill(_ state: TitlebarKeyState) -> some View {
        if state == .lit, colorScheme == .light {
            // Lit from behind: white at the glyph, lavender at the edges.
            EllipticalGradient(stops: [
                .init(color: .white, location: 0),
                .init(color: Color(srgbHex: 0xE4DFFF), location: 0.6),
                .init(color: Color(srgbHex: 0xD3CCFF), location: 1),
            ], center: UnitPoint(x: 0.5, y: 0.55), startRadiusFraction: 0, endRadiusFraction: 0.8)
        } else {
            Color.black.opacity(colorScheme == .dark ? 0.34 : 0.13)
        }
    }

    /// The well's colour away from a lit glyph.
    private var litEdge: Color {
        colorScheme == .dark ? .black.opacity(0.34) : Color(srgbHex: 0xD3CCFF)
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
    /// The same in playlist and compare.
    var name: String {
        switch self {
        case .artwork: "Artwork"
        case .player: "Controls"
        case .playlist: "Playlist"
        }
    }

    func visibilityAction(isVisible: Bool) -> String { "\(isVisible ? "Hide" : "Show") \(name)" }

    /// The View menu's shortcut: ⌥⌘A, ⌥⌘P, ⌥⌘L.
    var visibilityShortcut: KeyboardShortcut {
        KeyboardShortcut(KeyEquivalent(shortcutKey), modifiers: [.command, .option])
    }

    fileprivate var shortcutKey: Character {
        switch self {
        case .artwork: "a"
        case .player: "p"
        case .playlist: "l"
        }
    }
}

/// The show/hide menu, opened on mouse-down like any pull-down. AppKit's
/// menu shows the View menu's shortcuts without registering them again.
struct WorkspaceRegionMenu: NSViewRepresentable {
    let visibility: WorkspaceVisibility
    /// From the control's left edge, where the menu lines up.
    let menuOffset: CGFloat
    let setOpen: (Bool) -> Void
    let toggle: (WorkspaceVisibility.Region) -> Void

    func makeNSView(context: Context) -> TriggerView { TriggerView() }
    func updateNSView(_ view: TriggerView, context: Context) { view.configuration = self }
    /// The whole segment, not the button's own height.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TriggerView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    /// A button, because it sits in the toolbar: AppKit starts
    /// dragging the window on a press there before a plain view or a bare
    /// `NSControl` sees it.
    final class TriggerView: NSButton {
        var configuration: WorkspaceRegionMenu?

        override init(frame: NSRect) {
            super.init(frame: frame)
            title = ""
            isBordered = false
            isTransparent = true
            refusesFirstResponder = true
            setAccessibilityElement(true)
            setAccessibilityRole(.menuButton)
            setAccessibilityLabel("Show or Hide")
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func mouseDown(with event: NSEvent) { open() }
        override func accessibilityPerformPress() -> Bool { open(); return true }
        override func accessibilityPerformShowMenu() -> Bool { open(); return true }

        /// The menu's top left corner: 5 pt below the control, at its left
        /// edge. Any higher and it opens under the pointer, where letting go
        /// of the button picks an item.
        var menuOrigin: CGPoint {
            CGPoint(x: -(configuration?.menuOffset ?? 0), y: isFlipped ? bounds.maxY + 5 : bounds.minY - 5)
        }

        private func open() {
            guard let configuration else { return }
            let menu = NSMenu()
            menu.autoenablesItems = false
            for region in WorkspaceVisibility.Region.allCases {
                let item = NSMenuItem(title: region.name, action: #selector(choose(_:)),
                                      keyEquivalent: String(region.shortcutKey))
                item.keyEquivalentModifierMask = [.command, .option]
                item.target = self
                item.representedObject = region
                item.state = configuration.visibility[region] ? .on : .off
                item.isEnabled = configuration.visibility.canToggle(region)
                menu.addItem(item)
            }
            configuration.setOpen(true)
            // `popUp` and the menu's delegate wait for the menu to fade out,
            // about 0.25 s, so let the button go when the fade starts.
            let menuSize = menu.size
            let fadeWatch = Timer(timeInterval: 1.0 / 60, repeats: true) { timer in
                let isFading = MainActor.assumeIsolated {
                    let isFading = NSApp.windows.contains {
                        $0.level == .popUpMenu && $0.isVisible && $0.frame.size == menuSize && $0.alphaValue < 1
                    }
                    if isFading { configuration.setOpen(false) }
                    return isFading
                }
                if isFading { timer.invalidate() }
            }
            RunLoop.main.add(fadeWatch, forMode: .eventTracking)
            defer { fadeWatch.invalidate() }
            menu.popUp(positioning: nil, at: menuOrigin, in: self)
            configuration.setOpen(false)
        }

        @objc private func choose(_ item: NSMenuItem) {
            guard let region = item.representedObject as? WorkspaceVisibility.Region else { return }
            configuration?.toggle(region)
        }
    }
}
