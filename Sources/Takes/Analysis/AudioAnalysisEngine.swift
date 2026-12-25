import AVFoundation
import Foundation

/// Decodes an audio file and runs every analysis accumulator over it in a
/// single streaming pass, then interprets the metrics into verdicts.
///
/// Pure and UI-independent so the benchmark CLI can drive it against the
/// test corpus (`scripts/make-analysis-corpus.sh`).
enum AudioAnalysisEngine {
    enum AnalysisError: LocalizedError {
        case emptyFile

        var errorDescription: String? {
            switch self {
            case .emptyFile: return "The file contains no audio."
            }
        }
    }

    /// Frames decoded per read; keeps memory flat regardless of file length.
    private static let chunkFrameCount: AVAudioFrameCount = 1 << 16

    static func analyze(
        fileAt url: URL,
        modules: AnalysisSelection = .all
    ) throws -> AudioAnalysisReport {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let duration = Double(file.length) / file.processingFormat.sampleRate
        let info = fileInfo(for: url, file: file, durationSeconds: duration)
        return try analyze(file: file, fileInfo: info, modules: modules)
    }

    /// The command-line experiments can supply externally decoded Float32
    /// PCM while retaining the codec and bitrate of the original file.
    static func analyze(
        file: AVAudioFile, fileInfo: AnalyzedFileInfo, modules: AnalysisSelection
    ) throws -> AudioAnalysisReport {
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        let channelCount = Int(format.channelCount)
        let totalFrames = Int(file.length)
        guard totalFrames > 0, channelCount > 0 else { throw AnalysisError.emptyFile }

        let durationSeconds = Double(totalFrames) / sampleRate
        let url = fileInfo.url

        // Only build the accumulators the caller asked for; the expensive
        // ones (analog, lossy, spectrogram) are exactly what the window's
        // toggles switch off to save time.
        let loudnessMeter = modules.contains(.loudness)
            ? LoudnessMeter(sampleRate: sampleRate, channelCount: channelCount) : nil
        let transcode = modules.contains(.transcode) ? TranscodeDetector(
            sampleRate: sampleRate, frameCount: totalFrames,
            codec: fileInfo.codecDescription, lossless: fileInfo.isLosslessCodec
        ) : nil
        let welch = modules.contains(.tonalBalance) || transcode != nil
            ? WelchSpectrumAccumulator(sampleRate: sampleRate) : nil
        let quietFrames = modules.contains(.noiseFloor)
            ? QuietFrameCollector(sampleRate: sampleRate) : nil
        // Stereo analyzers see at most two channels; surround content is
        // rare in Takes and the front pair carries the evidence they need.
        let analyzedChannelCount = min(channelCount, 2)
        let analogSource = modules.contains(.analogSource)
            ? AnalogSourceAnalyzer(sampleRate: sampleRate, channelCount: analyzedChannelCount) : nil
        let lossyArtifacts = modules.contains(.lossyArtifacts)
            ? LossyArtifactAnalyzer(sampleRate: sampleRate, channelCount: analyzedChannelCount) : nil
        let spectrogram = modules.contains(.spectrogram)
            ? SpectrogramAccumulator(sampleRate: sampleRate, expectedFrameCount: totalFrames) : nil

        // The mono mix and per-channel copies are only worth computing if
        // something downstream consumes them.
        let needsMonoMix = welch != nil || quietFrames != nil || spectrogram != nil
        let needsChannelArrays = analogSource != nil || lossyArtifacts != nil
        let needsAudioPass = loudnessMeter != nil || needsMonoMix || needsChannelArrays

        if needsAudioPass {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrameCount) else {
                throw AnalysisError.emptyFile
            }

            var monoMix = [Float]()
            while file.framePosition < file.length {
                try Task.checkCancellation()
                try file.read(into: buffer, frameCount: chunkFrameCount)
                let frameCount = Int(buffer.frameLength)
                guard frameCount > 0, let channelData = buffer.floatChannelData else { break }

                let channels = (0 ..< channelCount).map {
                    UnsafeBufferPointer(start: channelData[$0], count: frameCount)
                }
                loudnessMeter?.process(channels: channels)
                transcode?.process(channels[0])

                if needsMonoMix {
                    // Mono mix (average of channels) feeds the spectral accumulators.
                    monoMix.removeAll(keepingCapacity: true)
                    monoMix.append(contentsOf: channels[0])
                    if channelCount > 1 {
                        for channel in channels.dropFirst() {
                            for index in 0 ..< frameCount { monoMix[index] += channel[index] }
                        }
                        let scale = 1 / Float(channelCount)
                        for index in 0 ..< frameCount { monoMix[index] *= scale }
                    }
                    welch?.process(monoSamples: monoMix)
                    quietFrames?.process(monoSamples: monoMix)
                    spectrogram?.process(monoSamples: monoMix)
                }

                if needsChannelArrays {
                    let channelArrays = channels.prefix(analyzedChannelCount).map(Array.init)
                    analogSource?.process(channels: channelArrays)
                    lossyArtifacts?.process(channels: channelArrays)
                }
            }
        }

        let loudness: LoudnessMetrics
        if let loudnessResult = loudnessMeter?.finalize() {
            loudness = LoudnessMetrics(
                integratedLUFS: loudnessResult.integratedLUFS,
                samplePeakDBFS: loudnessResult.samplePeakDBFS,
                crestFactorDB: loudnessResult.samplePeakDBFS - loudnessResult.overallRMSDBFS,
                clippedSampleRunCount: loudnessResult.clippedRunCount
            )
        } else {
            loudness = .unavailable
        }

        let spectrum = welch?.finalize() ?? .unavailable(sampleRate: sampleRate)
        let tonalBalance = welch != nil ? SpectrumMetrics.tonalBalance(from: spectrum) : .unavailable
        let bandwidth = welch != nil
            ? SpectrumMetrics.bandwidth(from: spectrum, sampleRate: sampleRate)
            : .unavailable(sampleRate: sampleRate)
        let noiseFloor = quietFrames?.finalize() ?? .unavailable
        let analogSourceMetrics = analogSource?.finalize() ?? .unavailable
        let lossyArtifactMetrics = lossyArtifacts?.finalize() ?? .unavailable
        // Bitstream inspection failing (I/O aside) just means "not an MP3";
        // provenance evidence is additive, never required.
        let mp3Stream = modules.contains(.bitstream) ? (try? MP3BitstreamInspector.inspect(fileAt: url)) ?? nil : nil

        let history = transcode.map {
            TranscodeAssessment(file: fileInfo, grids: $0.results(), bandwidth: bandwidth, stream: mp3Stream)
        }
        return AudioAnalysisReport(
            fileInfo: fileInfo,
            analyzedModules: modules,
            loudness: loudness,
            tonalBalance: tonalBalance,
            noiseFloor: noiseFloor,
            bandwidth: bandwidth,
            analogSource: analogSourceMetrics,
            lossyArtifacts: lossyArtifactMetrics,
            mp3Stream: mp3Stream,
            averageSpectrum: spectrum,
            spectrogram: spectrogram?.finalize(durationSeconds: durationSeconds),
            transcode: history,
            conclusions: SourceInference.conclusions(
                modules: modules,
                fileInfo: fileInfo,
                loudness: loudness,
                noiseFloor: noiseFloor,
                bandwidth: bandwidth,
                analogSource: analogSourceMetrics,
                lossyArtifacts: lossyArtifactMetrics,
                mp3Stream: mp3Stream,
                transcode: history
            ),
            verdicts: AnalysisVerdictBuilder.verdicts(
                modules: modules,
                fileInfo: fileInfo,
                loudness: loudness,
                tonalBalance: tonalBalance,
                noiseFloor: noiseFloor,
                bandwidth: bandwidth
            )
        )
    }

    // MARK: File info

    private static func fileInfo(for url: URL, file: AVAudioFile, durationSeconds: Double) -> AnalyzedFileInfo {
        let settings = file.fileFormat.settings
        let formatID = (settings[AVFormatIDKey] as? NSNumber).map { AudioFormatID($0.uint32Value) }
        let bitDepth = (settings[AVLinearPCMBitDepthKey] as? NSNumber)?.intValue
        let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let dataRateKbps = durationSeconds > 0 ? Double(fileSize) * 8 / durationSeconds / 1_000 : 0

        return AnalyzedFileInfo(
            url: url,
            fileName: url.lastPathComponent,
            codecDescription: codecDescription(formatID: formatID, url: url),
            sampleRateHz: file.fileFormat.sampleRate,
            channelCount: Int(file.fileFormat.channelCount),
            bitDepth: bitDepth == 0 ? nil : bitDepth,
            durationSeconds: durationSeconds,
            dataRateKbps: dataRateKbps,
            isLosslessCodec: formatID.map(isLossless) ?? false
        )
    }

    private static func isLossless(_ formatID: AudioFormatID) -> Bool {
        switch formatID {
        case kAudioFormatLinearPCM, kAudioFormatFLAC, kAudioFormatAppleLossless:
            return true
        default:
            return false
        }
    }

    private static func codecDescription(formatID: AudioFormatID?, url: URL) -> String {
        guard let formatID else { return url.pathExtension.uppercased() }
        switch formatID {
        case kAudioFormatLinearPCM: return "PCM (\(url.pathExtension.uppercased()))"
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatAppleLossless: return "Apple Lossless"
        case kAudioFormatMPEG4AAC: return "AAC"
        case kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: return "HE-AAC"
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatMPEGLayer2: return "MP2"
        case kAudioFormatOpus: return "Opus"
        case kAudioFormatAC3: return "AC-3"
        default:
            // Render the FourCC (e.g. "aac ") for formats not special-cased.
            let bytes = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((formatID >> $0) & 0xFF))) }
            return String(bytes).trimmingCharacters(in: .whitespaces).uppercased()
        }
    }
}
