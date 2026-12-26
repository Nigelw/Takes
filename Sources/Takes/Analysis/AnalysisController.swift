import Foundation

/// The Analysis window owns a queue of file URLs, independent of playback.
@MainActor
final class AnalysisController: ObservableObject {
    struct Item: Identifiable {
        enum State {
            case ready, analyzing
            case finished(AudioAnalysisReport, MP3RepeatCheck?)
            case failed(String)
        }

        let url: URL
        var id: URL { url }
        var state: State = .ready

        var isReady: Bool {
            if case .ready = state { return true }
            return false
        }

        var summary: String {
            switch state {
            case .ready: return "Ready"
            case .analyzing: return "Analyzing…"
            case .failed: return "Couldn’t analyze"
            case let .finished(report, check):
                if case .measured(let result) = check, result.finding == .possibleRepeat {
                    return "Possible MP3 repeat"
                }
                if let history = report.transcode {
                    switch history.finding {
                    case .evidence: return "Possible earlier encode"
                    case .review: return "Review bandwidth"
                    case .insufficient: return "Insufficient audio"
                    case .inconclusive: break
                    }
                    if case .unavailable = check { return "MP3 check unavailable" }
                    return "Inconclusive"
                }
                return "Analyzed"
            }
        }
    }

    @Published private(set) var items: [Item] = []
    @Published var selectedID: URL?
    @Published var selection: AnalysisSelection = .all
    @Published var checkMP3Timing = true
    @Published var configuring = false
    @Published private(set) var isAnalyzing = false
    @Published private(set) var stopping = false
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    private var analysisTask: Task<Void, Never>?

    var selected: Item? { items.first { $0.id == selectedID } }
    var pending: Int { items.filter(\.isReady).count }

    func add(_ urls: [URL]) {
        var seen = Set(items.map(\.id))
        let additions = urls.compactMap { url -> Item? in
            let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
            return seen.insert(canonical).inserted ? Item(url: canonical) : nil
        }
        guard let first = additions.first else { return }
        items += additions
        if isAnalyzing {
            total += additions.count
        } else {
            selectedID = first.id
            configuring = true
        }
    }

    func removeSelected() {
        guard !isAnalyzing, let index = items.firstIndex(where: { $0.id == selectedID }) else { return }
        items.remove(at: index)
        selectedID = items.isEmpty ? nil : items[min(index, items.count - 1)].id
    }

    func clear() {
        guard !isAnalyzing else { return }
        items = []
        selectedID = nil
        configuring = false
    }

    func stop() {
        guard isAnalyzing else { return }
        stopping = true
        analysisTask?.cancel()
    }

    /// Run the pending files, or explicitly replace every report with a new run.
    func run(all: Bool) {
        guard !isAnalyzing, !items.isEmpty, !selection.isEmpty else { return }
        if all {
            for i in items.indices { items[i].state = .ready }
        }
        guard let first = items.firstIndex(where: \.isReady) else { return }
        let modules = selection
        let checkTiming = checkMP3Timing
        let scanner = MP3RepeatScanner()
        selectedID = items[first].id
        configuring = false
        completed = 0
        total = pending
        isAnalyzing = true
        analysisTask = Task {
            defer {
                isAnalyzing = false
                stopping = false
                analysisTask = nil
            }
            // Appending is allowed during the run. Removal and reordering are
            // disabled until the worker returns, so the current index is stable.
            var index = first
            while index < items.count && !Task.isCancelled {
                defer { index += 1 }
                guard items[index].isReady else { continue }
                let url = items[index].url
                items[index].state = .analyzing
                do {
                    let result = try await Self.analyze(url, modules: modules, scanner: scanner, checkTiming: checkTiming)
                    try Task.checkCancellation()
                    items[index].state = result
                } catch {
                    if Task.isCancelled {
                        items[index].state = .ready
                        return
                    }
                    items[index].state = .failed(error.localizedDescription)
                }
                completed += 1
            }
        }
    }

    private nonisolated static func analyze(
        _ url: URL, modules: AnalysisSelection, scanner: MP3RepeatScanner, checkTiming: Bool
    ) async throws -> Item.State {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        let report = try AudioAnalysisEngine.analyze(fileAt: url, modules: modules)
        try Task.checkCancellation()
        let check = try await scanner.check(report, checkTiming: checkTiming)
        return .finished(report, check)
    }
}
