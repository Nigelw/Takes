import AppKit
import ImageIO
import SwiftUI

// MARK: - Artwork store

/// In-memory embedded-artwork caches, keyed by stable version ID: one for
/// the cover and one for the playlist rows' thumbnails. Like
/// `WaveformStore`, they are process-lifetime runtime state: nothing is
/// persisted or written to disk.
///
/// Cover: loaded only for the version on display, downsampled to
/// `maximumPixelSize`, at most `capacity` decoded images (least recently
/// shown first out). SwiftUI observes it.
///
/// Thumbnails: loaded only for item rows the playlist table reports as
/// visible (`requestThumbnails(_:)` replaces the queue, so rows scrolled
/// away before their turn are never decoded), at most
/// `maximumConcurrentThumbnailLoads` at a time, downsampled to
/// `thumbnailPixelSize`, at most `thumbnailCapacity` decoded images. A
/// version whose cover is decoded, or decoding, is scaled down from that
/// image instead of reading the file again. Not observed: the table is
/// told through `onThumbnailLoaded`.
@MainActor
@Observable
final class PlaylistArtworkStore {
    /// Twice the default 360 pt cover, for Retina.
    nonisolated static let maximumPixelSize = 720
    static let capacity = 12
    /// Twice the 34 pt row thumbnail, for Retina.
    nonisolated static let thumbnailPixelSize = 68
    /// About 18 KB each, so a few megabytes at most; covers a 100-item
    /// playlist scrolled end to end.
    static let thumbnailCapacity = 160
    static let maximumConcurrentThumbnailLoads = 2

    /// Reads a file's embedded artwork, downsampled for the given target.
    typealias ArtworkLoader = @Sendable (URL, ArtworkDecodeTarget) async -> CGImage?

    enum Thumbnail: Equatable {
        /// Not loaded yet (or loaded for a different file).
        case unknown
        /// Loaded; the file has no artwork.
        case none
        case image(NSImage)
    }

    /// `.some(nil)` records a finished load that found no art, so it is not
    /// retried every time the version is shown again. Misses cost nothing and
    /// are never evicted.
    private var images: [PlaylistVersion.ID: ArtworkCoverContent?] = [:]
    @ObservationIgnored private var inFlight: Set<PlaylistVersion.ID> = []
    /// Versions holding a decoded image, least recently requested first.
    @ObservationIgnored private var recency: [PlaylistVersion.ID] = []

    private struct ThumbnailEntry {
        let url: URL
        let image: NSImage?
    }

    @ObservationIgnored private let loadArtwork: ArtworkLoader
    @ObservationIgnored private var thumbnails: [PlaylistVersion.ID: ThumbnailEntry] = [:]
    @ObservationIgnored private var thumbnailRecency: [PlaylistVersion.ID] = []
    @ObservationIgnored private var thumbnailQueue: [(id: PlaylistVersion.ID, url: URL)] = []
    @ObservationIgnored private var thumbnailsLoading: [PlaylistVersion.ID: URL] = [:]
    /// Called on the main actor when a thumbnail finishes loading, with or
    /// without art.
    @ObservationIgnored var onThumbnailLoaded: ((PlaylistVersion.ID) -> Void)?

    init(loadArtwork: @escaping ArtworkLoader = { url, target in await PlaylistArtworkStore.embeddedArtwork(for: url, target: target) }) {
        self.loadArtwork = loadArtwork
    }

    // MARK: Cover

    /// Cached artwork, or `nil` until `load(for:)` resolves (or when the
    /// file has none).
    func artwork(for versionID: PlaylistVersion.ID?) -> ArtworkCoverContent? {
        guard let versionID, let cached = images[versionID] else { return nil }
        return cached
    }

    /// Whether the version's cover has finished loading: decoded, or known to
    /// have no artwork.
    func hasResolvedArtwork(for versionID: PlaylistVersion.ID?) -> Bool {
        guard let versionID else { return false }
        return images[versionID] != nil
    }

    /// Starts loading the version's embedded artwork if it isn't cached or
    /// loading already. Safe to call on every navigation.
    func load(for version: PlaylistVersion) {
        let id = version.id
        if images[id] != nil {
            markRecent(id)
            return
        }
        guard !inFlight.contains(id) else { return }
        guard case let .available(url) = PlaylistWorkspaceStore.resolveFileReference(version.file) else {
            images[id] = .some(nil)
            return
        }
        inFlight.insert(id)
        let loadArtwork = loadArtwork
        Task { [weak self] in
            let image = await loadArtwork(url, .cover)
            let preview = await Task.detached(priority: .utility) {
                image.map(ArtworkPreviewImage.init)
            }.value
            guard let self else { return }
            self.inFlight.remove(id)
            self.images[id] = .some(image.map { image in
                let artwork = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
                return ArtworkCoverContent(image: artwork, preview: preview)
            })
            if image != nil { self.markRecent(id) }
            self.pumpThumbnails()
        }
    }

    private func markRecent(_ id: PlaylistVersion.ID) {
        guard case .some(.some) = images[id] else { return }
        recency.removeAll { $0 == id }
        recency.append(id)
        while recency.count > Self.capacity {
            images[recency.removeFirst()] = nil
        }
    }

    // MARK: Thumbnails

    /// The cached thumbnail for this version's file. Marks it recently used.
    func thumbnail(for versionID: PlaylistVersion.ID, url: URL) -> Thumbnail {
        guard let entry = thumbnails[versionID], entry.url == url else { return .unknown }
        guard let image = entry.image else { return .none }
        markThumbnailRecent(versionID)
        return .image(image)
    }

    /// Replaces the pending queue with these versions (the visible rows, in
    /// display order) and starts loading. Requests from rows no longer
    /// visible are dropped; loads already running finish and are cached.
    func requestThumbnails(_ requests: [(id: PlaylistVersion.ID, url: URL)]) {
        thumbnailQueue = requests.filter { thumbnails[$0.id]?.url != $0.url }
        pumpThumbnails()
    }

    /// Number of thumbnails currently being read or scaled. For tests.
    var thumbnailLoadsInFlight: Int { thumbnailsLoading.count }

    private func pumpThumbnails() {
        // Leave requests waiting on a cover in the visible queue. Other rows
        // can start while they wait, and scrolling replaces the whole queue.
        while thumbnailsLoading.count < Self.maximumConcurrentThumbnailLoads,
              let index = thumbnailQueue.firstIndex(where: { !inFlight.contains($0.id) && thumbnailsLoading[$0.id] == nil }) {
            let (id, url) = thumbnailQueue.remove(at: index)
            guard thumbnails[id]?.url != url else { continue }
            if case let .some(.some(cover)) = images[id],
               let cgImage = cover.image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                startThumbnail(id, url) {
                    Self.scaled(cgImage, maximumPixelSize: ArtworkDecodeTarget.thumbnail.longEdge(width: cgImage.width, height: cgImage.height))
                }
            } else {
                let loadArtwork = loadArtwork
                startThumbnail(id, url) { await loadArtwork(url, .thumbnail) }
            }
        }
    }

    private func startThumbnail(_ id: PlaylistVersion.ID, _ url: URL, _ work: @escaping @Sendable () async -> CGImage?) {
        thumbnailsLoading[id] = url
        Task { [weak self] in
            let image = await Task.detached(priority: .utility) { await work() }.value
            guard let self else { return }
            self.thumbnailsLoading[id] = nil
            self.storeThumbnail(id, url: url, image: image)
            self.pumpThumbnails()
        }
    }

    private func storeThumbnail(_ id: PlaylistVersion.ID, url: URL, image: CGImage?) {
        let nsImage = image.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        thumbnails[id] = ThumbnailEntry(url: url, image: nsImage)
        if nsImage != nil { markThumbnailRecent(id) }
        onThumbnailLoaded?(id)
    }

    private func markThumbnailRecent(_ id: PlaylistVersion.ID) {
        if thumbnailRecency.last == id { return }
        thumbnailRecency.removeAll { $0 == id }
        thumbnailRecency.append(id)
        while thumbnailRecency.count > Self.thumbnailCapacity {
            thumbnails[thumbnailRecency.removeFirst()] = nil
        }
    }

    // MARK: Decoding

    nonisolated static func embeddedArtwork(for url: URL, target: ArtworkDecodeTarget) async -> CGImage? {
        guard let data = await AudioFileLoader.embeddedArtworkData(for: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        // The thumbnail size caps the LONG edge; a cropped image needs its
        // short edge at the target, so size it from the image's shape.
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        var height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        if let orientation = properties?[kCGImagePropertyOrientation] as? Int, orientation >= 5 { swap(&width, &height) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: target.longEdge(width: width, height: height),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Scales an already-decoded image down so its longer side is
    /// `maximumPixelSize`, keeping its aspect ratio.
    nonisolated static func scaled(_ image: CGImage, maximumPixelSize: Int) -> CGImage? {
        let longest = max(image.width, image.height)
        guard longest > maximumPixelSize else { return image }
        let scale = CGFloat(maximumPixelSize) / CGFloat(longest)
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

// MARK: - Aspect ratio

/// How non-square artwork is shown. The cover crops art that is nearly
/// square (losing at most a sliver) and otherwise shows the whole image,
/// fitted, over a blurred fill of itself. Row thumbnails always crop: bars
/// at 34 pt would read as a rendering fault.
enum CoverArtworkLayout {
    /// Longer side over shorter side, up to which the cover crops.
    nonisolated static let maximumCropAspect: CGFloat = 1.1

    nonisolated static func aspect(width: CGFloat, height: CGFloat) -> CGFloat {
        guard width > 0, height > 0 else { return 1 }
        return max(width, height) / min(width, height)
    }

    /// Whether the cover fills its square by cropping (else it fits).
    nonisolated static func crops(_ size: CGSize) -> Bool {
        aspect(width: size.width, height: size.height) <= maximumCropAspect
    }
}

/// The pixel size artwork is decoded at. Image I/O caps the long edge, so a
/// cropped image's long edge must grow with its aspect ratio for the short
/// edge to reach `side`; a fitted image only needs its long edge there.
struct ArtworkDecodeTarget: Equatable, Sendable {
    /// Pixels across the square it is drawn in (2× the points, for Retina).
    var side: Int
    /// Crops (fills the square) up to this aspect ratio; beyond it, fits.
    var maximumCropAspect: CGFloat
    /// Crops at any aspect, capping the extra resolution at
    /// `maximumCropAspect`.
    var alwaysCrops: Bool

    /// The cover at its default width.
    static let cover = ArtworkDecodeTarget(
        side: PlaylistArtworkStore.maximumPixelSize,
        maximumCropAspect: CoverArtworkLayout.maximumCropAspect,
        alwaysCrops: false
    )
    /// The 34 pt row thumbnail.
    static let thumbnail = ArtworkDecodeTarget(
        side: PlaylistArtworkStore.thumbnailPixelSize, maximumCropAspect: 4, alwaysCrops: true
    )

    func longEdge(width: Int, height: Int) -> Int {
        let aspect = CoverArtworkLayout.aspect(width: CGFloat(width), height: CGFloat(height))
        if aspect <= maximumCropAspect { return Self.pixels(CGFloat(side) * aspect) }
        return alwaysCrops ? Self.pixels(CGFloat(side) * maximumCropAspect) : side
    }

    /// Whole pixels, rounding up past floating-point noise (720 × 1.1 is
    /// 792.000…1, which must not become 793).
    private static func pixels(_ value: CGFloat) -> Int {
        Int((value - 0.001).rounded(.up))
    }
}

// MARK: - Record placeholder

/// The record shown when a version has no artwork
/// (docs/a2-record-placeholder-spec.md). Both pictures are bundled bitmaps
/// with a light and a dark variant, rendered from the record artboard by
/// `scripts/make-placeholder-artwork.swift`; nothing is drawn at runtime
/// except the ground gradient around the cover square.
enum RecordPlaceholder {
    /// The cover square's record on its ground, with its cast and floor
    /// shadows, drawn for `referenceSide` and exported at
    /// `coverPixelSide`.
    static let coverImageName = "RecordPlaceholderCover"
    /// The simplified 34 pt thumbnail, ground included, at 68 px.
    static let thumbnailImageName = "RecordPlaceholderThumbnail"

    static let referenceSide: CGFloat = 360
    static let coverPixelSide = 1440
    static let thumbnailPixelSide = 68

    /// §3 geometry at the 360 pt reference square.
    static let discDiameter: CGFloat = 288
    static let labelDiameter: CGFloat = 100.8
    static let holeRadius: CGFloat = 7.5
    /// The lead-in's smooth ring: `discDiameter × 0.028` wide, its outer
    /// edge on the disc's edge.
    static let leadInWidth: CGFloat = discDiameter * 0.028

    /// The shared thumbnail. A dynamic catalog image: it resolves its light
    /// or dark bitmap for the drawing appearance current when it is turned
    /// into a `CGImage` (`PlaylistFillView.updateLayer`).
    static let thumbnail: NSImage? = NSImage(named: thumbnailImageName)

    /// The `min(width, height)` square, centred in a cover of `size`. The
    /// record bitmap fills it, and the ground gradient is sized to it.
    static func coverSquare(in size: CGSize) -> CGRect {
        let side = max(min(size.width, size.height), 0)
        return CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
    }

    /// §3.1's ground stops for each appearance.
    static func groundStops(isDark: Bool) -> [Gradient.Stop] { CoverGround.standard.stops(isDark: isDark) }

    /// The ground's centre, (50%, 38%) of the square, as a unit point of
    /// the whole cover.
    static func groundCenter(square: CGRect, in size: CGSize) -> UnitPoint {
        CoverGround.standard.center(square: square, in: size)
    }

    /// The ground reaches the square's farthest corner from its centre.
    static func groundRadius(square: CGRect) -> CGFloat { CoverGround.standard.radius(square: square) }
}

/// A cover placeholder's ground: a radial gradient centred at `center` (a
/// unit point of the cover square) reaching the square's farthest corner,
/// as CSS's `radial-gradient(farthest-corner at …)` draws it. The app draws
/// it live behind the bitmap, so a cover that isn't square carries the
/// edge colour to its edges.
struct CoverGround: Equatable {
    struct Stop: Equatable {
        var rgb: UInt32
        var location: Double
    }

    var center: UnitPoint
    var light: [Stop]
    var dark: [Stop]

    /// The record placeholder's ground (record spec §3.1), which most of the
    /// placeholder artworks share.
    static let standard = CoverGround(
        center: UnitPoint(x: 0.5, y: 0.38),
        light: [Stop(rgb: 0xFBFBFD, location: 0), Stop(rgb: 0xE6E6EB, location: 0.62), Stop(rgb: 0xD4D4DB, location: 1)],
        dark: [Stop(rgb: 0x34343A, location: 0), Stop(rgb: 0x1D1D20, location: 0.62), Stop(rgb: 0x141416, location: 1)]
    )

    /// One colour in both appearances.
    static func flat(_ rgb: UInt32) -> CoverGround {
        CoverGround(center: .center, light: [Stop(rgb: rgb, location: 0)], dark: [Stop(rgb: rgb, location: 0)])
    }

    func stops(isDark: Bool) -> [Gradient.Stop] {
        (isDark ? dark : light).map { stop in
            Gradient.Stop(color: Color(.sRGB,
                                       red: Double((stop.rgb >> 16) & 0xFF) / 255,
                                       green: Double((stop.rgb >> 8) & 0xFF) / 255,
                                       blue: Double(stop.rgb & 0xFF) / 255),
                          location: stop.location)
        }
    }

    /// The centre as a unit point of the whole cover.
    func center(square: CGRect, in size: CGSize) -> UnitPoint {
        guard size.width > 0, size.height > 0 else { return .center }
        return UnitPoint(x: (square.minX + square.width * center.x) / size.width,
                         y: (square.minY + square.height * center.y) / size.height)
    }

    /// The distance from the centre to the square's farthest corner.
    func radius(square: CGRect) -> CGFloat {
        hypot(square.width * max(center.x, 1 - center.x), square.height * max(center.y, 1 - center.y))
    }
}

/// What the cover shows when it has no image: the record (a version
/// without artwork), or one of the placeholder artworks (no track, or Blind
/// Listening).
enum CoverPlaceholder: Equatable {
    case record
    case artwork(PlaceholderArtwork)

    var imageName: String {
        switch self {
        case .record: RecordPlaceholder.coverImageName
        case .artwork(let artwork): artwork.imageName
        }
    }

    var ground: CoverGround {
        switch self {
        case .record: .standard
        case .artwork(let artwork): artwork.ground
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .record: "No Artwork"
        case .artwork(let artwork):
            switch artwork.role {
            case .emptyState: "No Track"
            case .blindListening: "Artwork Hidden"
            }
        }
    }
}

/// The cover's no-image state: the ground gradient sized to the square, its
/// edge colour carried to the cover's edges, and the placeholder's bitmap
/// scaled to the square.
private struct CoverPlaceholderView: View {
    let placeholder: CoverPlaceholder
    let size: CGSize

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let square = RecordPlaceholder.coverSquare(in: size)
        let ground = placeholder.ground
        let stops = ground.stops(isDark: colorScheme == .dark)
        ZStack {
            stops[stops.count - 1].color
            if stops.count > 1 {
                RadialGradient(
                    stops: stops,
                    center: ground.center(square: square, in: size),
                    startRadius: 0,
                    endRadius: ground.radius(square: square)
                )
            }
            Image(placeholder.imageName)
                .resizable()
                .interpolation(.high)
                .frame(width: square.width, height: square.height)
        }
        .frame(width: size.width, height: size.height)
    }
}

// MARK: - Placeholder artwork

/// The cover's pictures for no track and for Blind Listening
/// (docs/placeholder-artwork-spec.md): the Custom Artwork canvas's final
/// picks, rendered by `scripts/make-placeholder-artwork.swift` into opaque
/// 1440 px bitmaps, a light and a dark variant each. They show only on the
/// cover, never as a playlist thumbnail.
enum PlaceholderArtwork: String, CaseIterable, Sendable {
    // Empty state: no current track.
    case emptyTurntableBlueprint
    case emptyCassette
    case emptyHalfOut
    case emptySleeve
    case emptyMiniDisc
    case emptyMiniDiscBlueprint
    case emptyCassetteBlueprint
    case emptyIPod
    case emptyIPodBlueprint
    // Blind Listening.
    case blindLightsOff
    case blindTestPressing
    case blindWhiteLabel

    enum Role: CaseIterable, Sendable {
        case emptyState
        case blindListening
    }

    static let pixelSide = 1440

    var role: Role {
        switch self {
        case .blindLightsOff, .blindTestPressing, .blindWhiteLabel: .blindListening
        default: .emptyState
        }
    }

    static func artworks(for role: Role) -> [PlaceholderArtwork] {
        allCases.filter { $0.role == role }
    }

    /// The image set: "Placeholder" and the case name, capitalized
    /// (`emptyMiniDisc` → `PlaceholderEmptyMiniDisc`).
    var imageName: String { "Placeholder" + rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// Each artboard's `.cover` background.
    var ground: CoverGround {
        switch self {
        case .blindLightsOff:
            CoverGround(
                center: UnitPoint(x: 0.1, y: 0.92),
                light: [.init(rgb: 0x2E2824, location: 0), .init(rgb: 0x24242A, location: 0.45),
                        .init(rgb: 0x18181C, location: 1)],
                dark: [.init(rgb: 0x17130F, location: 0), .init(rgb: 0x0E0E10, location: 0.45),
                       .init(rgb: 0x060607, location: 1)]
            )
        case .blindTestPressing, .blindWhiteLabel: .flat(0x0B0B0D)
        default: .standard
        }
    }

    /// A random artwork for `role`, other than `previous` when the role has
    /// another, so consecutive picks always differ.
    static func pick(_ role: Role, after previous: PlaceholderArtwork?,
                     using generator: inout some RandomNumberGenerator) -> PlaceholderArtwork {
        let all = artworks(for: role)
        let candidates = all.count > 1 ? all.filter { $0 != previous } : all
        return candidates.randomElement(using: &generator)!
    }

    static func pick(_ role: Role, after previous: PlaceholderArtwork?) -> PlaceholderArtwork {
        var generator = SystemRandomNumberGenerator()
        return pick(role, after: previous, using: &generator)
    }

    /// The defaults key holding the last launch's empty-state artwork.
    static let lastEmptyStateKey = "cover.placeholder.emptyState"

    /// This launch's empty-state artwork: drawn once per process, never the
    /// one the previous launch drew, and recorded for the next launch.
    @MainActor static let emptyStateForThisLaunch: PlaceholderArtwork = launchPick(defaults: .standard)

    static func launchPick(defaults: UserDefaults) -> PlaceholderArtwork {
        let previous = defaults.string(forKey: lastEmptyStateKey).flatMap(PlaceholderArtwork.init(rawValue:))
        let artwork = pick(.emptyState, after: previous)
        defaults.set(artwork.rawValue, forKey: lastEmptyStateKey)
        return artwork
    }
}

// MARK: - Cover

struct ArtworkCoverContent {
    let image: NSImage
    let preview: ArtworkPreviewImage?
}

/// Hold the displayed cover independently of the cache's eviction order.
struct ArtworkCoverSelection: Equatable {
    var versionID: PlaylistVersion.ID?
    var content: ArtworkCoverContent?

    @MainActor
    static func resolved(versionID: PlaylistVersion.ID?, in store: PlaylistArtworkStore) -> Self? {
        guard versionID == nil || store.hasResolvedArtwork(for: versionID) else { return nil }
        return Self(versionID: versionID, content: store.artwork(for: versionID))
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.versionID == rhs.versionID && lhs.content?.image === rhs.content?.image
    }
}

/// The width-scaled cover at the top of the main window (A2 spec §4).
/// A faint top shade appears with the window buttons to keep them legible
/// over bright art. When height limits the square, it is centred over a
/// blurred fill of the same image. Non-square art
/// (`CoverArtworkLayout`) is cropped when nearly square, and otherwise shown
/// whole, fitted in the square, over that same blurred fill. Pressing on the
/// cover drags the window, as the control bar does.
struct ArtworkCoverView: View {
    let cover: ArtworkCoverSelection
    var placeholder: CoverPlaceholder = .record
    let showsTitlebarControls: Bool
    var transitionStyle: ArtworkTransitionStyle = .off
    var navigation: ArtworkNavigation?

    private static let topShadeHeight: CGFloat = 40

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                ArtworkTransitionPreview(cover: cover, placeholder: placeholder, style: transitionStyle,
                                         navigation: navigation, size: proxy.size)
                if showsTitlebarControls, cover.content != nil {
                    LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.topShadeHeight)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .clipped()
        .overlay(WindowDragArea())
        .accessibilityElement()
        .accessibilityLabel(cover.content == nil ? placeholder.accessibilityLabel : "Artwork")
        .accessibilityAddTraits(.isImage)
    }
}

/// The artwork pixels and fill, independent of window chrome or gestures.
struct ArtworkCoverSurface: View {
    let image: NSImage?
    let size: CGSize
    var preparedBackground: CGImage?
    var placeholder: CoverPlaceholder = .record

    var body: some View {
        let side = min(size.width, size.height)
        ZStack {
            Theme.artworkPlaceholderFill
            if let image {
                let crops = CoverArtworkLayout.crops(image.size)
                if max(size.width, size.height) > side + 0.5 || !crops {
                    Group {
                        if let preparedBackground {
                            Image(decorative: preparedBackground, scale: 1)
                                .resizable()
                                .aspectRatio(image.size, contentMode: .fill)
                                .frame(width: size.width, height: size.height)
                        } else {
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: size.width, height: size.height)
                                .blur(radius: 36, opaque: true)
                        }
                    }
                    .overlay(Color.black.opacity(0.2))
                    .clipped()
                }
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: crops ? .fill : .fit)
                    .frame(width: side, height: side)
                    .clipped()
            } else {
                CoverPlaceholderView(placeholder: placeholder, size: size)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

// MARK: - Titlebar toggles

struct WorkspaceVisibilityButton: View {
    let region: WorkspaceVisibility.Region
    let visibility: WorkspaceVisibility
    let toggle: () -> Void

    static let size = CGSize(width: 26, height: 22)
    private static let glyphSize: CGFloat = 16

    private var isOn: Bool { visibility[region] }

    var body: some View {
        Button(action: toggle) {
            Group {
                switch region {
                case .artwork: ArtworkToggleGlyph()
                case .player: Image(systemName: "play.rectangle")
                case .playlist: Image(systemName: "list.bullet")
                }
            }
            .font(.system(size: Self.glyphSize, weight: .medium))
            .frame(width: Self.glyphSize, height: Self.glyphSize)
        }
        .buttonStyle(WorkspaceVisibilityButtonStyle(isOn: isOn))
        .disabled(!visibility.canToggle(region))
        .help(region.visibilityAction(isVisible: isOn))
        .accessibilityLabel(region.visibilityAction(isVisible: isOn))
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
    }
}

extension WorkspaceVisibility.Region {
    func visibilityAction(isVisible: Bool) -> String {
        let name = switch self {
        case .artwork: "Artwork"
        case .player: "Player"
        case .playlist: "Playlist"
        }
        return "\(isVisible ? "Hide" : "Show") \(name)"
    }

    /// The View menu's shortcut: ⌥⌘A, ⌥⌘P, ⌥⌘L.
    var visibilityShortcut: KeyboardShortcut {
        let key: KeyEquivalent = switch self {
        case .artwork: "a"
        case .player: "p"
        case .playlist: "l"
        }
        return KeyboardShortcut(key, modifiers: [.command, .option])
    }
}

private struct WorkspaceVisibilityButtonStyle: ButtonStyle {
    let isOn: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.transportAppearance) private var transportAppearance

    func makeBody(configuration: Configuration) -> some View {
        // The lit side buttons' glyph and glow (side-button lamps spec §7:
        // the toggle matches them).
        let glow = transportAppearance.sideButton(for: colorScheme).glyphGlow
        return configuration.label
            .foregroundStyle(isOn ? Theme.sideButtonLitGlyph : Color(nsColor: .secondaryLabelColor))
            .sideButtonGlyphGlow(isOn ? glow : [])
            .frame(width: WorkspaceVisibilityButton.size.width, height: WorkspaceVisibilityButton.size.height)
            .contentShape(Rectangle())
            .opacity(isEnabled && !configuration.isPressed ? 1 : 0.7)
    }
}

/// Shared surface for the titlebar toggles and playback controls over artwork.
struct ArtworkControlsBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let isDark = colorScheme == .dark
        shape
            .fill(.ultraThinMaterial)
            .overlay(shape.fill(isDark ? Color(white: 0.08).opacity(0.5) : Color.white.opacity(0.5)))
            .overlay(shape.strokeBorder(isDark ? Color.white.opacity(0.22) : Color.white.opacity(0.7), lineWidth: 0.5))
            .shadow(color: .black.opacity(isDark ? 0.35 : 0.2), radius: 1.5, y: 1)
            .allowsHitTesting(false)
    }
}

/// An album sleeve with a record sliding out of its right edge. No SF Symbol
/// matches, so it is drawn here on a 24-unit grid and scaled to its frame.
struct ArtworkToggleGlyph: View {
    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width, proxy.size.height) / 24
            ZStack {
                ArtworkToggleGlyphOutline()
                    .stroke(style: StrokeStyle(lineWidth: 2 * scale, lineCap: .round, lineJoin: .round))
                Circle()
                    .frame(width: 2.2 * scale, height: 2.2 * scale)
                    .position(x: 18.2 * scale, y: 12 * scale)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct ArtworkToggleGlyphOutline: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 24
        var path = Path()
        // Sleeve.
        path.addRoundedRect(
            in: CGRect(x: 2, y: 4.5, width: 12.5, height: 15),
            cornerSize: CGSize(width: 2, height: 2),
            style: .continuous
        )
        // Record: an r = 6.5 arc leaving the sleeve's right edge at
        // y = 5.81 and returning at y = 18.19, bulging to the right.
        let radius: CGFloat = 6.5
        let halfChord: CGFloat = 6.19
        let center = CGPoint(x: 14.5 + (radius * radius - halfChord * halfChord).squareRoot(), y: 12)
        let start = Angle(radians: atan2(-halfChord, 14.5 - center.x))
        let end = Angle(radians: atan2(halfChord, 14.5 - center.x))
        path.move(to: CGPoint(x: 14.5, y: 12 - halfChord))
        path.addRelativeArc(center: center, radius: radius, startAngle: start, delta: end - start)
        return path.applying(CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: rect.minX / scale, y: rect.minY / scale))
    }
}
