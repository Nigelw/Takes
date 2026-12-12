#!/usr/bin/env swift
// Generates the bundled placeholder artwork: the record
// (docs/a2-record-placeholder-spec.md), the cover and thumbnail for a version
// without artwork, and the empty-state and Blind Listening pictures
// (docs/placeholder-artwork-spec.md). Each is an image set with a light and a
// dark variant.
//
// The designs are artboards of the Custom Artwork canvas. Its Final picks
// page embeds them from the pages where they were drawn; the originals are
// mirrored here under their canvas names, in
// scripts/placeholder-artwork/<name>.dc.html. Each artboard draws its
// pictures once per appearance (`.cover.dark`, `.cover.light`; the record
// also `.thumb`). This script lifts each picture out of the artboard,
// renders it with WebKit, and writes its image set into
// Assets/Assets.xcassets.
//
// Usage (from the repository root):
//
//   swift scripts/make-placeholder-artwork.swift [--pages DIR] [name …]
//
// With names (e.g. `R6-Empty-MiniDisc`), renders only those designs.
// --pages DIR writes the standalone pages instead of rendering
// (`<image set>-<appearance>.html`, fonts inlined), so another browser can
// render the same input for comparison.
//
// Rendering is offline. The artboards link Inter from Google Fonts; the
// script replaces each link with the same faces from
// scripts/placeholder-artwork/fonts/inter (the files Google Fonts serves,
// under the OFL) and blocks every network request.
// SVG noise uses fixed seeds, so re-running gives the same pictures.

import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit

enum Format { case jpeg, png }

/// One picture an artboard draws, and the image set it becomes.
struct Output {
    /// The picture's class in the artboard: `<div class="<element> {{t.cls}}">`.
    let element: String
    /// The picture's square, in CSS px.
    let cssSide: CGFloat
    /// The bitmap's square, in pixels.
    let pixelSide: Int
    let format: Format
    /// The image set's name; the app's image name must match.
    let imageSet: String
    /// The bitmaps' file name prefix.
    let prefix: String
    /// The image set's folder inside Assets/Assets.xcassets.
    let folder: String

    /// A 360 pt cover at 2000 px: sharp on Retina up to a 1000 pt cover
    /// square, as tall as a 14-inch MacBook Pro's display (982 pt). Opaque,
    /// so JPEG: a 1440 px PNG of the grain and blur was close to 3 MB.
    static func cover(_ imageSet: String, prefix: String, folder: String = "PlaceholderArtwork") -> Output {
        Output(element: "cover", cssSide: 360, pixelSide: 2000, format: .jpeg, imageSet: imageSet, prefix: prefix,
               folder: folder)
    }
}

struct Design {
    /// The artboard's file name on the canvas and in
    /// scripts/placeholder-artwork, without `.dc.html`.
    let file: String
    let outputs: [Output]

    init(_ file: String, _ outputs: [Output]) {
        self.file = file
        self.outputs = outputs
    }

    /// A placeholder artwork: its cover only.
    init(_ file: String, imageSet: String, prefix: String) {
        self.init(file, [.cover(imageSet, prefix: prefix)])
    }
}

let designs: [Design] = [
    Design("A2-RecordPressing-R4", [
        .cover("RecordPlaceholderCover", prefix: "record-cover", folder: ""),
        // The 34 pt playlist thumbnail at 2×. PNG: at 68 px JPEG saves
        // little and softens the label.
        Output(element: "thumb", cssSide: 34, pixelSide: 68, format: .png, imageSet: "RecordPlaceholderThumbnail",
               prefix: "record-thumbnail", folder: ""),
    ]),
    Design("R8-Empty-TurntableExploded", imageSet: "PlaceholderEmptyTurntableBlueprint",
           prefix: "empty-turntable-blueprint"),
    Design("R8-Empty-Cassette", imageSet: "PlaceholderEmptyCassette", prefix: "empty-cassette"),
    Design("R3-Empty-HalfOut", imageSet: "PlaceholderEmptyHalfOut", prefix: "empty-half-out"),
    Design("R4-Empty-Sleeve", imageSet: "PlaceholderEmptySleeve", prefix: "empty-sleeve"),
    Design("R6-Empty-MiniDisc", imageSet: "PlaceholderEmptyMiniDisc", prefix: "empty-minidisc"),
    Design("R6-Empty-MiniDiscBlueprint", imageSet: "PlaceholderEmptyMiniDiscBlueprint",
           prefix: "empty-minidisc-blueprint"),
    Design("R5-Empty-CassetteBlueprint", imageSet: "PlaceholderEmptyCassetteBlueprint",
           prefix: "empty-cassette-blueprint"),
    Design("R7-Empty-iPodTakesChicago2", imageSet: "PlaceholderEmptyIPod", prefix: "empty-ipod"),
    Design("R7-Empty-iPodBlueprintOpen", imageSet: "PlaceholderEmptyIPodBlueprint", prefix: "empty-ipod-blueprint"),
    Design("R8-Blind-LightsOff", imageSet: "PlaceholderBlindLightsOff", prefix: "blind-lights-off"),
    Design("R4-Blind-TestPressing", imageSet: "PlaceholderBlindTestPressing", prefix: "blind-test-pressing"),
    Design("R4-Blind-WhiteLabel", imageSet: "PlaceholderBlindWhiteLabel", prefix: "blind-white-label"),
]

enum Appearance: String, CaseIterable { case light, dark }

// MARK: - Page

/// A standalone page holding only one of the artboard's pictures for
/// `appearance`: the artboard's head (font link and stylesheet) and its
/// `<div class="<element> {{t.cls}}">` element, with the template's theme
/// class filled in.
func page(fromArtboard html: String, element name: String, appearance: Appearance) -> String {
    guard let head = html.range(of: "<helmet>"), let headEnd = html.range(of: "</helmet>") else {
        fatalError("Artboard has no <helmet>.")
    }
    let styles = bundlingFonts(in: String(html[head.upperBound..<headEnd.lowerBound]))
    let cover = element(startingWith: "<div class=\"\(name) {{t.cls}}\"", in: html)
        .replacingOccurrences(of: "{{t.cls}}", with: appearance.rawValue)
    guard !cover.contains("{{") else { fatalError("The \(name) still has template fields.") }
    return """
    <!doctype html>
    <html><head><meta charset="utf-8">
    \(styles)
    <style>html,body{margin:0;background:transparent;overflow:hidden}</style>
    </head><body>
    \(cover)
    </body></html>
    """
}

/// `head` with its Google Fonts link replaced by the bundled Inter: an
/// `@font-face` per subset for each weight the link asks for, as Google's
/// stylesheet declares them, with the font files inlined.
func bundlingFonts(in head: String) -> String {
    guard let link = head.range(of: #"<link href="https://fonts\.googleapis\.com/css2\?family=Inter:wght@([0-9;]+)[^>]*>"#,
                                options: .regularExpression)
    else { fatalError("Artboard doesn't link Inter as expected.") }
    let tag = String(head[link])
    let weights = tag.split(separator: "@")[1].prefix(while: { $0.isNumber || $0 == ";" }).split(separator: ";")
    var faces = ""
    for weight in weights {
        faces += interStylesheet.replacingOccurrences(of: "{{weight}}", with: String(weight))
    }
    var result = head
    result.replaceSubrange(link, with: "<style>\n\(faces)</style>")
    guard !result.contains("http://"), !result.contains("https://") else {
        fatalError("Artboard still refers to the network.")
    }
    return result
}

/// fonts/inter/inter.css with each `url(file)` inlined as a data URL.
let interStylesheet: String = {
    let folder = URL(fileURLWithPath: "scripts/placeholder-artwork/fonts/inter")
    var css = try! String(contentsOf: folder.appendingPathComponent("inter.css"), encoding: .utf8)
    while let match = css.range(of: #"url\(inter-[a-z-]+\.woff2\)"#, options: .regularExpression) {
        let file = String(css[match].dropFirst(4).dropLast())
        let data = try! Data(contentsOf: folder.appendingPathComponent(file))
        css.replaceSubrange(match, with: "url(data:font/woff2;base64,\(data.base64EncodedString()))")
    }
    return css
}()

/// The `<div>` element opening with `prefix`, through its matching `</div>`.
func element(startingWith prefix: String, in html: String) -> String {
    guard let start = html.range(of: prefix) else { fatalError("No element starting \(prefix).") }
    var depth = 0
    var index = start.lowerBound
    while index < html.endIndex {
        let rest = html[index...]
        if rest.hasPrefix("<div") {
            depth += 1
            index = html.index(index, offsetBy: 4)
        } else if rest.hasPrefix("</div>") {
            depth -= 1
            index = html.index(index, offsetBy: 6)
            if depth == 0 { return String(html[start.lowerBound..<index]) }
        } else {
            index = html.index(after: index)
        }
    }
    fatalError("Unbalanced <div> after \(prefix).")
}

// MARK: - Rendering

@MainActor
final class Renderer {
    private let window: NSWindow
    private let webView: WKWebView
    private var renderCount = 0

    init() {
        // WebKit doesn't finish loading in a window that is off screen, so the
        // window sits on screen, nearly transparent and ignoring the mouse;
        // the snapshot doesn't include the window's alpha.
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                          styleMask: .borderless, backing: .buffered, defer: false)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 100, height: 100), configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        window.contentView = webView
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        window.level = .floating
        window.orderFrontRegardless()
    }

    /// Blocks every http(s) request, so a render can't depend on the network.
    func blockNetwork() async throws {
        let rules = #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}}]"#
        guard let list = try await WKContentRuleListStore.default()
            .compileContentRuleList(forIdentifier: "offline", encodedContentRuleList: rules)
        else { fatalError("Couldn't compile the offline rule list.") }
        webView.configuration.userContentController.add(list)
    }

    func render(_ page: String, cssSide: CGFloat, pixelSide: Int) async throws -> CGImage {
        // Size the view so its backing pixels are exactly `pixelSide`, and
        // zoom the page's square to fill it.
        let scale = window.backingScaleFactor
        let side = CGFloat(pixelSide) / scale
        window.setContentSize(NSSize(width: side, height: side))
        webView.frame = NSRect(x: 0, y: 0, width: side, height: side)
        webView.pageZoom = side / cssSide

        // Navigation callbacks proved unreliable here (the first load's
        // never arrives, and a late one resumes the next load), so each page
        // carries a token and the renderer polls for it.
        renderCount += 1
        let token = "render-\(renderCount)"
        webView.loadHTMLString(page.replacingOccurrences(of: "<body>", with: "<body data-render=\"\(token)\">"),
                               baseURL: nil)
        let probe = "document.readyState === 'complete' && document.body?.dataset.render === '\(token)'"
        var attempts = 0
        while (try? await webView.evaluateJavaScript(probe)) as? Bool != true {
            attempts += 1
            guard attempts < 300 else { fatalError("Page \(token) didn't load within a minute.") }
            try await Task.sleep(for: .milliseconds(200))
        }
        _ = try await webView.callAsyncJavaScript(
            "await document.fonts.ready; await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))); return true",
            contentWorld: .page
        )
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        configuration.afterScreenUpdates = true
        let snapshot = try await webView.takeSnapshot(configuration: configuration)
        guard let image = snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            fatalError("Snapshot has no bitmap.")
        }
        return normalized(image, pixelSide: pixelSide)
    }

    /// The snapshot redrawn into a `pixelSide` sRGB bitmap (a no-op scale on a
    /// 2× display).
    private func normalized(_ image: CGImage, pixelSide: Int) -> CGImage {
        let context = CGContext(data: nil, width: pixelSide, height: pixelSide, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: pixelSide, height: pixelSide))
        return context.makeImage()!
    }
}

// MARK: - Output

let jpegQuality = 0.9

/// Writes `image`, refusing transparency: every picture paints its own
/// ground, and the app draws them as opaque squares.
func write(_ image: CGImage, as format: Format, to url: URL) {
    guard isOpaque(image) else { fatalError("\(url.lastPathComponent) has transparent pixels.") }
    let type = format == .jpeg ? UTType.jpeg : UTType.png
    let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    let options = format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary : nil
    CGImageDestinationAddImage(destination, image, options)
    guard CGImageDestinationFinalize(destination) else { fatalError("Couldn't write \(url.path)") }
    print("wrote \(url.path) (\(image.width) × \(image.height))")
}

func isOpaque(_ image: CGImage) -> Bool {
    guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
          image.bitsPerPixel == 32, image.alphaInfo == .premultipliedLast else { return false }
    for y in 0..<image.height {
        let row = bytes + y * image.bytesPerRow
        for x in 0..<image.width where row[x * 4 + 3] != 255 { return false }
    }
    return true
}

/// One image set: a light and a dark variant, each a single bitmap used at
/// every display scale (no `scale` key). An artboard that draws the same
/// cover in both appearances gets one bitmap for both.
func writeImageSet(_ output: Output, in catalog: URL, images: [Appearance: CGImage]) throws {
    let prefix = output.prefix
    let ext = output.format == .jpeg ? "jpg" : "png"
    let folder = output.folder.isEmpty ? catalog : catalog.appendingPathComponent(output.folder)
    let set = folder.appendingPathComponent("\(output.imageSet).imageset")
    try? FileManager.default.removeItem(at: set)
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    let entries: String
    if pixels(images[.light]!) == pixels(images[.dark]!) {
        write(images[.light]!, as: output.format, to: set.appendingPathComponent("\(prefix).\(ext)"))
        entries = """
            {
              "filename" : "\(prefix).\(ext)",
              "idiom" : "universal"
            }
        """
    } else {
        for appearance in Appearance.allCases {
            write(images[appearance]!, as: output.format, to: set.appendingPathComponent("\(prefix)-\(appearance.rawValue).\(ext)"))
        }
        entries = """
            {
              "filename" : "\(prefix)-light.\(ext)",
              "idiom" : "universal"
            },
            {
              "appearances" : [
                {
                  "appearance" : "luminosity",
                  "value" : "dark"
                }
              ],
              "filename" : "\(prefix)-dark.\(ext)",
              "idiom" : "universal"
            }
        """
    }
    let contents = """
    {
      "images" : [
    \(entries)
      ],
      "info" : {
        "author" : "xcode",
        "version" : 1
      }
    }

    """
    try contents.write(to: set.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
}

func pixels(_ image: CGImage) -> Data? {
    image.dataProvider?.data as Data?
}

// MARK: - Main

let catalog = URL(fileURLWithPath: "Assets/Assets.xcassets")
let sources = URL(fileURLWithPath: "scripts/placeholder-artwork")
guard FileManager.default.fileExists(atPath: catalog.path) else {
    fatalError("Run from the repository root (Assets/Assets.xcassets not found).")
}
let placeholderFolder = catalog.appendingPathComponent("PlaceholderArtwork")
try FileManager.default.createDirectory(at: placeholderFolder, withIntermediateDirectories: true)
try """
{
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}

""".write(to: placeholderFolder.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)

var arguments = Array(CommandLine.arguments.dropFirst())
var pagesFolder: URL?
if let flag = arguments.firstIndex(of: "--pages"), flag + 1 < arguments.count {
    pagesFolder = URL(fileURLWithPath: arguments[flag + 1])
    arguments.removeSubrange(flag...(flag + 1))
}
let requested = Set(arguments)
let selected = requested.isEmpty ? designs : designs.filter { requested.contains($0.file) }
guard !selected.isEmpty else { fatalError("No design named \(requested.sorted()).") }

if let pagesFolder {
    try FileManager.default.createDirectory(at: pagesFolder, withIntermediateDirectories: true)
    for design in selected {
        let html = try String(contentsOf: sources.appendingPathComponent("\(design.file).dc.html"), encoding: .utf8)
        for output in design.outputs {
            for appearance in Appearance.allCases {
                let url = pagesFolder.appendingPathComponent("\(output.imageSet)-\(appearance.rawValue).html")
                try page(fromArtboard: html, element: output.element, appearance: appearance)
                    .write(to: url, atomically: true, encoding: .utf8)
                print("wrote \(url.path)")
            }
        }
    }
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    do {
        let renderer = Renderer()
        try await renderer.blockNetwork()
        for design in selected {
            let html = try String(contentsOf: sources.appendingPathComponent("\(design.file).dc.html"), encoding: .utf8)
            for output in design.outputs {
                var images: [Appearance: CGImage] = [:]
                for appearance in Appearance.allCases {
                    images[appearance] = try await renderer.render(
                        page(fromArtboard: html, element: output.element, appearance: appearance),
                        cssSide: output.cssSide, pixelSide: output.pixelSide)
                }
                try writeImageSet(output, in: catalog, images: images)
            }
        }
        exit(0)
    } catch {
        FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
        exit(1)
    }
}
app.run()
