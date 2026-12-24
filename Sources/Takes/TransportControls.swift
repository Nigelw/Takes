import AppKit
import SwiftUI

/// Fills the window with the standard system window-background material,
/// rendered edge-to-edge including *under* the transparent titlebar. A single
/// visual-effect material draws identically in the titlebar and content
/// regions, which erases the seam a plain opaque colour leaves behind a
/// `.fullSizeContentView` titlebar. Reads correctly in light and dark.
struct WindowBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .windowBackground
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Empty space that drags the window, like a titlebar. As a background it
/// sits behind the bar's controls, so buttons and sliders keep their clicks;
/// as an overlay (the cover) it takes the whole surface. A double-click
/// performs the system's title bar action only inside the titlebar band.
struct WindowDragArea: View {
    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .simultaneousGesture(
                SpatialTapGesture(count: 2, coordinateSpace: .global).onEnded { value in
                    guard TitlebarDoubleClickAction.isInTitlebarBand(value.location),
                          let window = NSApp.currentEvent?.window ?? NSApp.keyWindow else { return }
                    TitlebarDoubleClickAction.current.perform(in: window)
                }
            )
    }
}

/// The Desktop & Dock "Double-click a window's title bar to" setting. AppKit
/// offers no public way to perform it, or Fill, which zooms here.
enum TitlebarDoubleClickAction: Equatable {
    case zoom
    case minimize
    case none

    init(preference: String?) {
        switch preference {
        case "Minimize": self = .minimize
        case "None": self = .none
        default: self = .zoom
        }
    }

    static var current: Self {
        Self(preference: UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick"))
    }

    /// The hidden titlebar's band at the top of the window, in window
    /// coordinates (the content reaches the window's top edge).
    static func isInTitlebarBand(_ point: CGPoint) -> Bool {
        point.y >= 0 && point.y < TakesWindowPolicy.hiddenTitlebarSafeAreaInset
    }

    @MainActor
    func perform(in window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        switch self {
        case .zoom: window.performZoom(nil)
        case .minimize: window.performMiniaturize(nil)
        case .none: break
        }
    }
}

/// Live-tunable surface treatment for the transport buttons. Defaults match the
/// shipped look; the Debug ▸ Appearance Tuner panel binds these for adjustment.
struct TransportButtonAppearance: Equatable {
    /// Opacity of the top gloss highlight laid over the fill.
    var glossOpacity: Double = 0.30
    /// Thickness of the beveled rim.
    var bevelWidth: Double = 1.25
    /// Brightness of the rim's top (light) edge.
    var bevelTopOpacity: Double = 0.85
    /// Darkness of the rim's bottom (shadow) edge.
    var bevelBottomOpacity: Double = 0.40
    /// Fill for the secondary (Switch/Repeat) buttons when not engaged.
    /// Defaults to the adaptive theme token; a picked color overrides it.
    var secondaryFill: Color = Theme.transportButtonFill
    /// Primary-tinted fill opacity used when a secondary button is active
    /// (currently the Repeat button).
    var activeFillOpacity: Double = 0.18
    /// Primary-tinted shadow emitted by the glyph when a secondary button is
    /// active. Kept tight — a soft halo laid right at the glyph edge; the wide
    /// wash comes from the backlight pool below.
    var activeGlyphGlowOpacity: Double = 0
    var activeGlyphGlowRadius: Double = 0
    /// Second, wider bloom around the active glyph — the soft colored corona
    /// outside the tight halo that makes the glyph read as emitting light
    /// rather than merely tinted.
    var activeGlyphBloomOpacity: Double = 0
    var activeGlyphBloomRadius: Double = 0
    /// Radial pool of primary light under the face when a secondary button is
    /// active — brightest behind the glyph, fading out before the rim, like a
    /// lamp beneath a translucent button cap.
    var activeBacklightOpacity: Double = 0
    /// Primary-tinted light the active button spills onto the surrounding bar.
    var activeSpillOpacity: Double = 0
    var activeSpillRadius: Double = 6.0
    /// Dark outer shadow above the button (recessed/pressed-in cue).
    var insetDarkOpacity: Double = 0.16
    var insetDarkRadius: Double = 1.5
    var insetDarkY: Double = -1
    /// Light outer lip below the button (recessed/pressed-in cue).
    var insetLightOpacity: Double = 0.60
    var insetLightRadius: Double = 1.0
    var insetLightY: Double = 1.5
    /// Dark inner shadow cast across the top of the face while pressed. The
    /// primary's saturated fill needs this to read as sunk below its rim; the
    /// secondaries' fill matches the window surface, so the bevel inversion
    /// alone already sells their press.
    var pressedInnerShadowOpacity: Double = 0
    var pressedInnerShadowRadius: Double = 3.0
    var pressedInnerShadowY: Double = 2.0
}

/// Live-tunable bevel/shadow for the track index badge.
struct IndexBadgeAppearance: Equatable {
    var bevelWidth: Double = 1.43
    var bevelTopOpacity: Double = 0.80
    var bevelBottomOpacity: Double = 0.24
    var shadowOpacity: Double = 0.38
    var shadowRadius: Double = 1.06
    var shadowY: Double = 0.5
}

/// Separate primary/secondary treatments — the secondary buttons are smaller
/// (40pt vs 56pt), so they carry their own bevel/shadow values rather than
/// reusing the primary's, which would read proportionally larger on them.
///
/// Each role also carries a dark-mode variant: white-based highlights (gloss,
/// bevel top, light lip) glow far brighter against dark surfaces so they are
/// dialed down, while black-based shadows (bevel bottom, inset dark) all but
/// vanish on dark backgrounds so they are dialed up.
struct TransportAppearance: Equatable {
    var lightPrimary = TransportButtonAppearance(
        bevelTopOpacity: 0.70,
        insetDarkOpacity: 0.25,
        insetDarkY: -0.75,
        pressedInnerShadowOpacity: 0.80,
        pressedInnerShadowRadius: 2.0
    )
    var lightSecondary = TransportButtonAppearance(
        glossOpacity: 0.70,
        bevelWidth: 1.0,
        bevelBottomOpacity: 0.20,
        activeFillOpacity: 0.04,
        activeGlyphGlowOpacity: 0.50,
        activeGlyphGlowRadius: 3.0,
        activeGlyphBloomOpacity: 0.30,
        activeGlyphBloomRadius: 7.0,
        activeBacklightOpacity: 0.0,
        activeSpillOpacity: 0.11,
        activeSpillRadius: 0.0,
        insetDarkRadius: 1.0,
        insetDarkY: -0.75,
        insetLightRadius: 0.75,
        insetLightY: 1.0,
        // The light secondary's bevel bottom is faint (0.20), so its pressed rim
        // inversion barely darkens the top edge — a modest inner shadow, scaled
        // to the smaller 40pt face, restores the sunk-in read. Dark mode skips
        // this: its heavier bevel (0.50) inverts convincingly on its own.
        pressedInnerShadowOpacity: 0.20,
        pressedInnerShadowRadius: 2.0,
        pressedInnerShadowY: 1.5
    )
    var darkPrimary = TransportButtonAppearance(
        glossOpacity: 0.32,
        bevelTopOpacity: 0.40,
        bevelBottomOpacity: 0.60,
        insetDarkOpacity: 0.50,
        insetDarkY: -0.75,
        insetLightOpacity: 0.12,
        pressedInnerShadowOpacity: 0.55
    )
    var darkSecondary = TransportButtonAppearance(
        glossOpacity: 0.15,
        bevelWidth: 1.0,
        bevelTopOpacity: 0.35,
        bevelBottomOpacity: 0.50,
        activeFillOpacity: 0.16,
        activeGlyphGlowOpacity: 0.90,
        activeGlyphGlowRadius: 2.5,
        activeGlyphBloomOpacity: 0.65,
        activeGlyphBloomRadius: 8.0,
        activeBacklightOpacity: 0.45,
        activeSpillOpacity: 0.60,
        activeSpillRadius: 8.0,
        insetDarkOpacity: 0.45,
        insetDarkRadius: 1.0,
        insetDarkY: -0.75,
        insetLightOpacity: 0.10,
        insetLightRadius: 0.75,
        insetLightY: 1.0
    )
    /// Shuffle, Blind and Repeat.
    var lightSideButton = SideButtonAppearance.light
    var darkSideButton = SideButtonAppearance.dark
}

extension TransportAppearance {
    /// The side buttons' treatment for a colour scheme.
    func sideButton(for colorScheme: ColorScheme) -> SideButtonAppearance {
        colorScheme == .dark ? darkSideButton : lightSideButton
    }
}

/// One glow layer: a shadow of `color` at `opacity` with `radius`.
struct GlowLayer: Equatable {
    var color: Color
    var opacity: Double
    var radius: Double
}

/// Live-tunable glyph treatment for the side buttons (Shuffle, Blind,
/// Repeat; side-button lamps spec §2–3, without the lamp), separate from the
/// circle buttons' `TransportButtonAppearance`. The artwork toggle shares the
/// lit glyph's glow. Colours are fixed; opacities and radii are tunable. The
/// glow radii are SwiftUI shadow radii matched by eye to the canvas's CSS
/// blur radii, not copied from them.
struct SideButtonAppearance: Equatable {
    /// Off glyph; nil is the hierarchical secondary label colour.
    var offGlyph: Color?
    /// The lit glyph's glow, innermost first. Light's third layer is off.
    var glyphGlow: [GlowLayer]

    static let dark = SideButtonAppearance(
        offGlyph: Color(srgbHex: 0x86868C),
        glyphGlow: [
            GlowLayer(color: Color(srgbHex: 0xB0AAFF), opacity: 1.0, radius: 1.5),
            GlowLayer(color: Theme.primary, opacity: 0.95, radius: 4.0),
            GlowLayer(color: Theme.primary, opacity: 0.55, radius: 9.0),
        ]
    )

    static let light = SideButtonAppearance(
        offGlyph: nil,
        glyphGlow: [
            GlowLayer(color: Theme.primary, opacity: 0.50, radius: 3.0),
            GlowLayer(color: Theme.primary, opacity: 0.30, radius: 7.0),
            GlowLayer(color: Theme.primary, opacity: 0, radius: 0),
        ]
    )
}

extension Color {
    /// An sRGB colour from a 0xRRGGBB literal.
    init(srgbHex hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

private struct TransportAppearanceKey: EnvironmentKey {
    static let defaultValue = TransportAppearance()
}

extension EnvironmentValues {
    var transportAppearance: TransportAppearance {
        get { self[TransportAppearanceKey.self] }
        set { self[TransportAppearanceKey.self] = newValue }
    }
}

/// Every transport button's timing: presses, and symbols that change or flip.
enum TransportButtonMotion {
    static let press = Animation.easeOut(duration: 0.12)
    /// How far a glyph sinks with its button.
    static let pressedGlyphOffset: CGFloat = 0.75
}

/// Circular transport button styling shared by Play, Previous/Next and
/// Switch Track (v2.9.0's style, unchanged).
///
/// - `.primary` is the filled indigo call-to-action (Play/Pause).
/// - `.secondary` is a subtle bordered circle; when `isOn` it adopts the
///   primary tint to read as an engaged toggle.
struct CircleTransportButtonStyle: ButtonStyle {
    enum Kind {
        case primary
        case secondary
    }

    var kind: Kind
    var isOn: Bool = false
    var diameter: CGFloat
    var glyphSize: CGFloat
    var pressedGlyphOffset = TransportButtonMotion.pressedGlyphOffset

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.transportAppearance) private var transportAppearance

    /// The treatment for this button's role and the current appearance mode —
    /// primary/secondary are tuned separately so effects stay proportional to
    /// each button's size, and light/dark carry their own highlight balances.
    private var appearance: TransportButtonAppearance {
        switch kind {
        case .primary:
            return colorScheme == .dark ? transportAppearance.darkPrimary : transportAppearance.lightPrimary
        case .secondary:
            return colorScheme == .dark ? transportAppearance.darkSecondary : transportAppearance.lightSecondary
        }
    }

    /// A circular-style rounded rectangle with radius `diameter / 2` is
    /// exactly v2.9.0's `Circle` on the square button frame.
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: diameter / 2, style: .circular)
    }

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        return configuration.label
            .font(.system(size: glyphSize, weight: .semibold))
            .foregroundStyle(foreground)
            // Two glow layers sell the lit glyph: a tight halo hugging the
            // glyph edge, then a wider soft bloom — white-hot core, colored
            // corona, like an LED behind the glyph.
            .shadow(color: activeGlyphGlowColor(opacity: appearance.activeGlyphGlowOpacity), radius: activeGlyphRadius(appearance.activeGlyphGlowRadius))
            .shadow(color: activeGlyphGlowColor(opacity: appearance.activeGlyphBloomOpacity), radius: activeGlyphRadius(appearance.activeGlyphBloomRadius))
            // Pressed: the glyph sinks with the surface instead of shrinking.
            .offset(y: pressed ? pressedGlyphOffset : 0)
            .frame(width: diameter, height: diameter)
            .background(background(pressed: pressed))
            .overlay(border(pressed: pressed))
            .clipShape(shape)
            // Active buttons spill primary-tinted light onto the surrounding bar,
            // so the glow reads as coming from the whole control, not the glyph.
            .shadow(color: activeSpillColor, radius: CGFloat(appearance.activeSpillRadius))
            // Outer bevel: a soft dark shadow above and a light lip below make the
            // button read as slightly pressed into the window surface (concave cue).
            .shadow(color: .black.opacity(isEnabled ? appearance.insetDarkOpacity : 0), radius: CGFloat(appearance.insetDarkRadius), y: CGFloat(appearance.insetDarkY))
            .shadow(color: .white.opacity(isEnabled ? appearance.insetLightOpacity : 0), radius: CGFloat(appearance.insetLightRadius), y: CGFloat(appearance.insetLightY))
            .opacity(isEnabled ? 1 : 0.4)
            // The primary's saturated fill swallows a light dim, so it darkens
            // harder than the near-background secondaries.
            .brightness(pressed ? (kind == .primary ? -0.10 : -0.06) : 0)
            .animation(TransportButtonMotion.press, value: pressed)
            .contentShape(shape)
    }

    private var foreground: Color {
        switch kind {
        case .primary:
            return .white
        case .secondary:
            return isOn ? Theme.primaryLitGlyph : Theme.transportGlyph
        }
    }

    private func activeGlyphRadius(_ radius: Double) -> CGFloat {
        kind == .secondary && isOn ? CGFloat(radius) : 0
    }

    private func activeGlyphGlowColor(opacity: Double) -> Color {
        guard kind == .secondary, isOn else { return .clear }
        return Theme.primary.opacity(opacity)
    }

    private var activeSpillColor: Color {
        guard kind == .secondary, isOn, isEnabled else { return .clear }
        return Theme.primary.opacity(appearance.activeSpillOpacity)
    }

    /// Top-of-button gloss laid over the fill. Tweak these stops to adjust how
    /// glossy/shiny the transport buttons look. Dims while pressed so the face
    /// reads as tilted away from the light.
    private func surfaceGloss(pressed: Bool) -> LinearGradient {
        LinearGradient(
            colors: [Color.white.opacity(appearance.glossOpacity * (pressed ? 0.35 : 1)), .clear],
            startPoint: .top,
            endPoint: .center
        )
    }

    @ViewBuilder
    private func background(pressed: Bool) -> some View {
        switch kind {
        case .primary:
            shape.fill(pressedWell(Theme.primary, pressed: pressed))
                .overlay(shape.fill(surfaceGloss(pressed: pressed)))
        case .secondary:
            shape
                .fill(pressedWell(isOn ? AnyShapeStyle(Theme.primary.opacity(appearance.activeFillOpacity)) : AnyShapeStyle(appearance.secondaryFill), pressed: pressed))
                .overlay(shape.fill(backlight))
                .overlay(shape.fill(surfaceGloss(pressed: pressed)))
        }
    }

    /// Pool of primary light centered under the glyph of an active secondary
    /// button, fading out before the rim — the lamp behind the button cap.
    private var backlight: RadialGradient {
        let opacity = isOn ? appearance.activeBacklightOpacity : 0
        return RadialGradient(
            colors: [Theme.primary.opacity(opacity), .clear],
            center: .center,
            startRadius: 0,
            endRadius: diameter * 0.62
        )
    }

    /// Wraps a fill so it casts a dark inner shadow from the top while pressed,
    /// making the face read as sunk below the rim rather than merely dimmed.
    private func pressedWell(_ style: some ShapeStyle, pressed: Bool) -> AnyShapeStyle {
        guard pressed, appearance.pressedInnerShadowOpacity > 0 else { return AnyShapeStyle(style) }
        return AnyShapeStyle(style.shadow(.inner(
            color: .black.opacity(appearance.pressedInnerShadowOpacity),
            radius: appearance.pressedInnerShadowRadius,
            y: appearance.pressedInnerShadowY
        )))
    }

    // Crisp beveled rim matching the track index badge: bright along the top
    // edge fading to a dark bottom edge, encircling the whole button. While
    // pressed the rim inverts (dark top, light bottom) so the button reads as
    // pushed into the surface rather than raised.
    private func border(pressed: Bool) -> some View {
        let raised: [Color] = [
            .white.opacity(appearance.bevelTopOpacity),
            .white.opacity(appearance.bevelTopOpacity * 0.24),
            .black.opacity(appearance.bevelBottomOpacity)
        ]
        return shape.strokeBorder(
            LinearGradient(
                colors: pressed ? raised.reversed() : raised,
                startPoint: .top,
                endPoint: .bottom
            ),
            lineWidth: appearance.bevelWidth
        )
    }
}

/// Draws a string of digits, colons, and minus signs as a slanted
/// seven-segment LED display: every cell shows all of its segments as faint
/// "ghosts" (the unlit LED material) with the active ones lit and glowing.
/// Understands `0`–`9`, `:`, and `-`; anything else renders as a blank cell.
struct SevenSegmentDisplay: View {
    let text: String
    var digitHeight: CGFloat

    /// Light mode renders as an LCD (dark ink segments that cast a soft shadow
    /// onto the pale glass), dark mode as an LED (glowing segments).
    @Environment(\.colorScheme) private var colorScheme

    // MARK: Metrics (all derived from digitHeight so the display scales as one)

    private static let digitWidthRatio: CGFloat = 0.56
    private static let colonWidthRatio: CGFloat = 0.24
    private static let spacingRatio: CGFloat = 0.24
    private var thickness: CGFloat { digitHeight * 0.15 }
    private var cellSpacing: CGFloat { digitHeight * Self.spacingRatio }
    /// Rightward lean of the digits (tangent of the slant angle), the classic
    /// italic cant of LED clock faces.
    private static let skew: CGFloat = 0.10

    private var glyphs: [Character] { Array(text) }

    private func width(of glyph: Character) -> CGFloat {
        Self.widthRatio(of: glyph) * digitHeight
    }

    private static func widthRatio(of glyph: Character) -> CGFloat {
        glyph == ":" ? colonWidthRatio : digitWidthRatio
    }

    static func width(of text: String, digitHeight: CGFloat) -> CGFloat {
        let cells = text.reduce(CGFloat.zero) { $0 + widthRatio(of: $1) }
        let gaps = spacingRatio * CGFloat(max(text.count - 1, 0))
        // The slant pushes the top of the leftmost cell past the layout origin,
        // so reserve the overhang.
        return (cells + gaps + skew) * digitHeight
    }

    /// Extra canvas margin on every side so the glow blur can trail off
    /// smoothly instead of being clipped hard at the digits' layout edge.
    /// Trimmed back out with negative padding so layout is unaffected.
    private var bleed: CGFloat { digitHeight * 0.5 }

    var body: some View {
        Canvas { context, size in
            context.translateBy(x: bleed, y: bleed)
            // Shear so cells lean right at the top while their baselines stay put.
            context.concatenate(CGAffineTransform(
                a: 1, b: 0, c: -Self.skew, d: 1, tx: Self.skew * digitHeight, ty: 0
            ))

            let isLED = colorScheme == .dark
            let segmentColor = Theme.readoutGlow

            // Unlit segments: softened a touch on the LED/LCD glass.
            var ghost = context
            ghost.addFilter(.blur(radius: thickness * 0.12))

            // LED: a wide halo of the segment color underneath the crisp fill.
            var glow = context
            glow.addFilter(.blur(radius: digitHeight * 0.17))

            // LCD: the ink layer floats just above the backing, dropping a
            // tight shadow down-right onto the glass.
            var shade = context
            shade.translateBy(x: 0.8, y: 1.2)
            shade.addFilter(.blur(radius: thickness * 0.35))

            var x: CGFloat = 0
            for glyph in glyphs {
                let cell = CGRect(x: x, y: 0, width: width(of: glyph), height: digitHeight)
                let lit = litPaths(for: glyph, in: cell)
                for path in unlitPaths(for: glyph, in: cell) {
                    ghost.fill(path, with: .color(segmentColor.opacity(0.14)))
                }
                for path in lit {
                    if isLED {
                        glow.fill(path, with: .color(segmentColor.opacity(0.95)))
                    } else {
                        shade.fill(path, with: .color(.black.opacity(0.30)))
                    }
                }
                for path in lit {
                    context.fill(path, with: .color(segmentColor))
                }
                x = cell.maxX + cellSpacing
            }
        }
        .frame(width: Self.width(of: text, digitHeight: digitHeight) + bleed * 2, height: digitHeight + bleed * 2)
        .padding(-bleed)
    }

    // MARK: Segment geometry

    private enum Segment: CaseIterable {
        case top, topRight, bottomRight, bottom, bottomLeft, topLeft, middle
    }

    private static let segmentMap: [Character: Set<Segment>] = [
        "0": [.top, .topRight, .bottomRight, .bottom, .bottomLeft, .topLeft],
        "1": [.topRight, .bottomRight],
        "2": [.top, .topRight, .middle, .bottomLeft, .bottom],
        "3": [.top, .topRight, .middle, .bottomRight, .bottom],
        "4": [.topLeft, .middle, .topRight, .bottomRight],
        "5": [.top, .topLeft, .middle, .bottomRight, .bottom],
        "6": [.top, .topLeft, .middle, .bottomLeft, .bottomRight, .bottom],
        "7": [.top, .topRight, .bottomRight],
        "8": Set(Segment.allCases),
        "9": [.top, .topRight, .bottomRight, .bottom, .topLeft, .middle],
        "-": [.middle]
    ]

    private func litPaths(for glyph: Character, in cell: CGRect) -> [Path] {
        if glyph == ":" { return colonDots(in: cell) }
        guard let segments = Self.segmentMap[glyph] else { return [] }
        return segments.map { path(for: $0, in: cell) }
    }

    private func unlitPaths(for glyph: Character, in cell: CGRect) -> [Path] {
        if glyph == ":" { return [] }
        let lit = Self.segmentMap[glyph] ?? []
        return Segment.allCases.filter { !lit.contains($0) }.map { path(for: $0, in: cell) }
    }

    private func path(for segment: Segment, in cell: CGRect) -> Path {
        let half = thickness / 2
        // Breathing room between segment tips so they don't fuse at the corners.
        let gap = thickness * 0.42
        let left = cell.minX + half
        let right = cell.maxX - half
        let top = cell.minY + half
        let mid = cell.midY
        let bottom = cell.maxY - half

        switch segment {
        case .top:
            return horizontalSegment(fromX: left + gap, toX: right - gap, centerY: top)
        case .middle:
            return horizontalSegment(fromX: left + gap, toX: right - gap, centerY: mid)
        case .bottom:
            return horizontalSegment(fromX: left + gap, toX: right - gap, centerY: bottom)
        case .topLeft:
            return verticalSegment(fromY: top + gap, toY: mid - gap, centerX: left)
        case .topRight:
            return verticalSegment(fromY: top + gap, toY: mid - gap, centerX: right)
        case .bottomLeft:
            return verticalSegment(fromY: mid + gap, toY: bottom - gap, centerX: left)
        case .bottomRight:
            return verticalSegment(fromY: mid + gap, toY: bottom - gap, centerX: right)
        }
    }

    /// Elongated hexagon with pointed ends, the canonical LED segment shape.
    private func horizontalSegment(fromX xa: CGFloat, toX xb: CGFloat, centerY y: CGFloat) -> Path {
        let half = thickness / 2
        var path = Path()
        path.move(to: CGPoint(x: xa, y: y))
        path.addLine(to: CGPoint(x: xa + half, y: y - half))
        path.addLine(to: CGPoint(x: xb - half, y: y - half))
        path.addLine(to: CGPoint(x: xb, y: y))
        path.addLine(to: CGPoint(x: xb - half, y: y + half))
        path.addLine(to: CGPoint(x: xa + half, y: y + half))
        path.closeSubpath()
        return path
    }

    private func verticalSegment(fromY ya: CGFloat, toY yb: CGFloat, centerX x: CGFloat) -> Path {
        let half = thickness / 2
        var path = Path()
        path.move(to: CGPoint(x: x, y: ya))
        path.addLine(to: CGPoint(x: x + half, y: ya + half))
        path.addLine(to: CGPoint(x: x + half, y: yb - half))
        path.addLine(to: CGPoint(x: x, y: yb))
        path.addLine(to: CGPoint(x: x - half, y: yb - half))
        path.addLine(to: CGPoint(x: x - half, y: ya + half))
        path.closeSubpath()
        return path
    }

    private func colonDots(in cell: CGRect) -> [Path] {
        let side = thickness
        return [cell.height * 0.32, cell.height * 0.68].map { y in
            Path(ellipseIn: CGRect(
                x: cell.midX - side / 2,
                y: cell.minY + y - side / 2,
                width: side,
                height: side
            ))
        }
    }
}

// MARK: - A2 control bar

/// Showcase's control bar, shared by playlist and compare: the transport row
/// over the readout, on one surface. Stretches to any window width: the
/// centre group stays centred, the side buttons keep near the playlist's
/// centre group (`ControlBarMetrics.sideButtonCenterX`),
/// and the readout takes the width inside the 10 pt edge insets.
struct ControlBarLayout<Leading: View, Center: View, Trailing: View, Readout: View>: View {
    @Environment(\.controlBarTopPadding) private var topPadding
    @ViewBuilder let leading: Leading
    @ViewBuilder let center: Center
    @ViewBuilder let trailing: Trailing
    @ViewBuilder let readout: Readout

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                ControlBarTransportRow {
                    leading
                        .frame(width: ControlBarMetrics.sideSlotSize.width, height: ControlBarMetrics.sideSlotSize.height)
                    HStack(spacing: ControlBarMetrics.centerSpacing) { center }
                    trailing
                        .frame(width: ControlBarMetrics.sideSlotSize.width, height: ControlBarMetrics.sideSlotSize.height)
                }
                // 12 pt under the cover; 24 pt under the titlebar overlay so
                // the side buttons clear the window buttons and the layout button.
                .padding(.top, topPadding)
                readout
                    .padding(.horizontal, ControlBarMetrics.edgeInset)
                    .padding(.top, ControlBarMetrics.readoutTopSpacing)
                    .padding(.bottom, ControlBarMetrics.readoutBottomPadding)
            }
            // Raised deck: a light wash lifts the bar off the shared window
            // material. Decorative, so it must not take clicks from the drag
            // area behind it.
            .background(Theme.controlBarLift.allowsHitTesting(false))
            // The control bar doubles as the titlebar: clicks on empty bar
            // space drag the window.
            .background(WindowDragArea())
            // A window file drag shades the whole bar, buttons included.
            .overlay(FileDropShade(color: Theme.controlBarFileDropShade))
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension EnvironmentValues {
    /// An external file drag is over the main window.
    @Entry var isFileDropTargeted = false
    @Entry var controlBarTopPadding: CGFloat = TakesWindowPolicy.controlBarTopPaddingBelowArtwork
    @Entry var playerReveal: PlayerReveal?
}

struct PlayerReveal {
    let height: CGFloat
    let visibleHeight: CGFloat
}

/// The transport travels under the cover as the window opens or closes.
/// The divider belongs to the region below and follows the exposed edge.
struct WorkspacePlayer<Bar: View>: View {
    @Environment(\.playerReveal) private var reveal
    @Environment(\.layoutMorph) private var layoutMorph
    let isShown: Bool
    @ViewBuilder let bar: Bar

    var body: some View {
        // A layout change may end with the bar hidden; it stays for the way.
        let isShown = isShown || layoutMorph != nil
        Group {
            if isShown || reveal != nil { bar }
        }
        .workspaceReveal(height: reveal?.height, visibleHeight: reveal?.visibleHeight ?? (isShown ? nil : 0))
        .allowsHitTesting(isShown && reveal == nil)
        .disabled(!isShown || reveal != nil)
        .accessibilityHidden(!isShown || reveal != nil)
    }
}

extension View {
    /// Keeps the full-size view above the opening and clips the sliding edge.
    func workspaceReveal(height: CGFloat?, visibleHeight: CGFloat?) -> some View {
        frame(height: height)
            .geometryGroup()
            .offset(y: (visibleHeight ?? height ?? 0) - (height ?? 0))
            .frame(height: visibleHeight, alignment: .top)
            .clipped()
    }
}

/// The groove between the control bar and the content below (spec §3): a
/// dark edge over a reflected light edge, as half-point lines so the
/// divider keeps a 1 pt layout height. The only divider under the bar.
struct ControlBarDivider: View {
    nonisolated static let height: CGFloat = 1

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.transportDividerShadow)
            Rectangle().fill(Theme.transportDividerHighlight)
        }
        .frame(height: Self.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum TransportButtonSize {
    case regular
    /// Compact's header, where Shuffle, Blind and Repeat are titlebar keys,
    /// and the controls over the artwork.
    case mini

    /// Shuffle, Blind and Repeat.
    var sideGlyphSize: CGFloat { self == .regular ? 20 : 14 }
    var sideSlotSize: CGSize { self == .regular ? ControlBarMetrics.sideSlotSize : TitlebarSideButtonsMetrics.slotSize }

    @MainActor
    func style(for kind: CircleTransportButtonStyle.Kind) -> CircleTransportButtonStyle {
        switch (self, kind) {
        case (.regular, .primary):
            CircleTransportButtonStyle(
                kind: kind, diameter: ControlBarMetrics.primaryDiameter,
                glyphSize: ControlBarMetrics.primaryGlyphSize, pressedGlyphOffset: 1.5
            )
        case (.regular, .secondary):
            CircleTransportButtonStyle(
                kind: kind, diameter: ControlBarMetrics.secondaryDiameter, glyphSize: ControlBarMetrics.secondaryGlyphSize
            )
        case (.mini, .primary):
            CircleTransportButtonStyle(kind: kind, diameter: 32, glyphSize: 13, pressedGlyphOffset: 1)
        case (.mini, .secondary):
            CircleTransportButtonStyle(kind: kind, diameter: 26, glyphSize: 10)
        }
    }
}

/// Animates a button's symbol when it changes: the old one shrinks away as
/// the new one grows in, on the button's press timing. The system's symbol
/// replace effect is slower and limits how far it can be sped up.
private struct SymbolSwapTransition<Value: Hashable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        ZStack {
            content
                .id(value)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
        }
        .animation(reduceMotion ? nil : TransportButtonMotion.press, value: value)
    }
}

extension View {
    /// `value` identifies the symbol, so change it only when the symbol does.
    func symbolSwapTransition(_ value: some Hashable) -> some View {
        modifier(SymbolSwapTransition(value: value))
    }
}

struct TransportPlayButton: View {
    let coordinator: PlaylistCoordinator
    let size: TransportButtonSize
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        let isPlaying = coordinator.isPlaying
        let title = isPlaying ? "Pause" : "Play"
        let mode = coordinator.mode
        Button {
            if coordinator.mode == mode { coordinator.togglePlayback() }
        } label: {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
        }
        .buttonStyle(size.style(for: .primary))
        .disabled(!coordinator.canPlay)
        .help(title)
        .accessibilityLabel(title)
        .componentDebugLabel("Play", enabled: settings.showsComponentDebugLabels)
    }
}

/// The playlist's centre controls also appear over the artwork.
struct BasicTransportButtons: View {
    let coordinator: PlaylistCoordinator
    var size: TransportButtonSize = .regular
    var showsPrevious = true
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        if showsPrevious { stepButton(isNext: false) }
        TransportPlayButton(coordinator: coordinator, size: size)
        stepButton(isNext: true)
    }

    private func stepButton(isNext: Bool) -> some View {
        let direction = isNext ? "Next" : "Previous"
        let title = direction + " Track"
        return Button {
            guard coordinator.mode == .playlist else { return }
            if isNext { coordinator.next() } else { coordinator.previous() }
        } label: {
            Image(systemName: isNext ? "forward.end.fill" : "backward.end.fill")
        }
        .buttonStyle(size.style(for: .secondary))
        .disabled(isNext ? !coordinator.canNext : !coordinator.canPrevious)
        .help(title)
        .accessibilityLabel(title)
        .componentDebugLabel(direction, enabled: settings.showsComponentDebugLabels)
    }
}

/// Switches to the next version, or to the previous one with Shift. The glyph
/// flips while Shift is held.
struct SwitchTrackButton: View {
    /// A custom symbol in the asset catalog: playback runs along one lane,
    /// drops, and carries on in the lane below.
    nonisolated static let symbol = "SwitchTrack"

    let coordinator: PlaylistCoordinator
    let size: TransportButtonSize
    let showsDebugLabel: Bool
    @State private var selectsPrevious = false
    @State private var monitor: Any?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let style = size.style(for: .secondary)
        let title = selectsPrevious ? "Switch to Previous Track" : "Switch Track"
        Button {
            guard coordinator.mode.itemID != nil else { return }
            if SwitchTrackModifierPolicy.selectsPreviousTrack(currentEventFlags: NSApp.currentEvent?.modifierFlags) {
                coordinator.previous()
            } else {
                coordinator.next()
            }
        } label: {
            // Lowered by the same proportion as Switch & Repeat: its only
            // arrowhead is at the bottom, so centred by its outline it
            // looks high. The flip mirrors the offset too.
            Image(Self.symbol)
                .offset(y: style.glyphSize / 20)
                .scaleEffect(x: 1, y: selectsPrevious ? -1 : 1)
                .animation(reduceMotion ? nil : TransportButtonMotion.press, value: selectsPrevious)
        }
        .buttonStyle(style)
        .disabled(!coordinator.controller.session.canSwitchPlayback)
        .help(title)
        .accessibilityLabel(title)
        .componentDebugLabel("Switch Track", enabled: showsDebugLabel)
        .onAppear(perform: startMonitoring)
        .onDisappear(perform: stopMonitoring)
        // Keys pressed or released in another app send no event here.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            selectsPrevious = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            update(NSEvent.modifierFlags)
        }
    }

    /// An event monitor, because `onModifierKeysChanged` depends on focus.
    private func startMonitoring() {
        guard monitor == nil else { return }
        if NSApp.isActive { update(NSEvent.modifierFlags) }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            update(event.modifierFlags)
            return event
        }
    }

    private func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        selectsPrevious = false
    }

    private func update(_ flags: NSEvent.ModifierFlags) {
        selectsPrevious = SwitchTrackModifierPolicy.selectsPreviousTrack(currentEventFlags: flags, fallbackFlags: [])
    }
}

/// Compare's controls are shared by the player and the artwork overlay.
@MainActor
struct CompareTransportButtons {
    let coordinator: PlaylistCoordinator
    let showsDebugLabels: Bool

    private var controller: PlaybackController { coordinator.controller }

    @ViewBuilder func center(size: TransportButtonSize = .regular) -> some View {
        TransportPlayButton(coordinator: coordinator, size: size)
        SwitchTrackButton(coordinator: coordinator, size: size, showsDebugLabel: showsDebugLabels)
    }

    func repeatMode(size: TransportButtonSize = .regular) -> some View {
        let mode = controller.session.repeatMode
        return Button {
            if coordinator.mode.itemID != nil { coordinator.cycleRepeatMode() }
        } label: {
            // Centred by its outline, Switch & Repeat looks high beside
            // Repeat: its only arrowhead is at the bottom. This lowers it
            // by 1 pt at 20 pt. SwiftUI centres the symbol by its
            // ink, so an offset inside the SVG has no effect.
            ControlBarRepeatSymbol.image(for: mode)
                .offset(y: mode == .switchAndRepeat ? size.sideGlyphSize / 20 : 0)
                .symbolSwapTransition(mode)
        }
        .buttonStyle(ControlBarSideButtonStyle(isOn: mode != .off, size: size))
        .disabled(!controller.session.isPlayable)
        .help(Self.repeatHelp(for: mode))
        .accessibilityLabel("Repeat")
        .accessibilityValue(Self.repeatModeName(for: mode))
        .componentDebugLabel("Repeat", enabled: showsDebugLabels)
    }

    func blindListening(size: TransportButtonSize = .regular) -> some View {
        let isOn = controller.session.isBlindListeningModeEnabled
        return Button {
            if coordinator.mode.itemID != nil { controller.toggleBlindListeningMode() }
        } label: {
            // The custom symbol sits high in its box; nudged down by the
            // same proportion as at v2.9.0's 15 pt.
            (isOn ? Image("BlindListening") : Image(systemName: "eye"))
                .offset(y: isOn ? 2.5 * size.sideGlyphSize / 15 : 0)
                .symbolSwapTransition(isOn)
        }
        .buttonStyle(ControlBarSideButtonStyle(isOn: isOn, size: size))
        .disabled(!controller.session.canToggleBlindListeningMode)
        .help("Blind Listening Mode")
        .accessibilityLabel("Blind Listening Mode")
        .accessibilityValue(isOn ? "On" : "Off")
        .componentDebugLabel("Blind Listening Mode", enabled: showsDebugLabels)
    }

    private static func repeatModeName(for mode: RepeatMode) -> String {
        switch mode {
        case .off: return "Off"
        case .one: return "One"
        case .switchAndRepeat: return "Switch & Repeat"
        }
    }

    private static func repeatHelp(for mode: RepeatMode) -> String {
        "Repeat: \(repeatModeName(for: mode))"
    }
}

/// Shuffle, Blind and Repeat (spec §5.1; side-button lamps spec §2–3, no
/// lamp): a plain icon, no circle, centred in its side slot: 20 pt in
/// 30 × 40 pt. Off, the glyph is the dimmed off colour; on, it lights
/// (`Theme.sideButtonLitGlyph` with `SideButtonAppearance.glyphGlow`).
/// In Compact's titlebar it is a key (`TitlebarKeys`), 14 pt in 28 × 22 pt.
struct ControlBarSideButtonStyle: ButtonStyle {
    var isOn = false
    var size: TransportButtonSize = .regular

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.transportAppearance) private var transportAppearance

    func makeBody(configuration: Configuration) -> some View {
        let appearance = transportAppearance.sideButton(for: colorScheme)
        let glow = isOn && isEnabled
        let isTitlebarKey = size == .mini
        let layers = isTitlebarKey && colorScheme == .light ? TitlebarKeys.lightGlow : appearance.glyphGlow
        return configuration.label
            .font(.system(size: size.sideGlyphSize, weight: .medium))
            .foregroundStyle(isTitlebarKey ? titlebarGlyphStyle : glyphStyle(appearance))
            .sideButtonGlyphGlow(glow ? layers : [])
            .offset(y: isTitlebarKey && configuration.isPressed ? TransportButtonMotion.pressedGlyphOffset : 0)
            .frame(width: size.sideSlotSize.width, height: size.sideSlotSize.height)
            .contentShape(Rectangle())
            // A titlebar key sinks, and dims only if its face is already down.
            .opacity(isEnabled ? (configuration.isPressed && (glow || !isTitlebarKey) ? 0.55 : 1) : 0.35)
            .animation(TransportButtonMotion.press, value: [configuration.isPressed, isTitlebarKey && glow])
            .titlebarKey(glow ? .lit : configuration.isPressed ? .pressed : .raised)
    }

    /// Off is as bright as Previous and Next, so only a disabled button
    /// looks disabled.
    private var titlebarGlyphStyle: AnyShapeStyle {
        AnyShapeStyle(isOn && isEnabled ? Theme.titlebarLitGlyph : Theme.transportGlyph)
    }

    private func glyphStyle(_ appearance: SideButtonAppearance) -> AnyShapeStyle {
        if isOn { return AnyShapeStyle(Theme.sideButtonLitGlyph) }
        if let off = appearance.offGlyph { return AnyShapeStyle(off) }
        return AnyShapeStyle(.secondary)
    }
}

extension View {
    /// The lit side-button glyph's glow layers.
    /// Pass an empty array for none.
    func sideButtonGlyphGlow(_ layers: [GlowLayer]) -> some View {
        // A fixed number of shadow modifiers keeps the view's identity stable
        // between on and off.
        func layer(_ index: Int) -> GlowLayer? {
            layers.indices.contains(index) ? layers[index] : nil
        }
        return self
            .shadow(color: layer(0).map { $0.color.opacity($0.opacity) } ?? .clear, radius: layer(0)?.radius ?? 0)
            .shadow(color: layer(1).map { $0.color.opacity($0.opacity) } ?? .clear, radius: layer(1)?.radius ?? 0)
            .shadow(color: layer(2).map { $0.color.opacity($0.opacity) } ?? .clear, radius: layer(2)?.radius ?? 0)
    }
}

/// The side buttons' glyphs that change with the repeat mode (side-button
/// lamps spec §4): every lit Repeat names its mode.
enum ControlBarRepeatSymbol {
    /// A custom symbol in the asset catalog: a path that turns back, then
    /// plays on. One merged outline, so translucent tints stay even.
    nonisolated static let switchAndRepeat = "SwitchAndRepeat"

    nonisolated static func compare(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: return "repeat"
        case .one: return "repeat.1"
        case .switchAndRepeat: return switchAndRepeat
        }
    }

    static func image(for mode: RepeatMode) -> Image {
        let name = compare(mode)
        return mode == .switchAndRepeat ? Image(name) : Image(systemName: name)
    }
}

/// The transport row: the centre group centred, and the two side buttons
/// (Shuffle or Blind, and Repeat) each centred between its window edge and
/// the playlist's Previous · Play · Next group. Compare keeps the same side
/// positions even though its centre group (Play · Switch Track) is narrower,
/// so Blind and Repeat don't move between modes. Spans the full bar width.
/// Expects three subviews: leading, centre group, trailing.
struct ControlBarTransportRow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(
            width: proposal.width ?? sizes.reduce(0) { $0 + $1.width },
            height: sizes.map(\.height).max() ?? 0
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let sideCenter = ControlBarMetrics.sideButtonCenterX(barWidth: bounds.width)
        let xs = [bounds.minX + sideCenter, bounds.midX, bounds.maxX - sideCenter]
        for (subview, x) in zip(subviews, xs) {
            subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .center, proposal: .unspecified)
        }
    }
}

/// A2 control-bar metrics (spec §3, §5.1) and v2.9.0's transport button
/// sizes.
enum ControlBarMetrics {
    static let edgeInset: CGFloat = 10
    /// Shuffle/Blind and Repeat: a 20 pt glyph's hit area.
    static let sideSlotSize = CGSize(width: 30, height: 40)
    static let centerSpacing: CGFloat = 12
    /// The gap from the transport row to the readout, and from the readout
    /// to the divider.
    static let readoutTopSpacing: CGFloat = 10
    static let readoutBottomPadding: CGFloat = 10
    static let primaryDiameter: CGFloat = 56
    static let primaryGlyphSize: CGFloat = 22
    static let secondaryDiameter: CGFloat = 40
    static let secondaryGlyphSize: CGFloat = 15

    /// The playlist's Previous · Play · Next group (160 pt), which places the
    /// side buttons in both modes.
    static let playlistCenterGroupWidth = secondaryDiameter * 2 + primaryDiameter + centerSpacing * 2
    /// Each centred side slot has the standard inset on both sides at the minimum.
    static let minimumWidth = playlistCenterGroupWidth + 2 * (sideSlotSize.width + 2 * edgeInset)

    /// From a side button's centre to the playlist's centre group: 50 pt.
    static let maximumSideButtonDistance = (TakesWindowPolicy.defaultWidth - playlistCenterGroupWidth) / 4

    /// A side button's centre, from its window edge: midway between the edge
    /// and the playlist's centre group up to the default window width, and
    /// the same distance from the group in a wider one.
    static func sideButtonCenterX(barWidth: CGFloat) -> CGFloat {
        let margin = (barWidth - playlistCenterGroupWidth) / 2
        return max(margin - min(margin / 2, maximumSideButtonDistance), sideSlotSize.width / 2)
    }
}

/// Debug panel (surfaced in an inspector via Debug ▸ Appearance Tuner) for
/// live-adjusting the transport button surface treatment while the app runs.
struct AppearanceTunerView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        let badge = $settings.indexBadgeAppearance
        let badgeDefaults = IndexBadgeAppearance()
        return Form {
            buttonSection("Primary Button — Light", $settings.transportAppearance.lightPrimary,
                          defaults: TransportAppearance().lightPrimary, showFill: false)
            buttonSection("Secondary Buttons — Light", $settings.transportAppearance.lightSecondary,
                          defaults: TransportAppearance().lightSecondary, showFill: true)
            buttonSection("Primary Button — Dark", $settings.transportAppearance.darkPrimary,
                          defaults: TransportAppearance().darkPrimary, showFill: false)
            buttonSection("Secondary Buttons — Dark", $settings.transportAppearance.darkSecondary,
                          defaults: TransportAppearance().darkSecondary, showFill: true)
            sideButtonSection("Side Buttons — Light", $settings.transportAppearance.lightSideButton,
                              defaults: TransportAppearance().lightSideButton)
            sideButtonSection("Side Buttons — Dark", $settings.transportAppearance.darkSideButton,
                              defaults: TransportAppearance().darkSideButton)
            Section("Index Badge") {
                tuner("Bevel width", value: badge.bevelWidth, in: 0...4, default: badgeDefaults.bevelWidth)
                tuner("Bevel top", value: badge.bevelTopOpacity, in: 0...1, default: badgeDefaults.bevelTopOpacity)
                tuner("Bevel bottom", value: badge.bevelBottomOpacity, in: 0...1, default: badgeDefaults.bevelBottomOpacity)
                tuner("Shadow opacity", value: badge.shadowOpacity, in: 0...1, default: badgeDefaults.shadowOpacity)
                tuner("Shadow radius", value: badge.shadowRadius, in: 0...8, default: badgeDefaults.shadowRadius)
                tuner("Shadow y", value: badge.shadowY, in: -4...4, default: badgeDefaults.shadowY)
            }
            Section {
                Button("Reset All to Defaults") {
                    settings.transportAppearance = TransportAppearance()
                    settings.indexBadgeAppearance = IndexBadgeAppearance()
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Appearance")
    }

    @ViewBuilder
    private func buttonSection(_ title: String, _ b: Binding<TransportButtonAppearance>,
                               defaults d: TransportButtonAppearance, showFill: Bool) -> some View {
        Section(title) {
            tuner("Gloss", value: b.glossOpacity, in: 0...1, default: d.glossOpacity)
            tuner("Bevel width", value: b.bevelWidth, in: 0...4, default: d.bevelWidth)
            tuner("Bevel top", value: b.bevelTopOpacity, in: 0...1, default: d.bevelTopOpacity)
            tuner("Bevel bottom", value: b.bevelBottomOpacity, in: 0...1, default: d.bevelBottomOpacity)
            if showFill {
                HStack(spacing: 6) {
                    ColorPicker("Fill", selection: b.secondaryFill, supportsOpacity: true)
                        .font(.caption)
                    Spacer()
                    resetButton(disabled: false) { b.secondaryFill.wrappedValue = d.secondaryFill }
                }
                tuner("Active highlight", value: b.activeFillOpacity, in: 0...1, default: d.activeFillOpacity)
                tuner("Active glyph glow", value: b.activeGlyphGlowOpacity, in: 0...1, default: d.activeGlyphGlowOpacity)
                tuner("Active glow radius", value: b.activeGlyphGlowRadius, in: 0...12, default: d.activeGlyphGlowRadius)
                tuner("Active glyph bloom", value: b.activeGlyphBloomOpacity, in: 0...1, default: d.activeGlyphBloomOpacity)
                tuner("Active bloom radius", value: b.activeGlyphBloomRadius, in: 0...16, default: d.activeGlyphBloomRadius)
                tuner("Active backlight", value: b.activeBacklightOpacity, in: 0...1, default: d.activeBacklightOpacity)
                tuner("Active spill", value: b.activeSpillOpacity, in: 0...1, default: d.activeSpillOpacity)
                tuner("Active spill radius", value: b.activeSpillRadius, in: 0...16, default: d.activeSpillRadius)
            }
            tuner("Inset dark opacity", value: b.insetDarkOpacity, in: 0...1, default: d.insetDarkOpacity)
            tuner("Inset dark radius", value: b.insetDarkRadius, in: 0...8, default: d.insetDarkRadius)
            tuner("Inset dark y", value: b.insetDarkY, in: -4...4, default: d.insetDarkY)
            tuner("Inset light opacity", value: b.insetLightOpacity, in: 0...1, default: d.insetLightOpacity)
            tuner("Inset light radius", value: b.insetLightRadius, in: 0...8, default: d.insetLightRadius)
            tuner("Inset light y", value: b.insetLightY, in: -4...4, default: d.insetLightY)
            tuner("Pressed inner shadow", value: b.pressedInnerShadowOpacity, in: 0...1, default: d.pressedInnerShadowOpacity)
            tuner("Pressed inner radius", value: b.pressedInnerShadowRadius, in: 0...8, default: d.pressedInnerShadowRadius)
            tuner("Pressed inner y", value: b.pressedInnerShadowY, in: -4...4, default: d.pressedInnerShadowY)
        }
    }

    @ViewBuilder
    private func sideButtonSection(_ title: String, _ b: Binding<SideButtonAppearance>,
                                   defaults d: SideButtonAppearance) -> some View {
        Section(title) {
            ForEach(d.glyphGlow.indices, id: \.self) { i in
                tuner("Glyph glow \(i + 1)", value: b.glyphGlow[i].opacity, in: 0...1, default: d.glyphGlow[i].opacity)
                tuner("Glyph glow \(i + 1) radius", value: b.glyphGlow[i].radius, in: 0...16, default: d.glyphGlow[i].radius)
            }
        }
    }

    private func tuner(_ label: String, value: Binding<Double>, in range: ClosedRange<Double>, default def: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            HStack(spacing: 6) {
                Slider(value: value, in: range)
                resetButton(disabled: value.wrappedValue == def) { value.wrappedValue = def }
            }
        }
    }

    /// Small inline reset control shown beside each slider / the fill picker.
    private func resetButton(disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "arrow.counterclockwise")
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .disabled(disabled)
        .help("Reset to default")
    }
}
