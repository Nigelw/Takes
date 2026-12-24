import AppKit
import SwiftUI

extension NSAppearance {
    /// Whether this appearance resolves to a dark variant, used by the dynamic
    /// color providers below so every token adapts to light/dark automatically.
    var isDark: Bool {
        bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}

/// Central palette and semantic color tokens for the Takes redesign.
///
/// Everything visual draws from here so the primary (indigo) and secondary
/// (amber in light mode, cyan in dark) hues stay consistent across the
/// control bar, timeline, and rows.
/// Colors are built from `NSColor` dynamic providers so a single token yields
/// the right value in light and dark mode.
enum Theme {
    private static func dynamic(
        light: (r: Double, g: Double, b: Double),
        dark: (r: Double, g: Double, b: Double)
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.isDark ? dark : light
            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
        })
    }

    // MARK: Brand hues

    /// Indigo-purple pulled from `UI Colors.png` (#6C63E9). Active track,
    /// active buttons, active waveform.
    static let primary = dynamic(
        light: (0.424, 0.388, 0.914), // #6C63E9
        dark: (0.561, 0.529, 0.961)   // #8F87F5
    )

    /// The glyph of Previous, Next, Switch Track and the titlebar's keys.
    static let transportGlyph = Color.primary.opacity(0.75)

    /// Lit glyph of an engaged secondary transport button. In dark mode the
    /// glyph is pushed well past `primary` toward white so it reads as the hot
    /// core of an LED inside its indigo glow; in light mode the surrounding
    /// fill is pale, so the saturated `primary` hue itself is the lit read and
    /// the glow layers do the emitting.
    static let primaryLitGlyph = dynamic(
        light: (0.424, 0.388, 0.914), // #6C63E9 — matches primary
        dark: (0.855, 0.843, 1.0)     // #DAD7FF — near-white indigo core
    )

    /// Lit glyph of an engaged side button (Shuffle, Blind, Repeat) and of
    /// the titlebar artwork toggle (side-button lamps spec §3). Dark is
    /// brighter than `primaryLitGlyph`, near-white over its three-layer glow;
    /// light is `primary`, as before.
    static let sideButtonLitGlyph = dynamic(
        light: (0.424, 0.388, 0.914), // #6C63E9
        dark: (0.957, 0.949, 1.0)     // #F4F2FF
    )

    /// The same on a titlebar key. Light is deeper than `primary`, to stand
    /// out on the lit key's lavender.
    static let titlebarLitGlyph = dynamic(
        light: (0.353, 0.310, 0.949), // #5A4FF2
        dark: (0.957, 0.949, 1.0)     // #F4F2FF
    )

    /// Accent for the playhead and the loop-selection highlight. Tied to the
    /// transport readout's display color (`readoutGlass`/`readoutGlow`): amber
    /// in light mode, LED cyan in dark. The light amber is deepened a touch
    /// from the glass color so a 2pt line holds up on light backgrounds.
    static let secondary = dynamic(
        light: (0.871, 0.557, 0.118), // #DE8E1E
        dark: (0.220, 0.831, 0.902)   // #38D4E6
    )

    // MARK: Semantic tokens

    private static func dynamicAlpha(
        light: (r: Double, g: Double, b: Double, a: Double),
        dark: (r: Double, g: Double, b: Double, a: Double)
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.isDark ? dark : light
            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
        })
    }

    /// Behind the active compare lane (A2 §8): primary at 11% in dark, as on
    /// the canvas, and 10% of the light primary, the playlist's now-playing
    /// strength on the pale well.
    static let activeLaneFill = dynamicAlpha(
        light: (0.424, 0.388, 0.914, 0.10),
        dark: (0.561, 0.529, 0.961, 0.11)
    )

    /// The ruler's bottom border and each lane's bottom divider: a line a step
    /// darker than the well (the canvas's #18181A on #1F1F21 in dark).
    static let laneDivider = dynamicAlpha(
        light: (0, 0, 0, 0.1),
        dark: (0, 0, 0, 0.3)
    )

    /// The lane strip's offset field box: the canvas's near-black at 85% with
    /// a #3C3C40 hairline in dark; a white box with a soft hairline in light.
    static let laneOffsetFieldFill = dynamicAlpha(
        light: (1, 1, 1, 0.85),
        dark: (0.078, 0.078, 0.086, 0.85)
    )
    static let laneOffsetFieldBorder = dynamicAlpha(
        light: (0, 0, 0, 0.16),
        dark: (0.235, 0.235, 0.251, 1)
    )

    /// The compare lane strip's band (canvas option F): a faint fill across
    /// the strip's full width and height, marking where a click switches
    /// tracks and a drag starts. White 2.5% in dark (black 3% in light),
    /// 6% (5.5%) under the pointer; on the active lane, primary 8%, 14%
    /// under the pointer, over the active lane fill.
    static func laneStripBand(isActive: Bool, isHovered: Bool) -> Color {
        switch (isActive, isHovered) {
        case (false, false): laneStripBandRest
        case (false, true): laneStripBandHover
        case (true, false): laneStripBandActive
        case (true, true): laneStripBandActiveHover
        }
    }

    private static let laneStripBandRest = dynamicAlpha(
        light: (0, 0, 0, 0.03),
        dark: (1, 1, 1, 0.025)
    )
    private static let laneStripBandHover = dynamicAlpha(
        light: (0, 0, 0, 0.055),
        dark: (1, 1, 1, 0.06)
    )
    private static let laneStripBandActive = dynamicAlpha(
        light: (0.424, 0.388, 0.914, 0.08),
        dark: (0.561, 0.529, 0.961, 0.08)
    )
    private static let laneStripBandActiveHover = dynamicAlpha(
        light: (0.424, 0.388, 0.914, 0.14),
        dark: (0.561, 0.529, 0.961, 0.14)
    )

    /// Neutral fill for the index badge on an inactive row (the active row uses
    /// `primary`). Kept subtle so the number reads without competing with the title.
    static let indexBadgeInactiveFill = dynamic(
        light: (0.90, 0.90, 0.92),
        dark: (0.24, 0.24, 0.27)
    )

    /// Surface fill for the secondary transport buttons (Switch Track, Repeat)
    /// and the readout bezel plate when not engaged. Distinct from the bar
    /// surface so they read as tactile controls rather than blending in.
    /// These sit on the lifted control bar, so `controlBarLift`'s white
    /// wash (25% light / 5.5% dark) is pre-composited into the values to keep
    /// the control-to-bar contrast that was tuned before the lift existed.
    static let transportButtonFill = dynamic(
        light: (0.974, 0.976, 0.985),
        dark: (0.263, 0.272, 0.310)
    )

    /// Neutral fill behind loaded cover artwork. Without artwork the cover
    /// shows the record placeholder on its own ground (`RecordPlaceholder`).
    static let artworkPlaceholderFill = dynamic(
        light: (0.88, 0.88, 0.90),
        dark: (0.10, 0.10, 0.11)
    )

    /// Waveform color for inactive (non-selected) tracks.
    /// Rejected and missing compare lanes' hatching (culling §9.1): white
    /// 6% in dark, black 6% in light.
    static let laneHatch = NSColor(name: nil) { appearance in
        appearance.isDark ? NSColor(white: 1, alpha: 0.06) : NSColor(white: 0, alpha: 0.06)
    }

    static let waveformInactive = dynamic(
        light: (0.52, 0.52, 0.56),
        dark: (0.60, 0.60, 0.64)
    )

    /// Hairline separators between full-bleed regions and rows.
    static let hairline = Color(nsColor: .separatorColor)

    /// Major and minor timeline ruler ticks.
    static let timelineRulerTick = Color.secondary.opacity(0.45)

    /// Dark upper edge of the recessed groove between the control bar and timeline.
    static let transportDividerShadow = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor(srgbRed: 0, green: 0, blue: 0, alpha: appearance.isDark ? 0.62 : 0.18)
    })

    /// Reflected lower edge of the groove, completing the two-edge bevel.
    static let transportDividerHighlight = whiteAlpha(light: 0.68, dark: 0.12)

    /// Faint light wash over the control bar so it sits a step above the
    /// timeline well its shadow falls onto. Carries the split in dark mode
    /// (lighter reads as nearer); in light mode `timelineWellShade` does most
    /// of the work and this stays close to invisible.
    static let controlBarLift = whiteAlpha(light: 0.25, dark: 0.055)

    /// File-drop shade for the regions around the drop highlight (the cover
    /// and the control bar): black 10% in both appearances, so they read as
    /// part of the drop target without competing with the list's or lanes'
    /// accent glow.
    static let fileDropShade = Color.black.opacity(0.10)

    /// The control bar's file-drop shade: 20% in dark, where 10% barely
    /// shows against the dark bar; 10% in light, like the cover.
    static let controlBarFileDropShade = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor(srgbRed: 0, green: 0, blue: 0, alpha: appearance.isDark ? 0.20 : 0.10)
    })

    /// Faint dark scrim over the tracks/timeline area, recessing it beneath
    /// the control bar. Laid over the shared window material rather than
    /// replacing it, so both regions keep the same desktop-tinted vibrancy.
    static let timelineWellShade = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor(srgbRed: 0, green: 0, blue: 0, alpha: appearance.isDark ? 0.18 : 0.04)
    })

    /// The bottom bar's surface (A2 §7): the well's scrim (black 18% dark,
    /// 4% light), a step darker than the control bar and the same as the
    /// playlist behind it, as the canvas draws it (#222224 in dark).
    static let bottomBarSurface = timelineWellShade

    /// The bottom bar's top hairline: the lane divider's line (the canvas's
    /// #18181A in dark, black 10% in light).
    static let bottomBarHairline = laneDivider

    // MARK: Beveled transport readout

    /// Fill for the transport time readout panel.
    static let readoutSurface = dynamic(
        light: (0.898, 0.910, 0.937), // #E5E8EF
        dark: (0.047, 0.055, 0.071)   // #0C0E12
    )

    private static func whiteAlpha(light: Double, dark: Double) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            NSColor(srgbRed: 1, green: 1, blue: 1, alpha: appearance.isDark ? dark : light)
        })
    }

    /// Bright light edge of the readout, also used to engrave the digits.
    static let readoutHighlight = whiteAlpha(light: 0.72, dark: 0.08)

    /// Glass window of the transport time readout. Two different machines:
    /// light mode is a 90s amber-backlit LCD (the Alesis/Yamaha rack look),
    /// dark mode the unlit near-black glass of an LED display.
    static let readoutGlass = dynamic(
        light: (0.922, 0.647, 0.235), // #EBA53C
        dark: (0.027, 0.031, 0.043)   // #07080B
    )

    /// Seven-segment digit color: dark warm-brown LCD ink on the amber glass
    /// in light mode, glowing LED cyan in dark mode.
    static let readoutGlow = dynamic(
        light: (0.243, 0.145, 0.055), // #3E250E
        dark: (0.220, 0.831, 0.902)   // #38D4E6
    )

    /// Deeper brown for the playlist title's sparse dots on amber glass.
    static let lcdTitleInk = Color(.sRGB, red: 48 / 255, green: 25 / 255, blue: 4 / 255)

    /// Soft recessed inner-shadow edge of the readout.
    static let readoutShadow = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.64)
            : NSColor(srgbRed: 96 / 255, green: 104 / 255, blue: 125 / 255, alpha: 0.28)
    })
}

/// Playlist row colors (A2 spec §6). `NSColor`s because the playlist table is
/// AppKit. Dark values come from the design canvas; light values are their
/// counterparts on the pale list (§13): stacked-card edges step toward the
/// background instead of away from it, and tints use the light primary.
enum PlaylistRowPalette {
    private static func dynamic(
        light: (r: Double, g: Double, b: Double, a: Double),
        dark: (r: Double, g: Double, b: Double, a: Double)
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let c = appearance.isDark ? dark : light
            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
        }
    }

    // `Theme.primary`: #6C63E9 light, #8F87F5 dark.
    private static let primaryLight = (r: 0.424, g: 0.388, b: 0.914)
    private static let primaryDark = (r: 0.561, g: 0.529, b: 0.961)

    private static func primary(lightAlpha: Double, darkAlpha: Double) -> NSColor {
        dynamic(
            light: (primaryLight.r, primaryLight.g, primaryLight.b, lightAlpha),
            dark: (primaryDark.r, primaryDark.g, primaryDark.b, darkAlpha)
        )
    }

    /// Now playing has no row background (culling spec §9.1): the title,
    /// metadata, duration and speaker take the tint instead. The title is
    /// #4F46C8 light, #C4BFFF dark.
    static let nowPlayingTitle = dynamic(light: (0.310, 0.275, 0.784, 1), dark: (0.769, 0.749, 1.0, 1))
    /// The now-playing row's metadata, format and duration: #7A73D6 / #9C97D6.
    static let nowPlayingDetail = dynamic(light: (0.478, 0.451, 0.839, 1), dark: (0.612, 0.592, 0.839, 1))
    /// The speaker over the now-playing artwork's scrim: #E4E1FF / #C4BFFF.
    /// In a version row's mark column it takes `nowPlayingTitle`.
    static let nowPlayingSpeaker = dynamic(light: (1, 1, 1, 1), dark: (0.957, 0.949, 1.0, 1))
    /// The speaker's glow over the artwork's scrim.
    static let nowPlayingSpeakerGlow: NSShadow = {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(srgbRed: 0.769, green: 0.749, blue: 1.0, alpha: 0.95)
        shadow.shadowBlurRadius = 4
        shadow.shadowOffset = .zero
        return shadow
    }()

    /// Rejected and missing rows dim to the same level (culling §4.3):
    /// title #9E9EA4 / #6E6E74, details #B2B2B7 / #56565B.
    static let dimmedTitle = dynamic(light: (0.620, 0.620, 0.643, 1), dark: (0.431, 0.431, 0.455, 1))
    static let dimmedDetail = dynamic(light: (0.698, 0.698, 0.718, 1), dark: (0.337, 0.337, 0.357, 1))
    /// A dimmed item's thumbnail goes greyscale at this opacity.
    static let dimmedThumbnailOpacity: CGFloat = 0.45
    /// A selected rejected or missing row keeps the selection colours with
    /// its text at this opacity.
    static let selectedDimmedTextOpacity: CGFloat = 0.65
    /// The rejection indicator: a filled grey circle with a knocked-out ×
    /// (#8E8E93 light, #C7C7CC dark), on track artwork, in a version row's
    /// mark column and in a compare lane's strip.
    static let rejectionBadge = dynamic(light: (0.557, 0.557, 0.576, 1), dark: (0.780, 0.780, 0.800, 1))
    /// Behind the hovered row.
    static let hoverFill = dynamic(light: (0, 0, 0, 0.04), dark: (1, 1, 1, 0.05))
    /// The unselected lifted row's surface.
    static let dragRowSurface = dynamic(light: (0.96, 0.96, 0.97, 0.98), dark: (0.18, 0.18, 0.19, 0.98))
    /// Drop-on-item target: a tinted fill inside a 2 pt primary ring.
    static let dropTargetFill = primary(lightAlpha: 0.14, darkAlpha: 0.18)
    static let dropTargetRing = primary(lightAlpha: 1, darkAlpha: 1)

    /// The plain thumbnail tile: under the warning state (no record
    /// placeholder) and behind loaded artwork.
    static let thumbnailFill = dynamic(light: (0.863, 0.863, 0.882, 1), dark: (0.227, 0.227, 0.243, 1))
    /// Stacked-card edges behind a multi-version item's thumbnail: the near
    /// card (3, 3) and the far card (6, 6). Translucent, the far one more
    /// so, so a selected row's colour shows through. Over the unselected
    /// playlist (the window background under the well's shade: #E3E3E3
    /// light, #292929 dark) they give near #9696A3 / #6E6E76 and far
    /// #BABAC9 / #4B4B54.
    static let stackNearEdge = dynamic(light: (0, 0, 0.152, 0.34), dark: (0.910, 0.910, 1, 0.36))
    static let stackFarEdge = dynamic(light: (0, 0, 0.332, 0.18), dark: (0.836, 0.836, 1, 0.20))
    /// Scrim over a thumbnail carrying the speaker or warning glyph.
    static let playingScrim = NSColor.black.withAlphaComponent(0.45)
    static let missingScrim = NSColor.black.withAlphaComponent(0.5)

    /// The hover Compare pill.
    static let comparePillFill = primary(lightAlpha: 0.14, darkAlpha: 0.2)
    static let comparePillText = nowPlayingTitle
    /// On a selected (blue) row: a white pill with the selection's accent as
    /// its text.
    static let comparePillSelectedFill = NSColor.white.withAlphaComponent(0.95)
    static let comparePillSelectedText = NSColor.selectedContentBackgroundColor
    /// Darkens the pill while it is pressed, in either state.
    static let comparePillPressedFill = NSColor.black.withAlphaComponent(0.12)

    /// Warning triangle: yellow with a dark mark, in both appearances.
    static let warningFill = NSColor(srgbRed: 0.957, green: 0.773, blue: 0.141, alpha: 1)
    static let warningMark = NSColor(srgbRed: 0.227, green: 0.173, blue: 0, alpha: 1)
}
