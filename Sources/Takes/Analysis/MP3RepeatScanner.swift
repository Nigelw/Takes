import Foundation

/// Supplemental evidence for the Analysis window only. Keep the CLI's
/// decision separate from the native codec and bandwidth assessment.
struct MP3RepeatResult: Decodable, Sendable {
    enum Finding: String, Decodable {
        case possibleRepeat = "possible-repeat"
        case possibleShift = "possible-shift"
        case unsupported, insufficient, inconclusive
    }

    struct Phase: Decodable {
        let finding: Finding
        let peak: Int?
        let score: Double?
        let weaker: Double?
    }

    let finding: Finding
    let pairsFinding: Finding?
    let ratio: Double?
    let phase: Phase?
    var later: [Phase] = []
    var passageError: String?

    enum CodingKeys: String, CodingKey {
        case finding, pairsFinding, ratio, phase
    }

    var passages: [Phase] { [phase].compactMap { $0 } + later }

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

    private func request<T: Decodable>(_ url: URL, start: Int? = nil) throws -> T {
        try Task.checkCancellation()
        let request = Request(path: url.path, start: start)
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

    func check(_ report: AudioAnalysisReport, extraPassages: Bool) throws -> MP3RepeatCheck? {
        let file = report.fileInfo
        guard report.analyzedModules.contains(.transcode), file.codecDescription == "MP3" else { return nil }
        guard file.channelCount == 2, file.sampleRateHz == 44_100,
              report.mp3Stream.map({ $0.meanBitrateKbps == 320 && !$0.usesIntensityStereo }) ?? true
        else {
            return .measured(MP3RepeatResult(finding: .unsupported, pairsFinding: nil, ratio: nil, phase: nil))
        }
        do {
            try startWorker()
            var result: MP3RepeatResult = try request(file.url)
            if extraPassages, result.phase != nil {
                // Round up to a multiple of 576, preserving the phase origin.
                for i in 1...3 {
                    let start = 2297 * 576 * i
                    guard file.durationSeconds >= Double(start) / 44_100 + 5 else { break }
                    do {
                        result.later.append(try request(file.url, start: start))
                    } catch {
                        try Task.checkCancellation()
                        result.passageError = "Couldn’t check the passage starting at \(i * 30) seconds."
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
