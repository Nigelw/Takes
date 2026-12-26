import Foundation

/// The Analysis window combines independent aligned and timing checks.
/// The CLI's single-passage benchmark remains a separate baseline.
struct MP3RepeatResult: Decodable, Sendable {
    enum Finding: String, Decodable {
        case possibleRepeat = "possible-repeat"
        case possibleShift = "possible-shift"
        case unsupported, insufficient, inconclusive
    }

    struct Phase: Decodable, Sendable {
        let startSample: Int
        let finding: Finding
        let peak: Int?

        var shift: Int? { finding == .possibleShift ? peak : nil }
    }

    let pairsFinding: Finding
    let ratio: Double?
    var passages: [Phase] = []
    var passageNote: String?

    // The first worker request returns just the coefficient test.
    enum CodingKeys: String, CodingKey {
        case pairsFinding = "finding", ratio
    }

    var confirmedShifts: Set<Int> {
        var seen = Set<Int>()
        var matches = Set<Int>()
        for shift in passages.compactMap(\.shift) {
            if !seen.insert(shift).inserted { matches.insert(shift) }
        }
        return matches
    }

    var finding: Finding {
        if pairsFinding == .unsupported || pairsFinding == .possibleRepeat { return pairsFinding }
        if !confirmedShifts.isEmpty { return .possibleRepeat }
        if pairsFinding == .insufficient && passages.allSatisfy({ $0.finding == .insufficient }) {
            return .insufficient
        }
        return .inconclusive
    }

    var title: String {
        switch finding {
        case .possibleRepeat: "Possible earlier MP3 encode"
        case .unsupported: "MP3 repeat check unsupported"
        case .insufficient: "Too little audio for the MP3 repeat check"
        default: "MP3 repeat check inconclusive"
        }
    }
}

enum MP3RepeatCheck: Sendable {
    case measured(MP3RepeatResult)
    case unavailable(String)
}

/// One worker per batch. It builds the same two helpers as double-mp3.py
/// in its own temporary directory. All process I/O stays off the main actor.
actor MP3RepeatScanner {
    private struct Request: Encodable {
        let path: String
        let start: Int?
        let end: Int?
    }

    private struct Failure: Error, Decodable {
        let error: String
    }

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var startupFailure: String?

    deinit {
        try? input.fileHandleForWriting.close()
    }

    private func startWorker() throws {
        if let startupFailure { throw Failure(error: startupFailure) }
        if process.isRunning { return }
        guard process.processIdentifier == 0 else {
            throw Failure(error: "The MP3 scanner stopped. Start a new batch to retry.")
        }
        let fm = FileManager.default
        let prefixes = ["/opt/homebrew", "/usr/local"]
        guard let script = Bundle.main.url(forResource: "mp3_repeat", withExtension: "py"),
              let prefix = prefixes.first(where: { fm.fileExists(atPath: $0 + "/opt/mpg123/include/mpg123.h") }),
              prefixes.contains(where: { fm.isExecutableFile(atPath: $0 + "/bin/ffmpeg") }),
              fm.isExecutableFile(atPath: "/usr/bin/python3") else {
            throw Failure(error: "The extra MP3 checks need the Xcode command line tools and Homebrew packages ffmpeg and mpg123.")
        }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-E", "-s", "-B", script.path]
        process.environment = [
            "PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin",
            "MPG123_PREFIX": prefix + "/opt/mpg123",
            "TMPDIR": fm.temporaryDirectory.path,
            "HOME": fm.homeDirectoryForCurrentUser.path
        ]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
    }

    private func request<T: Decodable>(_ url: URL, passage: Range<Int>? = nil) throws -> T {
        try Task.checkCancellation()
        let request = Request(path: url.path, start: passage?.lowerBound, end: passage?.upperBound)
        var data = try JSONEncoder().encode(request)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)

        // Exactly one response per request. There is never a second request
        // in flight while reading a potentially fragmented JSON line.
        var response = Data()
        repeat {
            let next = output.fileHandleForReading.availableData
            guard !next.isEmpty else { throw Failure(error: "The MP3 scanner stopped unexpectedly.") }
            response.append(next)
        } while response.last != 10
        let decoder = JSONDecoder()
        if let failure = try? decoder.decode(Failure.self, from: response) { throw failure }
        return try decoder.decode(T.self, from: response)
    }

    /// Start each passage on the MP3 granule grid so offsets are comparable.
    /// Match the study's two halves for clips without a second 30-second start.
    static func passageRanges(duration: Double) -> [Range<Int>] {
        let rate = 44_100, granule = 576
        let minimum = 5 * rate, length = 30 * rate
        guard duration.isFinite, duration >= 10 else { return [] }
        func roundUp(_ n: Int) -> Int { (n + granule - 1) / granule * granule }
        let stride = roundUp(length)
        let frames = Int(min(duration * Double(rate), Double(4 * stride)))
        if frames < stride + minimum {
            let end = min(length, frames)
            let split = roundUp(end / 2)
            guard end - split >= minimum else { return [] }
            return [0..<split, split..<end]
        }
        return (0..<4).compactMap { i in
            let start = i * stride
            guard frames - start >= minimum else { return nil }
            return start..<min(start + length, frames)
        }
    }

    func check(_ report: AudioAnalysisReport, checkTiming: Bool) throws -> MP3RepeatCheck? {
        let file = report.fileInfo
        guard report.analyzedModules.contains(.transcode), file.codecDescription == "MP3" else { return nil }
        guard file.channelCount == 2, file.sampleRateHz == 44_100,
              report.mp3Stream.map({ $0.meanBitrateKbps == 320 && !$0.usesIntensityStereo }) ?? true
        else {
            return .measured(MP3RepeatResult(pairsFinding: .unsupported, ratio: nil))
        }
        do {
            try startWorker()
            var result: MP3RepeatResult = try request(file.url)
            guard result.pairsFinding != .unsupported else { return .measured(result) }
            let ranges = Self.passageRanges(duration: file.durationSeconds)
            if !checkTiming {
                result.passageNote = "Timing check turned off."
            } else if ranges.isEmpty {
                result.passageNote = "Too little audio for two timing checks."
            } else {
                for range in ranges {
                    do {
                        result.passages.append(try request(file.url, passage: range))
                    } catch {
                        try Task.checkCancellation()
                        result.passageNote = "Couldn’t finish the timing check."
                        break
                    }
                }
            }
            return .measured(result)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let message = (error as? Failure)?.error ?? error.localizedDescription
            if !process.isRunning { startupFailure = message }
            return .unavailable(message)
        }
    }
}
