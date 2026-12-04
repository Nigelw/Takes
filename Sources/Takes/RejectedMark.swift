import AppKit

/// The rejection indicator (culling §9.1): a broken heart, drawn in code at
/// the three sizes it appears at (the version mark column, the compare
/// strip and the artwork badge) so each gets its exact gap and zigzag.
///
/// The geometry is on the design's 24-unit grid with y pointing down. The
/// heart splits along a zigzag from the notch to the tip, and the gap comes
/// from moving the two halves apart, never from cutting a shape out: each
/// half shifts sideways by half the tip gap and tilts outward about the
/// tip, so the gap is widest at the notch and narrowest at the tip. The gap
/// is empty, so whatever is behind the mark (the row, its selection) shows
/// through it.
///
/// The Reject button's outline is drawn differently: one heart whose inner
/// edge is a smaller heart (`innerHeart`), with the crack as a line from
/// the inner heart's top centre to its bottom point (`outlineCrack`). Its
/// point is shorter than the filled mark's (`outlineTip`), and the crack
/// narrows into it (`outlineCrackShape`).
enum RejectedMark {
    static let notch = CGPoint(x: 12, y: 6.4)
    static let tip = CGPoint(x: 12, y: 21.2)

    /// One cubic segment of the silhouette.
    struct Cubic: Sendable, Equatable {
        var start: CGPoint
        var control1: CGPoint
        var control2: CGPoint
        var end: CGPoint

        func point(at t: CGFloat) -> CGPoint {
            let u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            return CGPoint(
                x: a * start.x + b * control1.x + c * control2.x + d * end.x,
                y: a * start.y + b * control1.y + c * control2.y + d * end.y
            )
        }

        /// The unit tangent at `t`, in the direction of travel.
        func tangent(at t: CGFloat) -> CGVector {
            let u = 1 - t
            let dx = 3 * u * u * (control1.x - start.x) + 6 * u * t * (control2.x - control1.x) + 3 * t * t * (end.x - control2.x)
            let dy = 3 * u * u * (control1.y - start.y) + 6 * u * t * (control2.y - control1.y) + 3 * t * t * (end.y - control2.y)
            let length = hypot(dx, dy)
            return CGVector(dx: dx / length, dy: dy / length)
        }

        func applying(_ transform: CGAffineTransform) -> Cubic {
            Cubic(
                start: start.applying(transform), control1: control1.applying(transform),
                control2: control2.applying(transform), end: end.applying(transform)
            )
        }

        /// The segment mirrored across the heart's centre line, run backwards.
        var mirroredBackwards: Cubic {
            Cubic(
                start: RejectedMark.mirrored(end), control1: RejectedMark.mirrored(control2),
                control2: RejectedMark.mirrored(control1), end: RejectedMark.mirrored(start)
            )
        }
    }

    /// A point mirrored across the heart's centre line (x = 12).
    static func mirrored(_ point: CGPoint) -> CGPoint {
        CGPoint(x: 2 * notch.x - point.x, y: point.y)
    }

    /// The silhouette's left side, from the tip up and round to the notch.
    static let leftSide = heartSide(from: tip)
    /// The right side, from the notch round and down to the tip: the left
    /// side mirrored.
    static let rightSide = leftSide.reversed().map(\.mirroredBackwards)

    /// A left side from a bottom point at `tip` up and round to the notch.
    /// The bottom curve keeps its control point by the tip, so a higher tip
    /// only changes the bottom of the side, and the two sides meet at a
    /// wider angle.
    static func heartSide(from tip: CGPoint) -> [Cubic] {
        [
            Cubic(start: tip, control1: CGPoint(x: 9.5, y: 19.6), control2: CGPoint(x: 2, y: 14.8), end: CGPoint(x: 2, y: 8.6)),
            Cubic(start: CGPoint(x: 2, y: 8.6), control1: CGPoint(x: 2, y: 5.3), control2: CGPoint(x: 4.5, y: 2.8), end: CGPoint(x: 7.5, y: 2.8)),
            Cubic(start: CGPoint(x: 7.5, y: 2.8), control1: CGPoint(x: 9.5, y: 2.8), control2: CGPoint(x: 11.2, y: 4), end: notch),
        ]
    }

    /// The whole heart on the grid (y down), unsplit, with its bottom point
    /// at `tip`.
    static func gridHeart(tip: CGPoint = RejectedMark.tip) -> CGPath {
        let left = heartSide(from: tip)
        let path = CGMutablePath()
        path.move(to: tip)
        (left + left.reversed().map(\.mirroredBackwards)).forEach {
            path.addCurve(to: $0.end, control1: $0.control1, control2: $0.control2)
        }
        path.closeSubpath()
        return path
    }

    /// Sizes up to this use the short zigzag; larger ones the long one.
    static let smallSizeLimit: CGFloat = 18

    /// The zigzag's points between the notch and the tip, without the ends.
    /// Each starts with a short straight drop from the notch, which gives the
    /// right lobe a corner where it meets the crack.
    static func turns(size: CGFloat) -> [CGPoint] {
        if size <= smallSizeLimit {
            return [CGPoint(x: 12, y: 7.5), CGPoint(x: 10.3, y: 10.6), CGPoint(x: 13.6, y: 13.5), CGPoint(x: 11.4, y: 17.3)]
        }
        return [
            CGPoint(x: 12, y: 7.2), CGPoint(x: 10.6, y: 9.6), CGPoint(x: 13.2, y: 12.1),
            CGPoint(x: 10.9, y: 15), CGPoint(x: 12.9, y: 17.9), CGPoint(x: 11.7, y: 19.6),
        ]
    }

    /// How far the halves move apart at a given size, in grid units.
    struct Separation: Equatable {
        /// The gap in pixels, `1.1 + 0.028 × size`, converted to grid units
        /// and kept between 0.8 and 3.
        var baseGap: CGFloat
        /// The horizontal gap at the notch (1.25× the base gap).
        var notchGap: CGFloat { baseGap * 1.25 }
        /// The horizontal gap at the tip (0.45× the base gap).
        var tipGap: CGFloat { baseGap * 0.45 }
        /// Each half's outward tilt about the tip, in radians.
        var tilt: CGFloat {
            asin(min(0.5, (notchGap - tipGap) / (2 * (RejectedMark.tip.y - RejectedMark.notch.y))))
        }

        /// The left half's placement: tilted left about the tip, then shifted left.
        var leftTransform: CGAffineTransform { Self.transform(tilt: -tilt, shift: -tipGap / 2) }
        /// The right half's placement, mirrored.
        var rightTransform: CGAffineTransform { Self.transform(tilt: tilt, shift: tipGap / 2) }

        private static func transform(tilt: CGFloat, shift: CGFloat) -> CGAffineTransform {
            let tip = RejectedMark.tip
            return CGAffineTransform(translationX: tip.x, y: tip.y)
                .rotated(by: tilt)
                .translatedBy(x: -tip.x, y: -tip.y)
                .concatenating(CGAffineTransform(translationX: shift, y: 0))
        }
    }

    static func separation(size: CGFloat) -> Separation {
        let unit = size / 24
        let pixels = 1.1 + 0.028 * size
        return Separation(baseGap: min(3, max(0.8, pixels / unit)))
    }

    /// The two halves, moved apart, on the 24-unit grid (y down). Each is its
    /// own closed path: its side of the outline, then back along the zigzag.
    static func gridHalves(size: CGFloat) -> (left: CGPath, right: CGPath) {
        let zig = turns(size: size)
        let separation = separation(size: size)

        let left = CGMutablePath()
        left.move(to: tip)
        leftSide.forEach { left.addCurve(to: $0.end, control1: $0.control1, control2: $0.control2) }
        zig.forEach { left.addLine(to: $0) }
        left.closeSubpath()

        let right = CGMutablePath()
        right.move(to: notch)
        rightSide.forEach { right.addCurve(to: $0.end, control1: $0.control1, control2: $0.control2) }
        zig.reversed().forEach { right.addLine(to: $0) }
        right.closeSubpath()

        var leftTransform = separation.leftTransform
        var rightTransform = separation.rightTransform
        return (
            left.copy(using: &leftTransform) ?? left,
            right.copy(using: &rightTransform) ?? right
        )
    }

    /// The moved halves' outer outline closed into one heart, on the grid:
    /// the gap is bridged at the tip and the notch where the halves' edges,
    /// extended, meet, so the shape keeps a single point at the bottom and a
    /// single V at the top.
    static func gridSilhouette(size: CGFloat) -> CGPath {
        let separation = separation(size: size)
        let left = leftSide.map { $0.applying(separation.leftTransform) }
        let right = rightSide.map { $0.applying(separation.rightTransform) }
        // Each edge's direction where it meets the gap, from its control point.
        let point = meeting(left[0].start, left[0].control1, right[2].end, right[2].control2)
            ?? CGPoint(x: (left[0].start.x + right[2].end.x) / 2, y: left[0].start.y)
        let vee = meeting(left[2].end, left[2].control2, right[0].start, right[0].control1)
            ?? CGPoint(x: (left[2].end.x + right[0].start.x) / 2, y: left[2].end.y)

        let path = CGMutablePath()
        path.move(to: point)
        path.addLine(to: left[0].start)
        left.forEach { path.addCurve(to: $0.end, control1: $0.control1, control2: $0.control2) }
        path.addLine(to: vee)
        path.addLine(to: right[0].start)
        right.forEach { path.addCurve(to: $0.end, control1: $0.control1, control2: $0.control2) }
        path.closeSubpath()
        return path
    }

    /// Where the line through `a` and `aToward` meets the line through `b`
    /// and `bToward`, or nil if they are parallel.
    private static func meeting(_ a: CGPoint, _ aToward: CGPoint, _ b: CGPoint, _ bToward: CGPoint) -> CGPoint? {
        let d1 = CGPoint(x: aToward.x - a.x, y: aToward.y - a.y)
        let d2 = CGPoint(x: bToward.x - b.x, y: bToward.y - b.y)
        let cross = d1.x * d2.y - d1.y * d2.x
        guard abs(cross) > 1e-9 else { return nil }
        let t = ((b.x - a.x) * d2.y - (b.y - a.y) * d2.x) / cross
        return CGPoint(x: a.x + t * d1.x, y: a.y + t * d1.y)
    }

    /// The halves scaled to `size` points, placed in `rect` (y down).
    static func halves(size: CGFloat, in rect: CGRect) -> (left: CGPath, right: CGPath) {
        let grid = gridHalves(size: size)
        let unit = size / 24
        var transform = CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: unit, y: unit)
        return (grid.left.copy(using: &transform) ?? grid.left, grid.right.copy(using: &transform) ?? grid.right)
    }

    /// The mark in the badge grey. Drawn when displayed, so the dynamic
    /// colour follows the appearance.
    static func image(size: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let halves = halves(size: size, in: rect)
            context.setFillColor(PlaylistRowPalette.rejectionBadge.cgColor)
            context.addPath(halves.left)
            context.addPath(halves.right)
            context.fillPath()
            return true
        }
        image.accessibilityDescription = PlaylistRowText.rejectedAccessibilityValue
        return image
    }

    /// The outline's width on the 24-unit grid: 1 pt at the bottom bar's
    /// 12 pt, the weight of SF Symbols' regular `heart` at that size.
    static let outlineGridWidth: CGFloat = 2
    /// How far the inner heart's top V sits below the notch.
    static let outlineDip: CGFloat = 2.2
    /// The outline crack's straight drop from the inner heart's top before
    /// its first turn, so it meets the V symmetrically.
    static let outlineStem: CGFloat = 0.4
    /// The outline's bottom point, 0.4 units above the filled mark's `tip`, so
    /// the outline reaches less far down and its sides meet at about 129°
    /// instead of 115°. The filled mark and the badge ring keep `tip`.
    static let outlineTip = CGPoint(x: 12, y: 20.8)
    /// The outline crack's width where it meets the bottom point, as a
    /// fraction of `outlineGridWidth`. The crack narrows along its last run,
    /// from the last turn down to the point, so the junction doesn't look
    /// heavy.
    static let outlineCrackEndWidth: CGFloat = 0.7

    /// The outline's inner edge: a smaller heart, as a polygon on the grid
    /// (y down).
    struct InnerHeart: Sendable {
        /// The top centre: the sharp V the crack hangs from.
        var top: CGPoint
        /// The bottom centre: the inner point of the heart's tip.
        var bottom: CGPoint
        /// The edge, from the bottom up the left side and back down the right.
        var edge: [CGPoint]

        var path: CGPath {
            let path = CGMutablePath()
            path.addLines(between: edge)
            path.closeSubpath()
            return path
        }
    }

    /// The silhouette with its bottom point at `tip`, inset by `inset`. Its
    /// sides run down to where they meet at the bottom centre. At the top,
    /// two straight arms, each tangent to its lobe's inset curve, meet in a
    /// sharp V at the top centre, `dip` below the notch (a constant inset
    /// would round the V off instead).
    static func innerHeart(dip: CGFloat, inset: CGFloat, tip: CGPoint) -> InnerHeart {
        let steps = 80
        // The left side inset, sampled from the tip to the notch. Inward is
        // to the right of the direction of travel (y down).
        let side = heartSide(from: tip).flatMap { segment in
            (0...steps).map { step -> CGPoint in
                let t = CGFloat(step) / CGFloat(steps)
                let point = segment.point(at: t), tangent = segment.tangent(at: t)
                return CGPoint(x: point.x - tangent.dy * inset, y: point.y + tangent.dx * inset)
            }
        }
        let top = CGPoint(x: notch.x, y: notch.y + dip)
        // Near the tip the inset side starts right of the centre line; the
        // bottom is where it crosses.
        let first = (1..<side.count).first { side[$0].x <= notch.x } ?? 1
        let above = side[first - 1], below = side[first]
        let bottom = CGPoint(
            x: notch.x,
            y: above.y + (above.x - notch.x) / (above.x - below.x) * (below.y - above.y)
        )
        // The arm touches its lobe where the line from the top climbs most
        // steeply.
        let slope = { (point: CGPoint) in (top.y - point.y) / (top.x - point.x) }
        let touch = (first..<side.count)
            .filter { side[$0].y < top.y && side[$0].x < notch.x }
            .max { slope(side[$0]) < slope(side[$1]) } ?? side.count - 1
        let left = [bottom] + side[first...touch] + [top]
        let right = left.dropFirst().dropLast().reversed().map(mirrored)
        return InnerHeart(top: top, bottom: bottom, edge: left + right)
    }

    /// The outline's inner heart.
    static let outlineHole = innerHeart(dip: outlineDip, inset: outlineGridWidth, tip: outlineTip)
    /// A slightly larger inner heart that the crack is clipped to, so the
    /// crack overlaps the outline instead of meeting it along an
    /// anti-aliased seam.
    private static let outlineCrackClip = innerHeart(dip: outlineDip - 0.25, inset: outlineGridWidth - 0.25, tip: outlineTip)

    /// The outline's crack, from the inner heart's top centre to its bottom
    /// point: a short straight stem, then the zigzag.
    static func outlineCrack(size: CGFloat) -> [CGPoint] {
        let top = outlineHole.top
        let turns = size <= smallSizeLimit
            ? [CGPoint(x: 10.4, y: 11.2), CGPoint(x: 13.6, y: 13.8)]
            : [CGPoint(x: 10.6, y: 10.9), CGPoint(x: 13.2, y: 13.3), CGPoint(x: 10.9, y: 15.9)]
        return [top, CGPoint(x: top.x, y: top.y + outlineStem)] + turns + [outlineHole.bottom]
    }

    /// The outline's crack as a shape on the grid: `outlineCrack`, run on
    /// 3 units past each end so the ends merge into the outline,
    /// `outlineGridWidth` wide down to the last turn, then narrowing to
    /// `outlineCrackEndWidth` of that at the bottom point. Drawn clipped to
    /// the hole.
    static func outlineCrackShape(size: CGFloat) -> CGPath {
        let crack = outlineCrack(size: size)
        func runOn(_ end: CGPoint, from previous: CGPoint) -> CGPoint {
            let dx = end.x - previous.x, dy = end.y - previous.y, length = hypot(dx, dy)
            return CGPoint(x: end.x + dx / length * 3, y: end.y + dy / length * 3)
        }
        let line = [runOn(crack[0], from: crack[1])] + crack + [runOn(crack[crack.count - 1], from: crack[crack.count - 2])]
        // The bottom point and the run-on past it take the narrower width.
        let widths = line.indices.map { $0 < line.count - 2 ? outlineGridWidth : outlineGridWidth * outlineCrackEndWidth }
        return taperedLine(line, widths: widths)
    }

    /// A polyline widened into a polygon with each point at its own width,
    /// so a line can narrow along a run. Joins are mitred, the mitre capped
    /// at `miterLimit` times half the width.
    static func taperedLine(_ points: [CGPoint], widths: [CGFloat], miterLimit: CGFloat = 4) -> CGPath {
        // The unit normal to a → b, to the right of the direction of travel
        // (y down).
        func normal(_ a: CGPoint, _ b: CGPoint) -> CGVector {
            let dx = b.x - a.x, dy = b.y - a.y, length = hypot(dx, dy)
            return CGVector(dx: -dy / length, dy: dx / length)
        }
        let last = points.count - 1
        var left: [CGPoint] = [], right: [CGPoint] = []
        for index in points.indices {
            let offset: CGVector
            if index == 0 {
                offset = normal(points[0], points[1])
            } else if index == last {
                offset = normal(points[last - 1], points[last])
            } else {
                let incoming = normal(points[index - 1], points[index])
                let outgoing = normal(points[index], points[index + 1])
                let sum = CGVector(dx: incoming.dx + outgoing.dx, dy: incoming.dy + outgoing.dy)
                let length = hypot(sum.dx, sum.dy)
                let mitre = CGVector(dx: sum.dx / length, dy: sum.dy / length)
                let scale = min(1 / (mitre.dx * incoming.dx + mitre.dy * incoming.dy), miterLimit)
                offset = CGVector(dx: mitre.dx * scale, dy: mitre.dy * scale)
            }
            let half = widths[index] / 2, point = points[index]
            left.append(CGPoint(x: point.x + offset.dx * half, y: point.y + offset.dy * half))
            right.append(CGPoint(x: point.x - offset.dx * half, y: point.y - offset.dy * half))
        }
        let path = CGMutablePath()
        path.addLines(between: left + right.reversed())
        path.closeSubpath()
        return path
    }

    /// The mark as a template image, for controls that tint their glyph
    /// (the bottom bars' Reject button). `filled: false` draws the outline,
    /// as an SF Symbol's plain variant outlines its `.fill`: one heart with
    /// a crack line down the middle.
    static func templateImage(size: CGFloat, filled: Bool = true) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.black.cgColor)
            context.setStrokeColor(NSColor.black.cgColor)
            if filled {
                let halves = halves(size: size, in: rect)
                context.addPath(halves.left)
                context.addPath(halves.right)
                context.fillPath()
            } else {
                drawOutline(size: size, in: rect, context: context)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The outline in the context's colours: the heart, with its point at
    /// `outlineTip`, with the inner heart cut out, then the crack across the
    /// hole.
    private static func drawOutline(size: CGFloat, in rect: CGRect, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: size / 24, y: size / 24)

        context.addPath(gridHeart(tip: outlineTip))
        context.addPath(outlineHole.path)
        context.fillPath(using: .evenOdd)

        context.addPath(outlineCrackClip.path)
        context.clip()
        context.addPath(outlineCrackShape(size: size))
        context.fillPath()
    }

    /// The badge's ring as one outline: the heart's silhouette
    /// (`gridSilhouette`) widened by `ring` with mitred joins, so the ring
    /// stays an even offset of the heart, ends in one point at the bottom,
    /// keeps the notch's V, and covers the crack. Cut out of the thumbnail
    /// so the row shows around the badge (y down, in `rect`).
    static func ringOutline(size: CGFloat, ring: CGFloat, in rect: CGRect) -> CGPath {
        let unit = size / 24
        var transform = CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: unit, y: unit)
        let grid = gridSilhouette(size: size)
        let shape = grid.copy(using: &transform) ?? grid
        return shape.union(shape.copy(strokingWithWidth: ring * 2, lineCap: .butt, lineJoin: .miter, miterLimit: 4))
    }
}
