import XCTest
@testable import Takes

final class AnalysisEngineTests: XCTestCase {
    private let sampleRate = 48_000.0

    private func sine(frequency: Double, amplitude: Float, seconds: Double) -> [Float] {
        let count = Int(seconds * sampleRate)
        return (0 ..< count).map {
            amplitude * Float(sin(2 * .pi * frequency * Double($0) / sampleRate))
        }
    }

    private func whiteNoise(amplitude: Float, seconds: Double, seed: UInt64 = 1) -> [Float] {
        var state = seed
        let count = Int(seconds * sampleRate)
        return (0 ..< count).map { _ in
            // xorshift64: deterministic noise so thresholds are stable.
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            let unit = Float(state % 2_000_001) / 1_000_000 - 1
            return amplitude * unit
        }
    }

    // MARK: Loudness (BS.1770 reference points)

    func testIntegratedLoudnessOfFullScaleStereoSineReadsZero() {
        // BS.1770 reference point: a 0 dBFS 997 Hz sine in ONE channel reads
        // −3.01 LKFS, so the same sine in both stereo channels reads ≈0.
        let meter = LoudnessMeter(sampleRate: sampleRate, channelCount: 2)
        let signal = sine(frequency: 997, amplitude: 1.0, seconds: 5)
        signal.withUnsafeBufferPointer { pointer in
            meter.process(channels: [pointer, pointer])
        }
        let result = meter.finalize()
        XCTAssertNotNil(result.integratedLUFS)
        XCTAssertEqual(result.integratedLUFS!, 0.0, accuracy: 0.5)
        XCTAssertEqual(result.samplePeakDBFS, 0, accuracy: 0.05)
    }

    func testIntegratedLoudnessOfMonoSineIsMinusThreeLKFS() {
        // The −3.01 LKFS single-channel reference case from BS.1770-4.
        let meter = LoudnessMeter(sampleRate: sampleRate, channelCount: 1)
        let signal = sine(frequency: 997, amplitude: 1.0, seconds: 5)
        signal.withUnsafeBufferPointer { meter.process(channels: [$0]) }
        XCTAssertEqual(meter.finalize().integratedLUFS!, -3.01, accuracy: 0.5)
    }

    func testQuietSineGainMovesLoudnessLinearly() {
        let meter = LoudnessMeter(sampleRate: sampleRate, channelCount: 2)
        // −20 dB amplitude ⇒ loudness should fall by exactly 20 LU.
        let signal = sine(frequency: 997, amplitude: 0.1, seconds: 5)
        signal.withUnsafeBufferPointer { meter.process(channels: [$0, $0]) }
        XCTAssertEqual(meter.finalize().integratedLUFS!, -20.0, accuracy: 0.5)
    }

    func testClippedRunsAreCounted() {
        let meter = LoudnessMeter(sampleRate: sampleRate, channelCount: 1)
        var signal = sine(frequency: 100, amplitude: 0.5, seconds: 1)
        // Two separated bursts of hard clipping.
        for index in 1_000 ..< 1_020 { signal[index] = 1.0 }
        for index in 30_000 ..< 30_010 { signal[index] = -1.0 }
        signal.withUnsafeBufferPointer { meter.process(channels: [$0]) }
        XCTAssertEqual(meter.finalize().clippedRunCount, 2)
    }

    // MARK: Spectrum

    func testAverageSpectrumPeaksAtSineFrequency() {
        let welch = WelchSpectrumAccumulator(sampleRate: sampleRate)
        welch.process(monoSamples: sine(frequency: 3_000, amplitude: 0.5, seconds: 3))
        let spectrum = welch.finalize()

        let peakBin = spectrum.magnitudesDB.indices.max(by: { spectrum.magnitudesDB[$0] < spectrum.magnitudesDB[$1] })!
        let peakFrequency = Double(peakBin) * spectrum.binWidthHz
        XCTAssertEqual(peakFrequency, 3_000, accuracy: spectrum.binWidthHz * 2)
        // 0.5 amplitude sine ⇒ −6 dBFS spectral line under our normalization.
        XCTAssertEqual(Double(spectrum.magnitudesDB[peakBin]), -6.02, accuracy: 1.5)
    }

    func testBandwidthDetectsSharpCutoff() {
        // Synthetic spectrum: flat −40 dB up to 16 kHz, −110 dB above —
        // the signature of a 128 kbps MP3 encode.
        let binWidth = sampleRate / 8_192
        let binCount = 4_096
        let cutoffBin = Int(16_000 / binWidth)
        var magnitudes = [Float](repeating: -40, count: binCount)
        for bin in cutoffBin ..< binCount { magnitudes[bin] = -110 }
        let spectrum = AverageSpectrum(binWidthHz: binWidth, magnitudesDB: magnitudes)

        let bandwidth = SpectrumMetrics.bandwidth(from: spectrum, sampleRate: sampleRate)
        XCTAssertNotNil(bandwidth.detectedCutoffHz)
        XCTAssertEqual(bandwidth.detectedCutoffHz!, 16_000, accuracy: 300)
        XCTAssertEqual(bandwidth.confidence, .high)
        XCTAssertGreaterThan(bandwidth.shelfDepthDB ?? 0, 50)
    }

    func testBandwidthReportsFullSpectrumForWideband() {
        let binWidth = sampleRate / 8_192
        // Gently sloping spectrum with content all the way to Nyquist.
        let magnitudes = (0 ..< 4_096).map { -40 - Float($0) * 0.002 }
        let spectrum = AverageSpectrum(binWidthHz: binWidth, magnitudesDB: magnitudes)

        let bandwidth = SpectrumMetrics.bandwidth(from: spectrum, sampleRate: sampleRate)
        XCTAssertNil(bandwidth.detectedCutoffHz)
    }

    func testTonalBalanceTiltReflectsSpectrumShape() {
        let binWidth = sampleRate / 8_192
        // Strongly bass-weighted spectrum: −20 dB below 250 Hz, −60 above.
        let magnitudes = (0 ..< 4_096).map { bin -> Float in
            Double(bin) * binWidth < 250 ? -20 : -60
        }
        let spectrum = AverageSpectrum(binWidthHz: binWidth, magnitudesDB: magnitudes)
        let balance = SpectrumMetrics.tonalBalance(from: spectrum)

        let bass = balance.bands.first { $0.name == "Bass" }!.relativeDB
        let treble = balance.bands.first { $0.name == "Treble" }!.relativeDB
        XCTAssertGreaterThan(bass - treble, 15)
        XCTAssertLessThan(balance.spectralCentroidHz, 900)
    }

    // MARK: Spectrogram

    func testSpectrogramAccumulatorSurvivesHopLargerThanFFTSize() {
        // Files longer than ~51 s derive a hop larger than the FFT size;
        // regression test for the removeFirst overrun that crashed on them.
        let totalFrames = Int(300 * sampleRate)
        let accumulator = SpectrogramAccumulator(sampleRate: sampleRate, expectedFrameCount: totalFrames)
        let chunk = whiteNoise(amplitude: 0.1, seconds: 1)
        var fed = 0
        while fed < totalFrames {
            accumulator.process(monoSamples: chunk)
            fed += chunk.count
        }
        let spectrogram = accumulator.finalize(durationSeconds: 300)
        XCTAssertNotNil(spectrogram)
        // Column count should land near the target, not explode or collapse.
        let width = spectrogram!.image.width
        XCTAssertGreaterThan(width, SpectrogramAccumulator.targetColumnCount / 2)
        XCTAssertLessThan(width, SpectrogramAccumulator.targetColumnCount * 2)
    }

    // MARK: Noise floor

    func testQuietFramesFindHissUnderMusic() {
        let collector = QuietFrameCollector(sampleRate: sampleRate)
        // "Music" bursts with hissy gaps at ≈ −52 dBFS.
        let loud = sine(frequency: 440, amplitude: 0.8, seconds: 2)
        let hiss = whiteNoise(amplitude: 0.0044, seconds: 2)
        collector.process(monoSamples: loud)
        collector.process(monoSamples: hiss)
        collector.process(monoSamples: loud)

        let metrics = collector.finalize()
        XCTAssertEqual(metrics.noiseFloorDBFS, -52, accuracy: 4)
        XCTAssertGreaterThan(metrics.quietFrameSpectralFlatness, 0.25)
    }

    func testDigitalSilenceReadsAsPristineFloor() {
        let collector = QuietFrameCollector(sampleRate: sampleRate)
        collector.process(monoSamples: sine(frequency: 440, amplitude: 0.8, seconds: 2))
        collector.process(monoSamples: [Float](repeating: 0, count: Int(2 * sampleRate)))
        let metrics = collector.finalize()
        XCTAssertLessThan(metrics.noiseFloorDBFS, -100)
    }
}

final class TranscodeDetectorTests: XCTestCase {
    private func info(_ codec: String, rate: Double = 320) -> AnalyzedFileInfo {
        AnalyzedFileInfo(
            url: URL(fileURLWithPath: "/dev/null"), fileName: "test", codecDescription: codec,
            sampleRateHz: 44_100, channelCount: 2, bitDepth: 16, durationSeconds: 10,
            dataRateKbps: rate, isLosslessCodec: codec == "FLAC"
        )
    }

    private let shelf = BandwidthMetrics(
        nyquistHz: 22_050, detectedCutoffHz: 16_000, shelfDepthDB: 60, confidence: .high
    )
    private let full = BandwidthMetrics.unavailable(sampleRate: 44_100)
    private let weak = TransformGrid(family: .aac, windows: 48, offset: 0, contrast: 3, weakerHalf: 2)

    func testMatchingPhaseMustRepeatInBothGroups() {
        let sporadic = TransformGrid(family: .mp3, windows: 48, offset: 137, contrast: 10, weakerHalf: 1)
        XCTAssertFalse(sporadic.matches)
        let repeated = TransformGrid(family: .aac, windows: 48, offset: 137, contrast: 10, weakerHalf: 6)
        let result = TranscodeAssessment(file: info("FLAC"), grids: [repeated], bandwidth: full, stream: nil)
        XCTAssertEqual(result.finding, .evidence)
        XCTAssertTrue(result.statement.contains("AAC"))
    }

    func testCutoffAloneCannotEstablishHistory() {
        for (codec, rate, expected) in [
            ("FLAC", 900.0, TranscodeAssessment.Finding.review), ("MP3", 320, .review),
            ("MP3", 128, .inconclusive)
        ] {
            let result = TranscodeAssessment(
                file: info(codec, rate: rate), grids: [weak], bandwidth: shelf, stream: nil
            )
            XCTAssertEqual(result.finding, expected)
        }
        let neutral = TranscodeAssessment(file: info("FLAC"), grids: [weak], bandwidth: full, stream: nil)
        XCTAssertEqual(neutral.finding, .inconclusive)
    }

    func testNeverCountsTheCurrentCodecAsAnEarlierEncode() {
        for (codec, expected) in [("MP3", ["AAC"]), ("AAC", ["MP3"]), ("Opus", [])] {
            let detector = TranscodeDetector(sampleRate: 44_100, frameCount: 100_000, codec: codec, lossless: false)
            XCTAssertEqual(detector.results().map { $0.family.rawValue }, expected)
        }
    }

    func testAbstainsOnShortUnsupportedAndSilentAudio() {
        for (rate, frames) in [(44_100.0, 10_000), (96_000, 240_000), (48_000, 96_000)] {
            let detector = TranscodeDetector(sampleRate: rate, frameCount: frames, codec: "FLAC", lossless: true)
            [Float](repeating: 0, count: frames).withUnsafeBufferPointer { detector.process($0) }
            let result = TranscodeAssessment(file: info("FLAC"), grids: detector.results(), bandwidth: full, stream: nil)
            XCTAssertEqual(result.finding, .insufficient)
        }
    }

    func testNoiseDoesNotMatchAcrossIrregularChunkBoundaries() {
        var seed: UInt64 = 1337
        let samples = (0..<88_200).map { _ -> Float in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            return Float(seed >> 32) / Float(UInt32.max) - 0.5
        }
        let detector = TranscodeDetector(sampleRate: 44_100, frameCount: samples.count, codec: "PCM", lossless: true)
        samples.withUnsafeBufferPointer { buffer in
            for start in stride(from: 0, to: samples.count, by: 827) {
                detector.process(UnsafeBufferPointer(rebasing: buffer[start..<min(start + 827, samples.count)]))
            }
        }
        XCTAssertEqual(detector.results().map(\.windows), [48, 28])
        XCTAssertFalse(detector.results().contains(where: \.matches))
    }
}

@MainActor
final class AnalysisBatchTests: XCTestCase {
    private func waitForBatch(_ controller: AnalysisController) async throws {
        let deadline = ContinuousClock.now + .seconds(90)
        while controller.isAnalyzing {
            if ContinuousClock.now >= deadline {
                controller.stop()
                throw CocoaError(.userCancelled)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testOrderedQueueDeduplicatesAndResumesAfterStop() async throws {
        let controller = AnalysisController()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("missing.wav")
        let alias = root.appendingPathComponent("alias.wav")
        let broken = root.appendingPathComponent("broken.wav")
        try Data([0]).write(to: broken)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: broken)
        controller.add([url, broken, url, alias])
        XCTAssertEqual(controller.items.map { $0.url.lastPathComponent }, ["missing.wav", "broken.wav"])
        controller.selection = []
        controller.run(all: false)
        XCTAssertFalse(controller.isAnalyzing)
        controller.selection = [.transcode]
        controller.run(all: false)
        controller.stop()
        try await waitForBatch(controller)
        XCTAssertEqual(controller.pending, 2)
        controller.run(all: false)
        controller.add([root.appendingPathComponent("later.mp3")])
        controller.selectedID = controller.items[1].id
        controller.clear()
        try await waitForBatch(controller)
        XCTAssertEqual(controller.completed, 3)
        XCTAssertEqual(controller.total, 3)
        XCTAssertEqual(controller.selected?.url.lastPathComponent, "broken.wav")
        for item in controller.items {
            guard case .failed = item.state else { return XCTFail("Missing per-file error") }
        }
        controller.removeSelected()
        XCTAssertEqual(controller.items.count, 2)
        controller.clear()
        XCTAssertNil(controller.selected)
        XCTAssertTrue(controller.items.isEmpty)
    }

    func testRepeatRequiresMatchingPositiveShiftsOrAlignedEvidence() throws {
        // A single 288-sample shift occurred on a verified direct encode.
        let response = Data(#"{"finding":"inconclusive","ratio":0.997}"#.utf8)
        var result = try JSONDecoder().decode(MP3RepeatResult.self, from: response)
        result.passages = [
            .init(startSample: 0, finding: .possibleShift, peak: 288),
            .init(startSample: 1_323_072, finding: .inconclusive, peak: 288),
            .init(startSample: 2_646_144, finding: .possibleShift, peak: 287)
        ]
        XCTAssertEqual(result.finding, .inconclusive)
        XCTAssertTrue(result.confirmedShifts.isEmpty)
        result.passages.append(.init(startSample: 3_969_216, finding: .possibleShift, peak: 287))
        XCTAssertEqual(result.finding, .possibleRepeat)
        XCTAssertEqual(result.confirmedShifts, [287])

        result.passages.removeLast()
        result.passageNote = "Partial scan"
        XCTAssertEqual(result.finding, .inconclusive)
        XCTAssertEqual(MP3RepeatResult(pairsFinding: .possibleRepeat, ratio: 1.2).finding, .possibleRepeat)
        XCTAssertEqual(MP3RepeatResult(pairsFinding: .insufficient, ratio: nil).finding, .insufficient)
        XCTAssertEqual(MP3RepeatResult(pairsFinding: .unsupported, ratio: nil).finding, .unsupported)
    }

    func testTimingPassagesAreDisjointAndPreserveTheGranuleGrid() {
        XCTAssertEqual(MP3RepeatScanner.passageRanges(duration: 9), [])
        XCTAssertEqual(MP3RepeatScanner.passageRanges(duration: 30),
                       [0..<661_824, 661_824..<1_323_000])
        XCTAssertEqual(MP3RepeatScanner.passageRanges(duration: 300).map(\.lowerBound),
                       [0, 1_323_072, 2_646_144, 3_969_216])
        for duration in [10.5, 14, 29, 30, 34, 35, 36, 61, 92, 100, 120, 180] {
            let ranges = MP3RepeatScanner.passageRanges(duration: duration)
            XCTAssertTrue((2...4).contains(ranges.count))
            for range in ranges {
                XCTAssertEqual(range.lowerBound % 576, 0)
                XCTAssertTrue((220_500...1_323_000).contains(range.count))
                XCTAssertLessThanOrEqual(range.upperBound, Int(duration * 44_100))
            }
            for (a, b) in zip(ranges, ranges.dropFirst()) {
                XCTAssertLessThanOrEqual(a.upperBound, b.lowerBound)
            }
        }
    }

    func testBundledMP3WorkerWithMixedBatch() async throws {
        for resource in ["mp3_repeat.py", "mp3_phase.py", "mp3-pairs.c", "mp3-phase.c"] {
            XCTAssertNotNil(Bundle.main.url(forResource: resource, withExtension: nil))
        }
        let fm = FileManager.default
        let roots = ["/opt/homebrew", "/usr/local"]
        guard let ffmpeg = roots.map({ $0 + "/bin/ffmpeg" }).first(where: fm.isExecutableFile(atPath:)),
              roots.contains(where: { fm.fileExists(atPath: $0 + "/opt/mpg123/include/mpg123.h") })
        else { throw XCTSkip("The experimental scanner needs FFmpeg and mpg123.") }

        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        func encode(_ name: String, _ args: [String], rate: String = "320k") throws -> URL {
            let url = dir.appendingPathComponent(name + ".mp3")
            let task = Process()
            task.executableURL = URL(fileURLWithPath: ffmpeg)
            task.arguments = ["-nostdin", "-v", "error"] + args + ["-c:a", "libmp3lame", "-b:a", rate, url.path]
            try task.run()
            task.waitUntilExit()
            XCTAssertEqual(task.terminationStatus, 0)
            return url
        }
        let noise = ["-f", "lavfi", "-i", "anoisesrc=c=pink:s=1:r=44100:d=14:a=0.3",
                     "-f", "lavfi", "-i", "anoisesrc=c=pink:s=2:r=44100:d=14:a=0.3",
                     "-filter_complex", "amerge=inputs=2"]
        let first = try encode("first", noise, rate: "128k")
        let aligned = try encode("aligned", ["-i", first.path])
        let shifted = try encode("shifted ’ 137", ["-i", first.path, "-af", "atrim=start_sample=137"])
        let direct = try encode("direct", noise)
        let batch = AnalysisController()
        batch.add([first, aligned, dir.appendingPathComponent("missing.wav"), shifted, direct])
        batch.selection = [.transcode, .bitstream]
        batch.run(all: false)
        try await waitForBatch(batch)
        let results = batch.items.compactMap { item -> MP3RepeatResult? in
            if case .finished(_, .measured(let result)) = item.state { return result }
            if case .finished(_, .unavailable(let error)) = item.state { XCTFail(error) }
            return nil
        }
        XCTAssertEqual(results.map(\.finding), [.unsupported, .possibleRepeat, .possibleRepeat, .inconclusive])
        guard case .finished(let report, .measured(let shiftedResult)) = batch.items[3].state else {
            return XCTFail("Expected a timing check on the shifted file")
        }
        XCTAssertEqual(shiftedResult.passages.map(\.shift), [439, 439])
        XCTAssertEqual(shiftedResult.confirmedShifts, [439])
        XCTAssertEqual(shiftedResult.pairsFinding, .inconclusive)
        XCTAssertTrue(results.contains { $0.pairsFinding == .possibleRepeat })
        XCTAssertEqual(batch.items[3].summary, "Possible MP3 repeat")
        XCTAssertEqual(batch.completed, 5)
        let alignedCheck = try await MP3RepeatScanner().check(report, checkTiming: false)
        guard case .measured(let alignedOnly) = alignedCheck else {
            return XCTFail("Expected the aligned check to run independently")
        }
        XCTAssertTrue(alignedOnly.passages.isEmpty)
        XCTAssertEqual(alignedOnly.finding, .inconclusive)
        let item = AnalysisController.Item(url: shifted, state: .finished(report, alignedCheck))
        XCTAssertNotEqual(item.summary, "Possible MP3 repeat")
        batch.selection = [.bitstream]
        batch.run(all: true)
        try await waitForBatch(batch)
        guard case .finished(_, nil) = batch.items[1].state else {
            return XCTFail("Disabling Transcode Detection must skip both checks")
        }
    }
}
