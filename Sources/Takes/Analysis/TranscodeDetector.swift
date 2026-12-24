import Accelerate
import Foundation

/// A lossy encoder often rounds small transform coefficients to zero. If
/// decoded PCM is still on the encoder's sample grid, repeating the transform
/// at the right offset recovers many more isolated zeros than at other offsets.
/// See docs/transcode-detection.md for the assumptions and failure cases.
struct TransformGrid {
    enum Family: String {
        case mp3 = "MP3"
        case aac = "AAC"

        var hop: Int { self == .mp3 ? 576 : 1024 }
    }

    let family: Family
    var upperBand = false
    let windows: Int
    let offset: Int
    /// Peak relative to all phases in standard deviations. Not a probability.
    let contrast: Double
    let weakerHalf: Double

    var matches: Bool { windows >= 16 && contrast >= 6 && weakerHalf >= 3 }
}

/// Samples a fixed number of short excerpts from the first channel during
/// the normal streaming pass. No seek or whole-file buffer is needed.
final class TranscodeDetector {
    private let probes: [GridProbe]

    init(sampleRate: Double, frameCount: Int, codec: String, lossless: Bool) {
        // A matching grid in the current codec is expected even on a single
        // encode. Only a *different* grid can supply evidence of an earlier one.
        let families: [TransformGrid.Family]
        if ![44_100, 48_000].contains(sampleRate) || Double(frameCount) < 2 * sampleRate {
            families = []
        } else if lossless {
            families = [.mp3, .aac]
        } else if codec == "MP3" {
            families = [.aac]
        } else if codec == "AAC" {
            families = [.mp3]
        } else {
            families = []
        }
        probes = families.map { GridProbe(family: $0, frameCount: frameCount) }
    }

    func process(_ samples: UnsafeBufferPointer<Float>) {
        for probe in probes { probe.process(samples) }
    }

    func results() -> [TransformGrid] { probes.map { $0.result() } }
}

private final class GridProbe {
    private let family: TransformGrid.Family
    private let starts: [Int]
    private let window: [Float]
    private let dct: vDSP.DCT?
    private var position = 0
    private var next = 0
    private var excerpt: [Float] = []
    private var accepted = 0
    private var counts: [[Double]]
    private var upperCounts: [[Double]]
    private var input: [Float]
    private var folded: [Float]
    private var output: [Float]

    init(family: TransformGrid.Family, frameCount: Int) {
        self.family = family
        let n = family.hop
        let count = min(48, frameCount / (3 * n))
        // Whole-hop spacing preserves the same unknown phase after trimming.
        starts = (0..<count).map { ($0 * (frameCount / n - 3) / (count - 1)) * n }
        window = (0..<2*n).map { Float(sin((Double($0) + 0.5) * .pi / Double(2*n))) }
        counts = Array(repeating: Array(repeating: 0, count: n), count: 2)
        upperCounts = counts
        input = Array(repeating: 0, count: 2*n)
        dct = family == .aac ? vDSP.DCT(count: n, transformType: .IV) : nil
        // Accelerate's DCT-IV handles 1024 directly. Batch all 576 phases
        // into a matrix multiply for the non-power-of-two MP3 approximation.
        folded = Array(repeating: 0, count: family == .mp3 ? n*n : n)
        output = folded
    }

    func process(_ samples: UnsafeBufferPointer<Float>) {
        defer { position += samples.count }
        while next < starts.count {
            let start = max(0, starts[next] - position)
            let end = min(samples.count, starts[next] + 3 * family.hop - position)
            guard start < end else { break }
            excerpt.append(contentsOf: samples[start..<end])
            guard excerpt.count == 3 * family.hop else { break }
            measure()
            excerpt.removeAll(keepingCapacity: true)
            next += 1
        }
    }

    private static let mp3Basis: [Float] = {
        let n = TransformGrid.Family.mp3.hop
        return (0..<n*n).map { i in
            let j = Double(i / n) + 0.5
            let k = Double(i % n) + 0.5
            return Float(cos(j * k * .pi / Double(n)))
        }
    }()

    private func measure() {
        let n = family.hop
        guard vDSP.rootMeanSquare(excerpt) > 0.0001 else { return }
        let half = accepted % 2
        accepted += 1
        excerpt.withUnsafeBufferPointer { samples in
            for phase in 0..<n {
                let slice = UnsafeBufferPointer(rebasing: samples[phase..<(phase + 2*n)])
                vDSP.multiply(slice, window, result: &input)
                // Fold the sine-windowed 2N samples onto a length-N DCT-IV.
                let row = family == .mp3 ? phase * n : 0
                for k in 0..<n/2 {
                    folded[row + k] = -input[3*n/2 - 1 - k] - input[3*n/2 + k]
                    folded[row + k + n/2] = input[k] - input[n - 1 - k]
                }
                if let dct {
                    dct.transform(folded, result: &output)
                    counts[half][phase] += holes(row: 0)
                }
            }
        }
        if family == .mp3 {
            let width = vDSP_Length(n)
            vDSP_mmul(folded, 1, Self.mp3Basis, 1, &output, 1, width, width, width)
            for phase in 0..<n {
                let row = phase * n
                counts[half][phase] += holes(row: row)
                // High-bitrate MP3s can preserve the midrange too well for
                // the broad test. Probe weaker nulls near the top separately.
                upperCounts[half][phase] += holes(row: row, upperBand: true)
            }
        }
    }

    private func holes(row: Int, upperBand: Bool = false) -> Double {
        // Empty bands contribute no votes without live neighbors.
        let n = family.hop
        var score = 0.0
        let lower = upperBand ? n * 7 / 10 : n / 16
        let upper = upperBand ? n * 93 / 100 : n * 4 / 5
        let ratio: Float = upperBand ? 12 : 40
        for k in (row + lower)..<(row + upper) {
            let neighbors = abs(output[k-1]) + abs(output[k+1])
            if neighbors > 0.002 && ratio * abs(output[k]) < neighbors { score += 1 }
        }
        return score
    }

    func result() -> TransformGrid {
        let broad = score(counts, upperBand: false)
        guard family == .mp3, !broad.matches else { return broad }
        let upper = score(upperCounts, upperBand: true)
        return upper.matches || upper.contrast > broad.contrast ? upper : broad
    }

    private func score(_ counts: [[Double]], upperBand: Bool) -> TransformGrid {
        let combined = zip(counts[0], counts[1]).map(+)
        let peak = combined.indices.max { combined[$0] < combined[$1] } ?? 0
        func contrast(_ scores: [Double]) -> Double {
            let mean = scores.reduce(0, +) / Double(scores.count)
            let variance = scores.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(scores.count)
            // Require enough observations for a meaningful peak on sparse material.
            guard mean >= (upperBand ? 0.5 : 2) * Double(accepted), variance > 0 else { return 0 }
            return (scores[peak] - mean) / sqrt(variance)
        }
        return TransformGrid(
            family: family, upperBand: upperBand, windows: accepted, offset: peak, contrast: contrast(combined),
            weakerHalf: min(contrast(counts[0]), contrast(counts[1]))
        )
    }
}

struct TranscodeAssessment {
    enum Finding: String {
        case evidence, review, inconclusive, insufficient
    }

    let finding: Finding
    let grids: [TransformGrid]
    let statement: String
    let details: [String]

    init(file: AnalyzedFileInfo, grids: [TransformGrid], bandwidth: BandwidthMetrics, stream: MP3StreamInfo?) {
        self.grids = grids
        let matches = grids.filter(\.matches)
        let cutoff = bandwidth.confidence == .low ? nil : bandwidth.detectedCutoffHz
        var notes = matches.map { grid in
            let region = grid.upperBand ? "High-frequency gaps" : "Near-zero coefficients"
            return "\(region) cluster every \(grid.family.hop) samples across \(grid.windows) excerpts. This pattern is consistent with \(grid.family.rawValue) compression."
        }
        if let cutoff {
            notes.append(String(format: "A sharp cutoff appears at %.1f kHz.", cutoff / 1_000))
        }

        if !matches.isEmpty {
            finding = .evidence
            let family = matches.count == 1 ? matches[0].family.rawValue : "lossy"
            statement = file.isLosslessCodec
                ? "Possible \(family) source in this lossless file."
                : "Possible \(family) source before the current \(file.codecDescription) encode."
            notes.append("Lossy stems or samples can leave a trace in a mix. Check the spectrogram before drawing conclusions about the whole recording.")
        } else if grids.isEmpty {
            finding = .insufficient
            statement = "Encoding history unavailable."
            notes.append("This test needs at least two seconds of 44.1 or 48 kHz PCM, FLAC, Apple Lossless, MP3 or AAC-LC audio.")
        } else if let cutoff, file.isLosslessCodec, cutoff < bandwidth.nyquistHz * 0.91 {
            finding = .review
            statement = "Bandwidth is limited. Source uncertain."
            notes.append("Filtering, sample-rate conversion and lossy encoding can all leave this edge. Check the spectrogram for gaps below it.")
        } else if let cutoff, !file.isLosslessCodec, file.channelCount == 2,
                  (stream?.meanBitrateKbps ?? file.dataRateKbps) >= 250,
                  cutoff < min(18_500, (stream?.declaredLowpassHz ?? 20_000) - 1_500) {
            finding = .review
            statement = "Narrow bandwidth for this bitrate. Check the source."
            notes.append("An earlier low-bitrate encode, the master or the current encoder settings could explain this cutoff.")
        } else if grids.contains(where: { $0.windows < 16 }) {
            finding = .insufficient
            statement = "Too little active audio to assess encoding history."
            notes.append("The test needs at least 16 active excerpts per grid in the first channel.")
        } else {
            finding = .inconclusive
            statement = "No clear trace of an earlier encode."
            notes.append("High bitrates, resampling and editing can hide a previous encode. This result cannot establish a lossless source.")
        }
        if !file.isLosslessCodec, !grids.isEmpty {
            notes.append("Repeated encodes with the same codec can leave the same pattern as a single encode.")
        }
        details = notes
    }

    var conclusion: SourceConclusion {
        SourceConclusion(
            kind: finding == .evidence ? .transcodeEvidence : .uncertainHistory,
            statement: statement, confidence: finding == .evidence ? .medium : .low,
            evidence: details
        )
    }
}
