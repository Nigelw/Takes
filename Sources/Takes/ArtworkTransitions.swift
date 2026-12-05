import AppKit
import CoreImage
import CryptoKit
import SwiftUI

enum ArtworkNavigationDirection {
    case next, previous

    var sign: CGFloat { self == .next ? 1 : -1 }
    var step: Int { self == .next ? 1 : -1 }
}

struct ArtworkNavigation: Equatable {
    let versionID: PlaylistVersion.ID
    let direction: ArtworkNavigationDirection
    let context: PlaylistRuntimeContext
}

enum ArtworkTransitionStyle: String, CaseIterable {
    case off = "Off"
    case sleevePull = "Sleeve Pull"
    case hinge = "Hinge"
    case lightCatch = "Light Catch"
    case coverStack = "Cover Stack"
    case carousel = "Carousel"

    var title: String { rawValue }

    var duration: TimeInterval {
        switch self {
        case .off: 0
        case .sleevePull, .hinge: 0.190
        case .lightCatch: 0.160
        case .coverStack: 0.210
        case .carousel: 0.250
        }
    }

    func animates(from outgoing: ArtworkCoverSelection, to incoming: ArtworkCoverSelection) -> Bool {
        guard self != .off, let source = outgoing.versionID, let destination = incoming.versionID,
              source != destination, outgoing.content != nil || incoming.content != nil else { return false }
        return self == .lightCatch || !outgoing.matchesArtwork(in: incoming)
    }
}

extension ArtworkCoverSelection {
    fileprivate func matchesArtwork(in other: Self) -> Bool {
        if content?.image === other.content?.image { return true }
        guard let fingerprint = content?.preview?.fingerprint else { return false }
        return fingerprint == other.content?.preview?.fingerprint
    }
}

/// Prepared once per cover load on a worker. The tiny blurred image is reused
/// at every window size, including when a rectangular cover is in motion.
struct ArtworkPreviewImage: Sendable {
    let fingerprint: ArtworkFingerprint?
    let background: CGImage?

    private static let blurContext = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])

    nonisolated init(_ image: CGImage) {
        fingerprint = ArtworkFingerprint(image)
        let source = CIImage(cgImage: image)
        let scale = 128 / max(source.extent.width, source.extent.height)
        let small = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let blurred = small.clampedToExtent().applyingGaussianBlur(sigma: 12)
        background = Self.blurContext.createCGImage(blurred, from: small.extent.integral)
    }
}

struct ArtworkFingerprint: Equatable, Sendable {
    private let width: Int
    private let height: Int
    private let digest: SHA256Digest

    nonisolated init?(_ image: CGImage) {
        let scale = 128.0 / Double(max(image.width, image.height))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.clear(bounds)
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
        self.width = width
        self.height = height
        digest = SHA256.hash(data: UnsafeRawBufferPointer(start: pixels, count: width * height * 4))
    }
}

/// The segment traverses the original effect's progress in either direction,
/// so reversing also reverses the artwork transforms, layer order, and light.
struct ArtworkTransitionTiming: Equatable {
    let startTime: TimeInterval
    var startProgress = 0.0
    var endProgress = 1.0
    let fullDuration: TimeInterval

    var duration: TimeInterval { fullDuration * abs(endProgress - startProgress) }

    func progress(at time: TimeInterval) -> Double {
        guard duration > 0 else { return endProgress }
        let fraction = min(1, max(0, (time - startTime) / duration))
        return startProgress + (endProgress - startProgress) * fraction
    }

    func reversed(at time: TimeInterval) -> Self {
        Self(startTime: time, startProgress: progress(at: time), endProgress: 1 - endProgress, fullDuration: fullDuration)
    }
}

struct ArtworkTransitionPreview: View {
    let cover: ArtworkCoverSelection
    let placeholder: CoverPlaceholder
    let style: ArtworkTransitionStyle
    let navigation: ArtworkNavigation?
    let size: CGSize

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var restingCover: ArtworkCoverSelection
    @State private var motion: ArtworkTransition?
    @State private var carousel: ArtworkCarousel?

    init(cover: ArtworkCoverSelection, placeholder: CoverPlaceholder, style: ArtworkTransitionStyle,
         navigation: ArtworkNavigation?, size: CGSize) {
        self.cover = cover
        self.placeholder = placeholder
        self.style = style
        self.navigation = navigation
        self.size = size
        _restingCover = State(initialValue: cover)
    }

    var body: some View {
        Group {
            if style == .off || cover.versionID == nil {
                ArtworkCoverSurface(image: cover.content?.image, size: size, placeholder: placeholder)
            } else if let carousel {
                TimelineView(.animation) { _ in
                    ArtworkCarouselFrame(carousel: carousel, time: CACurrentMediaTime(), size: size)
                }
            } else if let motion {
                TimelineView(.animation) { _ in
                    ArtworkTransitionFrame(motion: motion, progress: motion.timing.progress(at: CACurrentMediaTime()), size: size)
                }
            } else {
                let displayed = restingCover.versionID == nil ? cover : restingCover
                ArtworkCoverSurface(image: displayed.content?.image, size: size,
                                    preparedBackground: displayed.content?.preview?.background, placeholder: placeholder)
            }
        }
        .transaction { $0.animation = nil }
        .onChange(of: Selection(cover: cover, style: style)) { old, new in
            update(from: old, to: new)
        }
        .task(id: motionEndTime) {
            guard let end = motionEndTime else { return }
            try? await Task.sleep(for: .seconds(max(0, end - CACurrentMediaTime())))
            if !Task.isCancelled, motionEndTime == end {
                motion = nil
                carousel = nil
            }
        }
    }

    private var motionEndTime: TimeInterval? {
        if let carousel { return carousel.endTime }
        return motion.map { $0.timing.startTime + $0.timing.duration }
    }

    private struct Selection: Equatable {
        let cover: ArtworkCoverSelection
        let style: ArtworkTransitionStyle
    }

    private func update(from old: Selection, to new: Selection) {
        let outgoing = restingCover
        restingCover = new.cover
        guard old.style == new.style, let navigation, navigation.versionID == new.cover.versionID,
              min(size.width, size.height) > 1 else {
            motion = nil
            carousel = nil
            return
        }
        // Identical covers that arrive during motion can finish the existing
        // handoff to the same pixels without cutting it short.
        guard new.style.animates(from: outgoing, to: new.cover) else { return }
        let now = CACurrentMediaTime()
        if new.style == .carousel {
            // A change mid-scroll adds the next cover to the strip and
            // retargets the scroll from where it is, keeping its momentum.
            if var current = carousel, now < current.endTime {
                current.advance(to: new.cover, direction: navigation.direction, at: now)
                carousel = current
            } else {
                carousel = ArtworkCarousel(from: outgoing, to: new.cover, direction: navigation.direction, at: now)
            }
            return
        }
        var source = ArtworkTransitionSurface.cover(outgoing)
        var sameArtwork = outgoing.matchesArtwork(in: new.cover)
        if var current = motion, now < current.timing.startTime + current.timing.duration {
            if current.canReverse(to: new.cover) {
                current.timing = current.timing.reversed(at: now)
                motion = current
                return
            }
            guard let snapshot = snapshot(of: current, at: now) else {
                motion = nil
                return
            }
            source = .snapshot(snapshot)
            // Even if the tracks share art, the captured frame can still
            // contain pixels from the transition's original source.
            sameArtwork = false
        }
        motion = ArtworkTransition(outgoing: source, incoming: new.cover, style: new.style, direction: navigation.direction,
                                   sameArtwork: sameArtwork,
                                   timing: ArtworkTransitionTiming(startTime: CACurrentMediaTime(), fullDuration: new.style.duration))
    }

    /// A third destination rebases from one clipped frame. Cap its resolution
    /// and flatten it so repeated interruptions cannot accumulate cover layers.
    private func snapshot(of motion: ArtworkTransition, at time: TimeInterval) -> CGImage? {
        let frame = ArtworkTransitionFrame(motion: motion, progress: motion.timing.progress(at: time), size: size)
        let renderer = ImageRenderer(content: frame.environment(\.colorScheme, colorScheme))
        renderer.scale = min(displayScale, 900 / max(size.width, size.height))
        var image: CGImage?
        NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            image = renderer.cgImage
        }
        return image
    }
}

private enum ArtworkTransitionSurface {
    case cover(ArtworkCoverSelection)
    case snapshot(CGImage)

    @ViewBuilder func view(in size: CGSize) -> some View {
        switch self {
        case .cover(let cover):
            ArtworkCoverSurface(image: cover.content?.image, size: size, preparedBackground: cover.content?.preview?.background)
        case .snapshot(let image):
            Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height)
        }
    }
}

private struct ArtworkTransition {
    let outgoing: ArtworkTransitionSurface
    let incoming: ArtworkCoverSelection
    let style: ArtworkTransitionStyle
    let direction: ArtworkNavigationDirection
    let sameArtwork: Bool
    var timing: ArtworkTransitionTiming

    func canReverse(to cover: ArtworkCoverSelection) -> Bool {
        if timing.endProgress == 0 {
            return incoming.versionID == cover.versionID
        }
        guard case let .cover(source) = outgoing else { return false }
        return source.versionID == cover.versionID
    }
}

private struct ArtworkTransitionFrame: View {
    let motion: ArtworkTransition
    let progress: Double
    let size: CGSize

    private var outgoing: some View { motion.outgoing.view(in: size) }
    private var incoming: some View { ArtworkTransitionSurface.cover(motion.incoming).view(in: size) }
    private var eased: Double { progress * progress * (3 - 2 * progress) }

    var body: some View {
        ZStack {
            Theme.artworkPlaceholderFill
            switch motion.style {
            case .off: incoming
            case .sleevePull: sleevePull
            case .hinge: hinge
            case .lightCatch: lightCatch
            case .coverStack: coverStack
            case .carousel: incoming // Drawn by ArtworkCarouselFrame.
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private var sleevePull: some View {
        let sign = motion.direction.sign
        let offset = -sign * (size.width + 12) * eased
        return ZStack {
            incoming
            LinearGradient(colors: [.black.opacity(0.26), .clear],
                           startPoint: sign > 0 ? .leading : .trailing, endPoint: sign > 0 ? .trailing : .leading)
                .frame(width: 12, height: size.height)
                .offset(x: sign * (size.width / 2 + 6) + offset)
            outgoing.offset(x: offset)
        }
    }

    private var hinge: some View {
        let angle = 8 * sin(.pi * eased) * motion.direction.sign
        return ZStack {
            outgoing.rotation3DEffect(.degrees(-angle), axis: (0, 1, 0), perspective: 0.55)
            incoming.rotation3DEffect(.degrees(angle), axis: (0, 1, 0), perspective: 0.55)
                .opacity(eased)
        }
    }

    private var lightCatch: some View {
        let brightness = motion.sameArtwork ? 0.07 : 0.14
        let reach = (size.width + size.height * 0.35) / 2
        return ZStack {
            outgoing
            if !motion.sameArtwork { incoming.opacity(eased) }
            LinearGradient(colors: [.clear, .white.opacity(brightness), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: size.width * 0.26, height: size.height * 2)
                .rotationEffect(.degrees(17))
                .opacity(sin(.pi * progress))
                .offset(x: motion.direction.sign * reach * (2 * progress - 1))
        }
    }

    private var coverStack: some View {
        ZStack {
            if motion.direction == .next {
                outgoing
                tossed(incoming, settled: progress)
            } else {
                incoming
                tossed(outgoing, settled: 1 - progress)
            }
        }
    }

    private func tossed<Card: View>(_ card: Card, settled: Double) -> some View {
        let descent = min(1, settled / 0.78)
        let settle = max(0, (settled - 0.78) / 0.22)
        let overshoot = 0.025 * sin(.pi * settle)
        let travel = (1 - descent * descent) - overshoot
        return card
            .background {
                Rectangle().fill(.black)
                    .shadow(color: .black.opacity(0.32), radius: 8, y: 5)
                    .opacity(1 - settled)
            }
            .scaleEffect(1 - 0.06 * travel + overshoot)
            .rotationEffect(.degrees(9 * travel))
            .offset(x: (size.width * 1.18 + 12) * travel, y: -size.height * 0.56 * travel)
    }
}
/// One scroll of the carousel toward `targetScroll` (in cover slots):
/// zoom out from `startZoom`, slide, and zoom back in. A retarget starts a
/// new segment from the current state, carrying the scroll velocity when it
/// heads the same way so a run of quick changes keeps moving.
struct ArtworkCarouselSegment: Equatable {
    static let zoomDuration: TimeInterval = 0.075
    static let slideDuration: TimeInterval = 0.175
    static let overlap: TimeInterval = 0.0375

    struct State: Equatable {
        var scroll: Double
        var zoom: Double
        var velocity: Double
    }

    let startTime: TimeInterval
    let startScroll: Double
    let startZoom: Double
    let targetScroll: Double
    let startVelocity: Double
    let slideLength: TimeInterval

    init(startTime: TimeInterval, from state: State, to targetScroll: Double) {
        self.startTime = startTime
        startScroll = state.scroll
        startZoom = min(1, max(0, state.zoom))
        self.targetScroll = targetScroll
        let distance = targetScroll - state.scroll
        slideLength = Self.slideDuration * max(0.5, abs(distance).squareRoot())
        // Drop momentum that points away from the target, and cap the rest
        // so the slide never overshoots it.
        let velocity = state.velocity * distance > 0 ? state.velocity : 0
        let limit = 2 * abs(distance) / slideLength
        startVelocity = min(limit, max(-limit, velocity))
    }

    private var zoomOutEnd: TimeInterval { Self.zoomDuration * (1 - startZoom) }
    private var slideStart: TimeInterval { Self.overlap * (1 - startZoom) }
    private var zoomInStart: TimeInterval { slideStart + slideLength - Self.overlap }
    var duration: TimeInterval { zoomInStart + Self.zoomDuration }

    func state(at time: TimeInterval) -> State {
        let t = max(0, time - startTime)
        let zoomOut = startZoom + (1 - startZoom) * smoothstep(t, from: 0, to: zoomOutEnd)
        let zoom = max(0, zoomOut - smoothstep(t, from: zoomInStart, to: duration))
        // Cubic Hermite from the start position and velocity to rest at the target.
        let u = min(1, max(0, (t - slideStart) / slideLength))
        let u2 = u * u, u3 = u2 * u
        let tangent = startVelocity * slideLength
        let scroll = startScroll * (2 * u3 - 3 * u2 + 1) + tangent * (u3 - 2 * u2 + u) + targetScroll * (3 * u2 - 2 * u3)
        let sliding = t >= slideStart && u < 1
        let velocity = sliding
            ? ((startScroll - targetScroll) * (6 * u2 - 6 * u) + tangent * (3 * u2 - 4 * u + 1)) / slideLength
            : 0
        return State(scroll: scroll, zoom: zoom, velocity: velocity)
    }
}

private func smoothstep(_ value: Double, from lower: Double, to upper: Double) -> Double {
    guard upper > lower else { return value >= upper ? 1 : 0 }
    let t = min(1, max(0, (value - lower) / (upper - lower)))
    return t * t * (3 - 2 * t)
}

/// A strip of covers at integer slots. Next adds to the right of the target,
/// Previous to the left, so going back lands on the cover already there.
private struct ArtworkCarousel {
    struct Card: Identifiable {
        let slot: Int
        let cover: ArtworkCoverSelection
        var id: Int { slot }
    }

    private(set) var cards: [Card]
    private(set) var targetSlot: Int
    private(set) var segment: ArtworkCarouselSegment

    var endTime: TimeInterval { segment.startTime + segment.duration }

    init(from outgoing: ArtworkCoverSelection, to incoming: ArtworkCoverSelection,
         direction: ArtworkNavigationDirection, at time: TimeInterval) {
        targetSlot = direction.step
        cards = [Card(slot: 0, cover: outgoing), Card(slot: targetSlot, cover: incoming)]
        segment = ArtworkCarouselSegment(startTime: time, from: .init(scroll: 0, zoom: 0, velocity: 0),
                                         to: Double(targetSlot))
    }

    mutating func advance(to cover: ArtworkCoverSelection, direction: ArtworkNavigationDirection, at time: TimeInterval) {
        let current = segment.state(at: time)
        targetSlot += direction.step
        let target = targetSlot
        cards.removeAll { $0.slot == target || (abs(Double($0.slot) - current.scroll) > 2 && abs($0.slot - target) > 1) }
        cards.append(Card(slot: target, cover: cover))
        segment = ArtworkCarouselSegment(startTime: time, from: current, to: Double(target))
    }
}

private struct ArtworkCarouselFrame: View {
    let carousel: ArtworkCarousel
    let time: TimeInterval
    let size: CGSize

    var body: some View {
        let state = carousel.segment.state(at: time)
        let spacing = size.width + max(12, size.width * 0.05)
        ZStack {
            Theme.artworkPlaceholderFill
            Color.black.opacity(0.22 * state.zoom)
            ZStack {
                ForEach(carousel.cards.filter { abs(Double($0.slot) - state.scroll) < 1.7 }) { card in
                    ArtworkTransitionSurface.cover(card.cover).view(in: size)
                        .clipShape(RoundedRectangle(cornerRadius: 8 * state.zoom))
                        .background {
                            RoundedRectangle(cornerRadius: 8 * state.zoom).fill(.black)
                                .shadow(color: .black.opacity(0.3 * state.zoom), radius: 10, y: 4)
                                .opacity(state.zoom)
                        }
                        .offset(x: CGFloat(card.slot) * spacing)
                }
            }
            .offset(x: -state.scroll * spacing)
            .scaleEffect(1 - 0.18 * state.zoom)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}
