import AVFoundation
import Foundation

// Benchmark CLI for the analysis engine. Compiled by
// `scripts/analysis-benchmark.sh` together with the UI-independent engine
// sources from Sources/Takes/Analysis/, so it exercises exactly the code
// that ships in the app.
//
//   analysis-cli analyze <file...>            print metrics per file
//   analysis-cli benchmark <corpus-dir>       check the corpus against ground
//                                             truth from docs/analysis-corpus.md
//   analysis-cli compare <file...>            compare files against each other
//   analysis-cli compare-benchmark <corpus>   check the comparative pairs

// MARK: - Formatting helpers

func format(_ value: Double?, _ digits: Int = 1) -> String {
    guard let value, value.isFinite else { return "—" }
    return String(format: "%.\(digits)f", value)
}

/// Bass (sub+bass) minus treble (treble+air) band level, mirroring the
/// verdict builder's tilt input so thresholds can be tuned from CLI output.
func bassTiltDB(_ report: AudioAnalysisReport) -> Double {
    func level(_ names: [String]) -> Double {
        let power = report.tonalBalance.bands
            .filter { names.contains($0.name) }
            .map { pow(10, $0.relativeDB / 10) }
            .reduce(0, +)
        return 10 * log10(max(power, .leastNormalMagnitude))
    }
    return level(["Sub", "Bass"]) - level(["Treble", "Air"])
}

func describe(_ report: AudioAnalysisReport) -> String {
    let cutoff = report.bandwidth.detectedCutoffHz.map { String(format: "%.1fk", $0 / 1_000) } ?? "full"
    let confidence: String
    switch report.bandwidth.confidence {
    case .low: confidence = "low"
    case .medium: confidence = "med"
    case .high: confidence = "high"
    }
    var line = [
        report.fileInfo.fileName.padding(toLength: 34, withPad: " ", startingAt: 0),
        report.fileInfo.codecDescription.padding(toLength: 11, withPad: " ", startingAt: 0),
        "LUFS \(format(report.loudness.integratedLUFS))",
        "peak \(format(report.loudness.samplePeakDBFS))",
        "crest \(format(report.loudness.crestFactorDB))",
        "floor \(format(report.noiseFloor.noiseFloorDBFS, 0))",
        "flat \(format(report.noiseFloor.quietFrameSpectralFlatness, 2))",
        "cutoff \(cutoff) (\(confidence))",
        "tilt \(format(bassTiltDB(report)))",
        "centroid \(format(report.tonalBalance.spectralCentroidHz, 0))",
        "roll95 \(format(report.tonalBalance.rolloff95Hz, 0))",
    ].joined(separator: "  ")
    line += "\n    bands: " + report.tonalBalance.bands
        .map { "\($0.name) \(format($0.relativeDB))" }
        .joined(separator: "  ")
    line += "\n    analog: floor \(format(report.analogSource.stationaryNoiseFloorDBFS, 0))"
        + "  flat \(format(report.analogSource.noiseFloorFlatness, 2))"
        + "  cohere \(format(report.analogSource.highBandNoiseCoherence, 2))"
        + "  clicks/min \(format(report.analogSource.clickRatePerMinute, 1))"
        + "  rumble \(format(report.analogSource.rumbleSideLevelDB, 0))"
        + "  wow \(report.analogSource.wowPeakCents.map { format($0, 0) } ?? "—")"
    line += "\n    lossy: pre-echo \(format(report.lossyArtifacts.preEchoScore, 1)) dB"
        + " (\(report.lossyArtifacts.attackCount) attacks)"
        + "  flicker \(format(report.lossyArtifacts.highBandFlickerScore, 1))"
        + "  hf-cohere \(format(report.lossyArtifacts.hfStereoCoherence, 2))"
    if let stream = report.mp3Stream {
        line += "\n    mp3: \(stream.encoderInfo ?? "unknown encoder")"
            + "  \(stream.bitrateMode == .cbr ? "CBR" : "VBR") \(format(stream.meanBitrateKbps, 0)) kbps"
            + "  xing \(stream.hasXingOrInfoHeader)  lame \(stream.hasLameTag)"
            + "  lowpass \(stream.declaredLowpassHz.map { format($0, 0) } ?? "—")"
            + "  IS \(stream.usesIntensityStereo)  js \(format(stream.jointStereoFrameFraction, 2))"
    }
    if let history = report.transcode {
        line += "\n    history: " + describe(history)
    }
    line += "\n    verdicts: " + report.verdicts.map { "[\($0.category.rawValue)] \($0.title)" }.joined(separator: " | ")
    for conclusion in report.conclusions {
        line += "\n    ⇒ \(conclusion.statement) [\(conclusion.confidence)]"
        for item in conclusion.evidence {
            line += "\n       • \(item)"
        }
    }
    return line
}

func describe(_ history: TranscodeAssessment) -> String {
    let scores = history.grids.map { grid in
        "\(grid.family.rawValue)\(grid.upperBand ? "-high" : "") \(format(grid.contrast)) (weaker half \(format(grid.weakerHalf)), offset \(grid.offset), n=\(grid.windows))"
    }
    return ([history.finding.rawValue] + scores + [history.statement]).joined(separator: "\t")
}

// Keep the unrounded decision and the selected probe together. In particular,
// a displayed contrast of 6.0 can fall on either side of the threshold.
func historyRecord(_ report: AudioAnalysisReport) -> [String: Any] {
    guard let history = report.transcode else { preconditionFailure("Transcode module required") }
    let grids: [[String: Any]] = history.grids.map { grid in
        ["family": grid.family.rawValue, "upper": grid.upperBand, "match": grid.matches,
         "contrast": grid.contrast, "weakerHalf": grid.weakerHalf,
         "offset": grid.offset, "windows": grid.windows]
    }
    return ["finding": history.finding.rawValue, "grids": grids]
}

// MARK: - Benchmark expectations

struct Expectation {
    var lufs: ClosedRange<Double>?
    /// Substrings that must appear among verdict titles.
    var requiredVerdicts: [String] = []
    /// Substrings that must NOT appear among verdict titles.
    var forbiddenVerdicts: [String] = []
    /// Substrings that must appear among conclusion statements.
    var requiredConclusions: [String] = []
    /// Substrings that must NOT appear among conclusion statements.
    var forbiddenConclusions: [String] = []
    var cutoffRange: ClosedRange<Double>?
    /// When true, a nil cutoff (full bandwidth) also satisfies `cutoffRange`.
    var cutoffMayBeFull = false
    var history: TranscodeAssessment.Finding?
    var notes: String = ""
}

// Ground truth from docs/analysis-corpus.md (ffmpeg-measured LUFS ±1.0).
let expectations: [String: Expectation] = [
    "reference.wav": Expectation(
        lufs: -14.6 ... -12.6,
        forbiddenVerdicts: ["hiss", "muffled"],
        forbiddenConclusions: ["vinyl rip", "tape"],
        cutoffRange: 20_000 ... 22_050, cutoffMayBeFull: true, history: .inconclusive
    ),
    "true_lossless.flac": Expectation(
        lufs: -14.6 ... -12.6,
        cutoffRange: 20_000 ... 22_050, cutoffMayBeFull: true, history: .inconclusive
    ),
    "loud.wav": Expectation(
        lufs: -6.6 ... -4.6,
        requiredVerdicts: ["Very loud master"]
    ),
    "quiet.wav": Expectation(
        lufs: -22.6 ... -20.6,
        requiredVerdicts: ["Quiet master"]
    ),
    "tilt_bassy.wav": Expectation(
        // A +6 dB/120 Hz shelf on bright synthetic material still leaves the
        // absolute tilt far below real-music norms, so single-file analysis
        // cannot honestly call it bass-heavy; comparative mode will.
        forbiddenVerdicts: ["muffled"],
        history: .inconclusive,
        notes: "absolute bass-tilt detection deferred to comparative mode"
    ),
    "tilt_bright.wav": Expectation(
        forbiddenVerdicts: ["Bass-heavy balance", "muffled"]
    ),
    "muffled.wav": Expectation(
        requiredVerdicts: ["muffled"]
    ),
    "hiss.wav": Expectation(
        requiredVerdicts: ["Background hiss"],
        requiredConclusions: ["hiss"],
        forbiddenConclusions: ["vinyl rip"],
        notes: "correlated (mono) noise bed — hiss but no analog attribution"
    ),
    "mp3_128.mp3": Expectation(
        lufs: -15.4 ... -13.4,
        requiredVerdicts: ["Lossy encode"],
        cutoffRange: 15_000 ... 17_500
    ),
    "mp3_320.mp3": Expectation(
        requiredVerdicts: ["Lossy encode"],
        cutoffRange: 19_000 ... 22_050, cutoffMayBeFull: true
    ),
    "aac_96.m4a": Expectation(
        requiredVerdicts: ["Low-bitrate lossy encode"],
        cutoffRange: 13_000 ... 16_500
    ),
    "aac_256.m4a": Expectation(
        requiredVerdicts: ["Lossy encode"],
        cutoffRange: 19_000 ... 22_050, cutoffMayBeFull: true
    ),
    "fake_lossless_mp3128.flac": Expectation(
        cutoffRange: 15_000 ... 17_500,
        history: .evidence, notes: "core trap case: MP3-128 wearing FLAC"
    ),
    "fake_lossless_aac128.flac": Expectation(
        cutoffRange: 13_000 ... 19_500,
        history: .evidence, notes: "trap case: AAC-128 wearing FLAC"
    ),
    "real_reference.wav": Expectation(
        forbiddenVerdicts: ["muffled", "hiss"],
        history: .evidence, notes: "AAC-sourced music with a soft rolloff"
    ),
    "real_loud.wav": Expectation(
        lufs: -8.2 ... -6.2,
        requiredVerdicts: ["Very loud master"]
    ),
    "real_muffled.wav": Expectation(
        requiredVerdicts: ["muffled"]
    ),
    "real_hiss.wav": Expectation(
        // v1's quiet-gap analysis can't see this (music never drops below
        // ≈ −20 dBFS); the v2 minimum-statistics floor is exactly the fix.
        forbiddenVerdicts: ["muffled"],
        requiredConclusions: ["hiss"],
        forbiddenConclusions: ["vinyl rip"],
        notes: "v2 milestone: stationary hiss under gapless music"
    ),
    "real_tape_sim.wav": Expectation(
        requiredConclusions: ["tape"],
        forbiddenConclusions: ["vinyl rip"],
        notes: "decorrelated hiss, gapless — tape attribution"
    ),
    "real_vinyl_sim.wav": Expectation(
        requiredConclusions: ["vinyl rip"],
        notes: "clicks + decorrelated hiss + side rumble, gapless"
    ),
    "mp3_192_modern.mp3": Expectation(
        requiredConclusions: ["looks clean"],
        forbiddenConclusions: ["quality problems"],
        cutoffRange: 18_000 ... 22_050, cutoffMayBeFull: true
    ),
    "mp3_192_early.mp3": Expectation(
        requiredConclusions: ["quality problems"],
        cutoffRange: 15_000 ... 17_500,
        notes: "early-encoder sim: 16 kHz lowpass at 192 kbps, no LAME tag"
    ),
    "mp3_192_intensity.mp3": Expectation(
        requiredConclusions: ["quality problems"],
        notes: "HF mono-ified before encoding — intensity-stereo tell"
    ),
    "transient_reference.wav": Expectation(
        forbiddenConclusions: ["quality problems"],
        history: .insufficient,
        notes: "clean transient probe material"
    ),
    "transient_mp3_128.mp3": Expectation(
        requiredConclusions: ["quality problems"],
        notes: "pre-echo on castanet-style transients at 128 kbps"
    ),
    "transient_mp3_320.mp3": Expectation(
        forbiddenConclusions: ["quality problems"],
        notes: "320 kbps keeps transients clean — pre-echo contrast case"
    ),
    "transient_fake_lossless_mp3128.flac": Expectation(
        cutoffRange: 15_000 ... 17_500,
        history: .review, notes: "Sparse percussion retains a shelf but too few long blocks"
    ),
    "real_mp3_128.mp3": Expectation(
        requiredVerdicts: ["Lossy encode"],
        cutoffRange: 15_000 ... 17_500
    ),
    "real_fake_lossless_mp3128.flac": Expectation(
        cutoffRange: 15_000 ... 17_500,
        history: .evidence, notes: "trap case on real music"
    ),
]

func check(_ report: AudioAnalysisReport, against expectation: Expectation) -> [String] {
    var failures: [String] = []
    if let expected = expectation.history, report.transcode?.finding != expected {
        failures.append("expected encoding history \(expected.rawValue)")
    }
    let titles = report.verdicts.map(\.title)

    if let range = expectation.lufs {
        if let lufs = report.loudness.integratedLUFS {
            if !range.contains(lufs) {
                failures.append("LUFS \(format(lufs)) outside \(range)")
            }
        } else {
            failures.append("LUFS nil, expected \(range)")
        }
    }
    for required in expectation.requiredVerdicts
    where !titles.contains(where: { $0.localizedCaseInsensitiveContains(required) }) {
        failures.append("missing verdict containing “\(required)”")
    }
    for forbidden in expectation.forbiddenVerdicts
    where titles.contains(where: { $0.localizedCaseInsensitiveContains(forbidden) }) {
        failures.append("unexpected verdict containing “\(forbidden)”")
    }
    let statements = report.conclusions.map(\.statement)
    for required in expectation.requiredConclusions
    where !statements.contains(where: { $0.localizedCaseInsensitiveContains(required) }) {
        failures.append("missing conclusion containing “\(required)”")
    }
    for forbidden in expectation.forbiddenConclusions
    where statements.contains(where: { $0.localizedCaseInsensitiveContains(forbidden) }) {
        failures.append("unexpected conclusion containing “\(forbidden)”")
    }
    if let range = expectation.cutoffRange {
        if let cutoff = report.bandwidth.detectedCutoffHz {
            if !range.contains(cutoff) {
                failures.append("cutoff \(format(cutoff / 1_000)) kHz outside \(range.lowerBound / 1_000)–\(range.upperBound / 1_000) kHz")
            }
        } else if !expectation.cutoffMayBeFull {
            failures.append("no cutoff detected, expected \(range.lowerBound / 1_000)–\(range.upperBound / 1_000) kHz")
        }
    }
    return failures
}

// MARK: - Entry point

let arguments = CommandLine.arguments.dropFirst()
guard let mode = arguments.first else {
    print("""
        usage: analysis-cli analyze <file...>
               analysis-cli transcode-json <original> [ffmpeg.wav]
               analysis-cli benchmark <corpus-dir>
               analysis-cli compare <file...>
               analysis-cli compare-benchmark <corpus-dir>
        """)
    exit(2)
}

switch mode {
case "transcode-json":
    let paths = arguments.dropFirst().map { URL(fileURLWithPath: $0) }
    guard (1...2).contains(paths.count) else { exit(2) }
    do {
        let modules: AnalysisSelection = [.transcode, .bitstream]
        let start = ProcessInfo.processInfo.systemUptime
        let report = try AudioAnalysisEngine.analyze(fileAt: paths[0], modules: modules)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let info = report.fileInfo
        var record: [String: Any] = [
            "native": historyRecord(report), "seconds": elapsed, "codec": info.codecDescription,
            "sampleRate": info.sampleRateHz, "duration": info.durationSeconds
        ]
        if paths.count == 2 {
            // Hold metadata and bitstream inspection fixed across decoders.
            let pcm = try AVAudioFile(forReading: paths[1], commonFormat: .pcmFormatFloat32, interleaved: false)
            guard pcm.processingFormat.sampleRate == info.sampleRateHz,
                  Int(pcm.processingFormat.channelCount) == info.channelCount else {
                throw CocoaError(.fileReadCorruptFile)
            }
            record["ffmpeg"] = historyRecord(try AudioAnalysisEngine.analyze(
                file: pcm, fileInfo: info, modules: modules
            ))
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: record, options: .sortedKeys), as: UTF8.self))
    } catch {
        FileHandle.standardError.write(Data("\(paths[0].lastPathComponent): \(error.localizedDescription)\n".utf8))
        exit(1)
    }

case "transcode-pcm":
    // scripts/transcode-scan.py supplies an independent FFmpeg decode.
    let args = Array(arguments.dropFirst())
    guard args.count == 4, let rate = Double(args[1]) else {
        print("usage: analysis-cli transcode-pcm <codec> <kbps> <original> <pcm.wav>")
        exit(2)
    }
    do {
        let url = URL(fileURLWithPath: args[2])
        let pcm = try AVAudioFile(forReading: URL(fileURLWithPath: args[3]), commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = pcm.processingFormat
        let info = AnalyzedFileInfo(
            url: url, fileName: url.lastPathComponent, codecDescription: args[0],
            sampleRateHz: format.sampleRate, channelCount: Int(format.channelCount), bitDepth: nil,
            durationSeconds: Double(pcm.length) / format.sampleRate, dataRateKbps: rate,
            isLosslessCodec: ["FLAC", "Apple Lossless", "PCM"].contains(args[0])
        )
        let report = try AudioAnalysisEngine.analyze(file: pcm, fileInfo: info, modules: [.transcode, .bitstream])
        guard let history = report.transcode else { exit(1) }
        print(describe(history))
    } catch {
        print(error.localizedDescription)
        exit(1)
    }

case "analyze":
    for path in arguments.dropFirst() {
        let url = URL(fileURLWithPath: path)
        do {
            // Spectrogram included so ad-hoc runs exercise the full app path
            // (benchmark mode skips it purely for speed).
            let report = try AudioAnalysisEngine.analyze(fileAt: url, modules: .all)
            print(describe(report))
        } catch {
            print("\(url.lastPathComponent): FAILED — \(error.localizedDescription)")
        }
    }

case "benchmark":
    guard arguments.count >= 2 else {
        print("usage: analysis-cli benchmark <corpus-dir>")
        exit(2)
    }
    let corpusDir = URL(fileURLWithPath: Array(arguments)[1])
    var passCount = 0
    var failCount = 0
    var missing: [String] = []

    for (fileName, expectation) in expectations.sorted(by: { $0.key < $1.key }) {
        let url = corpusDir.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            missing.append(fileName)
            continue
        }
        do {
            // Everything except the display-only spectrogram, for speed.
            let report = try AudioAnalysisEngine.analyze(
                fileAt: url, modules: AnalysisSelection.all.subtracting([.spectrogram])
            )
            let failures = check(report, against: expectation)
            if failures.isEmpty {
                passCount += 1
                print("PASS  \(fileName)\(expectation.notes.isEmpty ? "" : "  (\(expectation.notes))")")
            } else {
                failCount += 1
                print("FAIL  \(fileName)")
                failures.forEach { print("      - \($0)") }
                print("      " + describe(report).replacingOccurrences(of: "\n", with: "\n      "))
            }
        } catch {
            failCount += 1
            print("FAIL  \(fileName) — analysis threw: \(error.localizedDescription)")
        }
    }

    if !missing.isEmpty {
        print("\nmissing corpus files (run scripts/make-analysis-corpus.sh): \(missing.joined(separator: ", "))")
    }
    print("\n\(passCount) passed, \(failCount) failed, \(missing.count) missing")
    exit(failCount == 0 ? 0 : 1)

case "compare":
    let paths = Array(arguments.dropFirst())
    guard paths.count >= 2 else {
        print("usage: analysis-cli compare <fileA> <fileB> [more…]")
        exit(2)
    }
    runComparison(urls: paths.map { URL(fileURLWithPath: $0) })

case "compare-benchmark":
    guard arguments.count >= 2 else {
        print("usage: analysis-cli compare-benchmark <corpus-dir>")
        exit(2)
    }
    runComparativeBenchmark(corpusDir: URL(fileURLWithPath: Array(arguments)[1]))

default:
    print("unknown mode “\(mode)”")
    exit(2)
}
