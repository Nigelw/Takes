import AVFoundation
import Foundation
import Observation
#if DEBUG
import os
#endif

@MainActor
@Observable
final class PlaybackController {
    static let maximumTrackCount = 32

    private(set) var session = ComparisonSession()

    /// The opaque activation that owns the currently committed runtime. The
    /// activation identity changes on every replacement, including when the
    /// same playlist item is entered again.
    private(set) var runtimeContext: PlaylistRuntimeContext?

    /// Called only when a Repeat Off session reaches its natural end.
    /// Pausing, stopping, replacement, and playback errors do not call it.
    @ObservationIgnored var onPlaybackEnded: ((PlaylistRuntimeContext?) -> Void)?

    /// The window currently drawn, in absolute seconds — a sub-window of the
    /// content range `[timelineStart, timelineEnd]`; when it equals the content
    /// range the timeline is fully zoomed out ("fit"). See `TimelineViewport`.
    ///
    /// Stored OUTSIDE `session` on purpose: Observation tracks `session` as a
    /// single property, and `visibleStart` is written on every horizontal
    /// scroll event (and every zoomed playback-follow step). Keeping the
    /// window here means those writes invalidate only the small leaf views
    /// that read it, never the views that read `session`. All writes go
    /// through `setVisibleWindow` so `laneWindowStart` stays in sync.
    private(set) var visibleStart: TimeInterval = 0
    private(set) var visibleSpan: TimeInterval = 0
    private(set) var settledViewportRevision = 0
    @ObservationIgnored private var viewportChanged = false

    var visibleEnd: TimeInterval {
        visibleStart + visibleSpan
    }

    /// Grid-quantized start of the lane drawing window: `visibleStart` rounded
    /// down to a half-viewport grid (the lanes draw a 2×-viewport window slid
    /// by a leaf offset — see `LaneViewport`). Written with an equality guard,
    /// so views keyed on the window re-run only when the viewport crosses a
    /// grid boundary or the zoom changes — not per scroll event.
    private(set) var laneWindowStart: TimeInterval = 0

    /// Sole mutation path for the visible window. Guards every write (with
    /// `@Observable`, assigning an equal value still invalidates observers).
    private func setVisibleWindow(start: TimeInterval? = nil, span: TimeInterval? = nil) {
        if let start, visibleStart != start {
            visibleStart = start
            viewportChanged = true
        }
        if let span, visibleSpan != span {
            visibleSpan = span
            viewportChanged = true
        }
        // Matches the view's `makeLaneViewport` span clamp.
        let quantum = max(visibleSpan, 0.001) / 2
        let windowStart = (visibleStart / quantum).rounded(.down) * quantum
        if laneWindowStart != windowStart { laneWindowStart = windowStart }
        publishSettledViewport()
    }

    // Save observation follows completed viewport changes. Rendering still
    // reads the live window throughout a gesture or playback page turn.
    private func publishSettledViewport() {
        guard viewportChanged, scrollAnimation == nil, !isTimelineScrollActive else { return }
        viewportChanged = false
        settledViewportRevision &+= 1
    }

    private(set) var playbackError: PlaybackError?
    /// Whether an auto-align run is in flight (drives the toolbar button's
    /// spinner and blocks re-entry).
    private(set) var isAligning = false
    /// Progress (0...1) of the tempo-analysis pass, or `nil` while idle or
    /// during the quick first pass (which shows an indeterminate spinner).
    private(set) var alignmentProgress: Double?
    /// Set when the quick pass leaves unaligned tracks: the UI surfaces a
    /// warning control beside the button whose popover offers the slower tempo
    /// analysis on them.
    private(set) var tempoAnalysisOffer: TempoAnalysisOffer?
    /// A brief success/failure flash on the Auto-Align button, auto-cleared a
    /// couple seconds after an alignment run finishes.
    private(set) var alignmentOutcome: AlignmentOutcome?
    /// The transport timestamp string shown while playing. Maintained by the
    /// transport tick but written only when the rendered text changes (~1×/s
    /// at mm:ss precision), so the readout re-renders per displayed second
    /// instead of per tick — and, unlike a `TimelineView(.animation)` readout,
    /// keeps the window's display-link layout cycle idle. While paused the
    /// readout derives directly from `transportPosition`.
    private(set) var playingReadoutText = 0.0.formattedSignedTimestamp
    @ObservationIgnored weak var settings: AppSettings?

    /// Tracks the quick alignment pass couldn't match, held while the user
    /// decides whether to run tempo analysis on them.
    struct TempoAnalysisOffer: Equatable {
        let trackIDs: [SessionTrack.ID]
        let trackNames: [String]
    }

    enum AlignmentOutcome: Equatable {
        case success
        case failure
    }

    @ObservationIgnored private var alignmentOutcomeClearTask: Task<Void, Never>?

    /// Every asynchronous import, replacement, and analysis operation captures
    /// this value before its first suspension. A runtime transition advances it
    /// so stable track IDs cannot make an old completion look current after a
    /// same-item reentry.
    @ObservationIgnored private var runtimeGeneration: UInt64 = 0
    @ObservationIgnored private var pendingRuntimeContext: PlaylistRuntimeContext?
    @ObservationIgnored private var alignmentTask: Task<Void, Never>?
    @ObservationIgnored private var tempoAnalysisTask: Task<Void, Never>?

    @ObservationIgnored private let loader: AudioFileLoading
    @ObservationIgnored private let libraryTrackSelector: LibraryTrackSelecting
    @ObservationIgnored private let streamingTrackResolver: StreamingTrackResolving
    @ObservationIgnored private let streamingDownloadCache: StreamingDownloadCache
    @ObservationIgnored private let ytdlpManager: YTDLPManaging
    @ObservationIgnored private let engine = AVAudioEngine()
    nonisolated private static let maximumSilenceBufferDuration: TimeInterval = 5

    #if DEBUG
    /// Verification signal for the gapless-loop work: logs, at each loop wrap,
    /// whether it was handled by the pre-queued path or a full reschedule, and
    /// the main-thread time the wrap handling took.
    nonisolated private static let loopWrapLog = Logger(
        subsystem: "com.nigelwarren.Takes",
        category: "loop-wrap"
    )
    #endif

    @ObservationIgnored private var engineConfigured = false
    @ObservationIgnored private var runtimeTracksByID: [SessionTrack.ID: RuntimeTrack] = [:]
    /// Schedule anchors: the transport position playback started from and the
    /// host time it started at. Observable (not ignored) on purpose — they
    /// change exactly when the transport is re-anchored (play, pause, seek,
    /// loop wrap), so observers of `remotePlaybackSnapshot()` and the playhead
    /// can track those events without depending on the ticking
    /// `transportPosition`.
    private var playbackStartedAt: CFTimeInterval?
    private var playbackStartedFromTransport: TimeInterval = 0
    @ObservationIgnored private var transportStoppedAtTimelineStart = true
    /// Whether the next loop iteration is already scheduled behind the current
    /// one on every player, so a wrap is gapless bookkeeping rather than a
    /// stop/reschedule/play round-trip. Armed by `establishLoopPreQueue` after
    /// any (re)schedule while a wrapping end-action is active; cleared whenever
    /// the players are stopped (which wipes their scheduled queue).
    @ObservationIgnored private var isLoopPreQueued = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var engineConfigurationObserver: NotificationObserverToken?
    @ObservationIgnored private var scrollAnimationTimer: Timer?
    @ObservationIgnored private var scrollAnimation: ScrollAnimation?
    @ObservationIgnored private var isTimelineScrollActive = false
    @ObservationIgnored private var streamingCacheFilesByTrackID: [SessionTrack.ID: URL] = [:]

    /// A short tween of `visibleStart`, used to animate the catch-up scroll when
    /// playback starts with the playhead off-screen.
    private struct ScrollAnimation {
        let from: TimeInterval
        let to: TimeInterval
        let startedAt: CFTimeInterval
        let duration: CFTimeInterval
    }

    /// Kept quick so the animation finishes well before the first page jump.
    private static let scrollCatchUpDuration: CFTimeInterval = 0.2

    /// Duration of the animated page turn at the edge during playback. Shorter
    /// than the catch-up so it stays out of the way at high zoom, where pages
    /// come quickly.
    private static let pageAnimationDuration: CFTimeInterval = 0.15

    private struct RuntimeTrack {
        let file: AVAudioFile
        let player: AVAudioPlayerNode
        let mixer: AVAudioMixerNode
    }

    private struct PreparedTrackLoad {
        let metadata: LoadedTrack
        let file: AVAudioFile
    }

    private final class NotificationObserverToken {
        private let token: NSObjectProtocol

        init(_ token: NSObjectProtocol) {
            self.token = token
        }

        deinit {
            NotificationCenter.default.removeObserver(token)
        }
    }

    init(
        loader: AudioFileLoading = AudioFileLoader(),
        libraryTrackSelector: LibraryTrackSelecting = LibraryTrackSelectionLoader(),
        streamingTrackResolver: StreamingTrackResolving = StreamingTrackResolver(),
        streamingDownloadCache: StreamingDownloadCache = StreamingDownloadCache(
            rootURL: PlaybackController.defaultStreamingDownloadCacheRoot()
        ),
        ytdlpManager: YTDLPManaging = YTDLPManager()
    ) {
        self.loader = loader
        self.libraryTrackSelector = libraryTrackSelector
        self.streamingTrackResolver = streamingTrackResolver
        self.streamingDownloadCache = streamingDownloadCache
        self.ytdlpManager = ytdlpManager
        engineConfigurationObserver = NotificationObserverToken(NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleAudioEngineConfigurationChange()
            }
        })
        prepareStreamingDownloadCache()
    }

    var displayedTrackRowCount: Int {
        session.tracks.count
    }

    /// Number of audio runtime tracks currently attached to the controller.
    /// This deliberately excludes playlist items that are not active.
    var runtimeTrackCount: Int {
        runtimeTracksByID.count
    }

    // MARK: - Runtime boundary

    /// Replace the active comparison runtime with a supplied session. File
    /// preparation happens before the old nodes are torn down, so preparation
    /// failures or a superseded replacement leave the previous runtime intact.
    /// Once commit begins, a scheduling failure leaves the new runtime stopped.
    /// The supplied session's IDs, gain, offsets, repeat/loop configuration,
    /// and playing state are preserved.
    func replaceRuntimeSession(
        _ newSession: ComparisonSession,
        context: PlaylistRuntimeContext
    ) async throws {
        guard newSession.tracks.count <= Self.maximumTrackCount else {
            let skippedFileNames = Array(newSession.tracks.dropFirst(Self.maximumTrackCount))
                .map { $0.loadedTrack.displayName.ifEmpty($0.loadedTrack.url.lastPathComponent) }
            throw PlaybackError.trackLimitExceeded(
                limit: Self.maximumTrackCount,
                skippedFileNames: skippedFileNames
            )
        }

        try validateRuntimeSession(newSession)

        let generation = beginRuntimeReplacement(context: context)
        defer {
            if runtimeGeneration == generation, pendingRuntimeContext == context {
                pendingRuntimeContext = nil
            }
        }

        var preparedTracks: [(sessionTrack: SessionTrack, file: AVAudioFile)] = []
        preparedTracks.reserveCapacity(newSession.tracks.count)
        var didBeginCommit = false
        var preparingURL: URL?
        do {
            // A missing version keeps its lane but gets no audio nodes, so
            // it is silent like a track out of range.
            for sessionTrack in newSession.tracks where !sessionTrack.loadedTrack.isMissing {
                preparingURL = sessionTrack.loadedTrack.url
                try Task.checkCancellation()
                let file = try loader.makeAudioFile(from: sessionTrack.loadedTrack.url)
                try Task.checkCancellation()
                guard isCurrentReplacement(generation: generation, context: context) else {
                    throw CancellationError()
                }
                preparedTracks.append((sessionTrack: sessionTrack, file: file))
            }

            guard isCurrentReplacement(generation: generation, context: context) else {
                throw CancellationError()
            }
            try Task.checkCancellation()

            didBeginCommit = true
            try commitRuntimeSession(
                newSession,
                context: context,
                preparedTracks: preparedTracks
            )
            pendingRuntimeContext = nil
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as PlaybackError {
            if didBeginCommit {
                abortCommittedRuntimeSession()
            }
            throw error
        } catch {
            if didBeginCommit {
                abortCommittedRuntimeSession()
            }
            throw PlaybackError.failedToOpenFile(
                preparingURL
                    ?? newSession.tracks.first?.loadedTrack.url
                    ?? URL(fileURLWithPath: "")
            )
        }
    }

    private func validateRuntimeSession(_ candidate: ComparisonSession) throws {
        guard candidate.timelineStart.isFinite,
              candidate.timelineEnd.isFinite,
              candidate.timelineEnd >= candidate.timelineStart,
              candidate.duration.isFinite,
              candidate.playbackStart.isFinite,
              candidate.playbackEnd.isFinite,
              candidate.transportPosition.isFinite,
              candidate.transportPosition >= candidate.timelineStart,
              candidate.transportPosition <= candidate.timelineEnd else {
            throw PlaybackError.schedulingFailed
        }

        var seenIDs = Set<SessionTrack.ID>()
        for track in candidate.tracks {
            let loadedTrack = track.loadedTrack
            guard seenIDs.insert(track.id).inserted,
                  loadedTrack.duration.isFinite,
                  loadedTrack.duration > 0,
                  loadedTrack.sampleRate.isFinite,
                  loadedTrack.sampleRate > 0,
                  loadedTrack.offsetSeconds.isFinite,
                  (loadedTrack.offsetSeconds + loadedTrack.duration).isFinite,
                  loadedTrack.gainDB.isFinite else {
                throw PlaybackError.schedulingFailed
            }
        }

        if let activeTrackID = candidate.activeTrackID,
           !seenIDs.contains(activeTrackID) {
            throw PlaybackError.schedulingFailed
        }

        if candidate.duration > 0,
           (candidate.transportPosition < candidate.timelineStart
            || candidate.transportPosition > candidate.timelineEnd) {
            throw PlaybackError.schedulingFailed
        }

        if let loop = candidate.loopRegion {
            guard candidate.duration > 0,
                  loop.start.isFinite,
                  loop.end.isFinite,
                  loop.start < loop.end,
                  loop.start >= candidate.timelineStart,
                  loop.end <= candidate.timelineEnd else {
                throw PlaybackError.schedulingFailed
            }
            if candidate.transportPosition < loop.start || candidate.transportPosition > loop.end {
                throw PlaybackError.schedulingFailed
            }
        }

        if candidate.isPlaying,
           (!candidate.isPlayable || candidate.transportPosition >= candidate.playbackEnd) {
            throw PlaybackError.schedulingFailed
        }
    }

    /// Invalidate the active runtime identity and every pending completion.
    /// This tears down transient audio state but intentionally leaves
    /// streaming-download ownership untouched.
    func invalidateRuntimeContext() {
        invalidatePendingRuntimeWork()
        runtimeContext = nil
        stopScrollAnimation()
        teardownRuntimeTracks()
        timer?.invalidate()
        timer = nil
        session = ComparisonSession()
        transportStoppedAtTimelineStart = true
        playbackStartedAt = nil
        playbackStartedFromTransport = 0
        isLoopPreQueued = false
        playingReadoutText = session.transportPosition.formattedSignedTimestamp
        setVisibleWindow(start: 0, span: 0)
        pauseEngine()
    }

    private func beginRuntimeReplacement(context: PlaylistRuntimeContext) -> UInt64 {
        invalidatePendingRuntimeWork()
        pendingRuntimeContext = context
        return runtimeGeneration
    }

    private func invalidatePendingRuntimeWork() {
        runtimeGeneration &+= 1
        pendingRuntimeContext = nil
        alignmentTask?.cancel()
        alignmentTask = nil
        tempoAnalysisTask?.cancel()
        tempoAnalysisTask = nil
        alignmentOutcomeClearTask?.cancel()
        alignmentOutcomeClearTask = nil
        isAligning = false
        alignmentProgress = nil
        tempoAnalysisOffer = nil
        alignmentOutcome = nil
    }

    private func isCurrentReplacement(
        generation: UInt64,
        context: PlaylistRuntimeContext
    ) -> Bool {
        runtimeGeneration == generation && pendingRuntimeContext == context
    }

    private func isCurrentRuntimeOperation(
        generation: UInt64,
        context: PlaylistRuntimeContext?
    ) -> Bool {
        runtimeGeneration == generation
            && runtimeContext == context
            && pendingRuntimeContext == nil
    }

    private func commitRuntimeSession(
        _ newSession: ComparisonSession,
        context: PlaylistRuntimeContext,
        preparedTracks: [(sessionTrack: SessionTrack, file: AVAudioFile)]
    ) throws {
        stopScrollAnimation()
        teardownRuntimeTracks()
        timer?.invalidate()
        timer = nil
        playbackStartedAt = nil
        playbackStartedFromTransport = newSession.transportPosition
        transportStoppedAtTimelineStart = newSession.transportPosition == newSession.timelineStart
        isLoopPreQueued = false

        session = newSession
        runtimeContext = context
        playingReadoutText = session.transportPosition.formattedSignedTimestamp
        setVisibleWindow(start: session.timelineStart, span: session.duration)

        configureEngine()
        for preparedTrack in preparedTracks {
            attachRuntimeTrack(
                for: preparedTrack.sessionTrack.id,
                file: preparedTrack.file
            )
        }

        guard !session.isPlaying else {
            try ensureEngineRunning()
            try rescheduleAndStart(from: session.transportPosition)
            transportStoppedAtTimelineStart = false
            playbackStartedFromTransport = session.transportPosition
            playbackStartedAt = CACurrentMediaTime()
            startTimer()
            applyAudibility()
            return
        }

        for runtime in runtimeTracksInSessionOrder() {
            runtime.player.stop()
        }
        applyAudibility()
        pauseEngine()
    }

    /// Leave the controller in a stopped, empty-runtime state when scheduling a
    /// committed candidate fails after the previous nodes have been torn down.
    private func abortCommittedRuntimeSession() {
        stopScrollAnimation()
        teardownRuntimeTracks()
        timer?.invalidate()
        timer = nil
        session.isPlaying = false
        playbackStartedAt = nil
        playbackStartedFromTransport = session.transportPosition
        transportStoppedAtTimelineStart = session.transportPosition == session.timelineStart
        isLoopPreQueued = false
        runtimeContext = nil
        applyAudibility()
        pauseEngine()
    }

    func loadImportedFiles(_ urls: [URL]) async {
        await loadImportedFiles(urls, additionalFailures: [], blindShuffle: { $0.shuffled() })
    }

    func loadImportedFiles(
        _ urls: [URL],
        blindShuffle: ([SessionTrack]) -> [SessionTrack]
    ) async {
        await loadImportedFiles(urls, additionalFailures: [], blindShuffle: blindShuffle)
    }

    private func loadImportedFiles(
        _ urls: [URL],
        additionalFailures: [ImportFailure],
        blindShuffle: ([SessionTrack]) -> [SessionTrack]
    ) async {
        guard !urls.isEmpty || !additionalFailures.isEmpty else { return }

        let generation = runtimeGeneration
        let operationContext = runtimeContext
        guard isCurrentRuntimeOperation(generation: generation, context: operationContext) else { return }

        let wasPlaying = session.isPlaying
        var preparedLoads: [PreparedTrackLoad] = []
        var failures = additionalFailures
        var skippedFileNames: [String] = []
        var importedTrackURLs = Set(session.tracks.map { Self.timelineIdentityURL(for: $0.loadedTrack.url) })

        for url in urls {
            let identityURL = Self.timelineIdentityURL(for: url)
            guard importedTrackURLs.insert(identityURL).inserted else {
                continue
            }

            guard session.tracks.count + preparedLoads.count < Self.maximumTrackCount else {
                skippedFileNames.append(url.lastPathComponent.ifEmpty(url.path))
                continue
            }

            do {
                preparedLoads.append(try await prepareTrackLoad(from: url, generation: generation))
                guard isCurrentRuntimeOperation(generation: generation, context: operationContext) else {
                    return
                }
            } catch is CancellationError {
                return
            } catch let error as PlaybackError {
                failures.append(ImportFailure(url: url, message: error.importFailureMessage))
            } catch {
                failures.append(ImportFailure(url: url, message: PlaybackError.failedToOpenFile(url).importFailureMessage))
            }
        }

        guard isCurrentRuntimeOperation(generation: generation, context: operationContext) else { return }

        var resumePosition: TimeInterval?
        var shouldAutoAlignAfterOpening = false
        if wasPlaying, !preparedLoads.isEmpty {
            resumePosition = currentTransportPosition()
        }

        if !preparedLoads.isEmpty {
            let appendedTrackIDs = preparedLoads.map(appendPreparedTrackLoad)
            finishTrackLoading(preferZero: !wasPlaying && transportStoppedAtTimelineStart)
            shuffleForBlindListeningIfNeeded(using: blindShuffle)
            shouldAutoAlignAfterOpening = settings?.alignTracksOnOpen == true
            if let resumePosition, !startAppendedTracksDuringPlayback(appendedTrackIDs, at: resumePosition) {
                return
            }
        }

        switch (failures.isEmpty, skippedFileNames.isEmpty) {
        case (false, false):
            playbackError = .importSummary(
                failures: failures,
                skippedFileNames: skippedFileNames,
                limit: Self.maximumTrackCount
            )
        case (false, true):
            playbackError = .importFailures(failures)
        case (true, false):
            playbackError = .trackLimitExceeded(limit: Self.maximumTrackCount, skippedFileNames: skippedFileNames)
        case (true, true):
            break
        }

        if shouldAutoAlignAfterOpening {
            autoAlignTracks()
        }
    }

    private static func timelineIdentityURL(for url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    @discardableResult
    private func startAppendedTracksDuringPlayback(_ trackIDs: [SessionTrack.ID], at resumePosition: TimeInterval) -> Bool {
        let restoredPosition = TransportMapping.clampedTransport(
            resumePosition,
            timelineStart: session.timelineStart,
            timelineEnd: session.timelineEnd
        )
        session.transportPosition = restoredPosition

        do {
            try ensureEngineRunning()
            if wrappingModeActive {
                // A wrapping session keeps a gapless pre-queue armed; appending
                // new players out of band would desync it, so rebuild the whole
                // schedule (a one-time import cost, not a per-wrap one).
                try rescheduleAndStart(from: restoredPosition)
            } else {
                try scheduleTracks(trackIDs, startingAt: restoredPosition, stoppingExistingSchedule: false)
                startScheduledPlayers(for: trackIDs)
            }
        } catch let error as PlaybackError {
            failImportPlaybackResume(with: error, at: restoredPosition)
            return false
        } catch {
            failImportPlaybackResume(with: .schedulingFailed, at: restoredPosition)
            return false
        }

        session.isPlaying = true
        playbackStartedFromTransport = session.transportPosition
        playbackStartedAt = CACurrentMediaTime()
        startTimer()
        applyAudibility()
        return true
    }

    private func failImportPlaybackResume(with error: PlaybackError, at restoredPosition: TimeInterval) {
        session.isPlaying = false
        session.transportPosition = restoredPosition
        playbackStartedAt = nil
        playbackStartedFromTransport = restoredPosition
        timer?.invalidate()
        playbackError = error
        applyAudibility()
    }

    private func restorePlaybackAfterTrackMutation(at resumePosition: TimeInterval) {
        let restoredPosition = TransportMapping.clampedTransport(
            resumePosition,
            timelineStart: session.timelineStart,
            timelineEnd: session.timelineEnd
        )
        session.transportPosition = restoredPosition

        do {
            if engineConfigured {
                try rescheduleAndStart(from: restoredPosition)
            }
            session.isPlaying = true
            playbackStartedFromTransport = session.transportPosition
            playbackStartedAt = CACurrentMediaTime()
            startTimer()
            applyAudibility()
        } catch let error as PlaybackError {
            failImportPlaybackResume(with: error, at: restoredPosition)
        } catch {
            failImportPlaybackResume(with: .schedulingFailed, at: restoredPosition)
        }
    }

    func loadSelectedLibraryTracks() async {
        do {
            let selection = try libraryTrackSelector.selectedTracks()
            await loadImportedFiles(
                selection.urls,
                additionalFailures: selection.failures,
                blindShuffle: { $0.shuffled() }
            )
        } catch let error as PlaybackError {
            playbackError = error
        } catch {
            playbackError = .librarySelectionFailed("Could not load the selected track from Music.")
        }
    }

    @discardableResult
    func loadStreamingTrack(
        from rawURLString: String,
        statusHandler: @escaping @Sendable (StreamingURLPromptStatus) async -> Void = { _ in }
    ) async -> Bool {
        let trimmed = rawURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sourceURL = URL(string: trimmed), sourceURL.scheme != nil else {
            await statusHandler(.failed("Enter a valid streaming URL."))
            return false
        }

        let generation = runtimeGeneration
        let operationContext = runtimeContext
        guard isCurrentRuntimeOperation(generation: generation, context: operationContext) else { return false }

        let loadID = UUID()
        var loadDirectory: URL?

        do {
            try Task.checkCancellation()
            await statusHandler(.preparingDownloader)
            guard isCurrentRuntimeOperation(generation: generation, context: operationContext) else {
                return false
            }
            let downloaderURL = try await ytdlpManager.executableURL()
            try Task.checkCancellation()
            guard isCurrentRuntimeOperation(generation: generation, context: operationContext) else {
                return false
            }

            let match = try await streamingTrackResolver.resolveYouTubeMatch(
                for: sourceURL,
                using: downloaderURL,
                statusHandler: statusHandler
            )
            let youtubeURL = match.url
            try Task.checkCancellation()
            guard isCurrentRuntimeOperation(generation: generation, context: operationContext) else {
                return false
            }

            try streamingDownloadCache.prepare()
            let currentLoadDirectory = try streamingDownloadCache.createLoadDirectory(id: loadID)
            loadDirectory = currentLoadDirectory

            await statusHandler(.downloading(progress: nil))
            guard isCurrentRuntimeOperation(generation: generation, context: operationContext) else {
                return false
            }
            let downloadedURL = try await downloadStreamingAudio(
                from: youtubeURL,
                into: currentLoadDirectory,
                filenameBase: match.downloadFilenameBase,
                using: downloaderURL
            )
            try Task.checkCancellation()
            guard isCurrentRuntimeOperation(generation: generation, context: operationContext) else {
                return false
            }

            await statusHandler(.openingAudio)
            guard isCurrentRuntimeOperation(generation: generation, context: operationContext) else {
                return false
            }
            let existingTrackIDs = Set(session.tracks.map(\.id))
            await loadImportedFiles([downloadedURL])
            guard isCurrentRuntimeOperation(generation: generation, context: operationContext) else {
                return false
            }
            guard let importedTrack = session.tracks.first(where: {
                !existingTrackIDs.contains($0.id)
                    && Self.timelineIdentityURL(for: $0.loadedTrack.url) == Self.timelineIdentityURL(for: downloadedURL)
            }) else {
                throw StreamingTrackImportError.openImportFailed
            }
            streamingCacheFilesByTrackID[importedTrack.id] = downloadedURL
            return true
        } catch is CancellationError {
            if generation == runtimeGeneration, let loadDirectory {
                try? streamingDownloadCache.deleteOwnedItem(at: loadDirectory)
            }
            return false
        } catch {
            if generation == runtimeGeneration, let loadDirectory {
                try? streamingDownloadCache.deleteOwnedItem(at: loadDirectory)
            }
            NSLog("Streaming track import failed: \(error)")
            await statusHandler(.failed(StreamingTrackImportError.promptMessage(for: error)))
            return false
        }
    }

    func setPlaybackError(_ error: PlaybackError) {
        playbackError = error
    }

    func clearPlaybackError() {
        playbackError = nil
    }

    private func prepareTrackLoad(
        from url: URL,
        generation: UInt64? = nil
    ) async throws -> PreparedTrackLoad {
        let metadata = try await loader.loadTrackMetadata(from: url)
        if let generation {
            guard generation == runtimeGeneration, pendingRuntimeContext == nil else {
                throw CancellationError()
            }
        }
        let file = try loader.makeAudioFile(from: url)
        if let generation {
            guard generation == runtimeGeneration, pendingRuntimeContext == nil else {
                throw CancellationError()
            }
        }
        return PreparedTrackLoad(metadata: metadata, file: file)
    }

    private static func defaultStreamingDownloadCacheRoot(fileManager: FileManager = .default) -> URL {
        let cachesRoot = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let bundleID = Bundle.main.bundleIdentifier ?? "com.nigelwarren.Takes"
        return cachesRoot
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("StreamingDownloads", isDirectory: true)
    }

    private func prepareStreamingDownloadCache() {
        do {
            try streamingDownloadCache.prepare()
        } catch {
            playbackError = .librarySelectionFailed("Could not prepare the streaming download cache.")
        }
    }

    private func downloadStreamingAudio(
        from youtubeURL: URL,
        into directory: URL,
        filenameBase: String?,
        using downloaderURL: URL
    ) async throws -> URL {
        let downloader = YTDLPDownloader(binaryURL: downloaderURL)
        return try await downloader.download(youtubeURL, into: directory, filenameBase: filenameBase)
    }

    @discardableResult
    private func appendPreparedTrackLoad(_ preparedLoad: PreparedTrackLoad) -> SessionTrack.ID {
        let sessionTrack = SessionTrack(loadedTrack: preparedLoad.metadata)
        session.tracks.append(sessionTrack)
        configureEngine()
        attachRuntimeTrack(for: sessionTrack.id, file: preparedLoad.file)
        if session.activeTrackID == nil {
            session.activeTrackID = sessionTrack.id
        }
        return sessionTrack.id
    }

    private func finishTrackLoading(preferZero: Bool = true) {
        playbackError = nil
        recalculateSessionDuration(preferZero: preferZero)
        applyAudibility()
    }

    func play() {
        guard session.isPlayable else { return }
        playbackError = nil
        // Parked at the end (Repeat Off stops there): start over from the top of
        // the track/selection rather than replaying nothing.
        if session.transportPosition >= session.playbackEnd {
            session.transportPosition = session.playbackStart
        }
        do {
            try ensureEngineRunning()
            try rescheduleAndStart(from: session.transportPosition)
            session.isPlaying = true
            transportStoppedAtTimelineStart = false
            playbackStartedFromTransport = session.transportPosition
            playbackStartedAt = CACurrentMediaTime()
            startTimer()
            applyAudibility()
            animateScrollToPlayheadIfNeeded()
        } catch let error as PlaybackError {
            playbackError = error
        } catch {
            playbackError = .engineStartFailed
        }
    }

    func pause() {
        guard session.isPlaying else { return }
        session.transportPosition = currentTransportPosition()
        for runtime in runtimeTracksInSessionOrder() {
            runtime.player.pause()
        }
        session.isPlaying = false
        transportStoppedAtTimelineStart = false
        playbackStartedAt = nil
        playbackStartedFromTransport = session.transportPosition
        // Pausing the nodes leaves their scheduled queue in place, but the next
        // resume goes through `play()` (a full reschedule), so any pre-queued
        // iteration is discarded — forget it now.
        isLoopPreQueued = false
        timer?.invalidate()
        pauseEngine()
    }

    func stop() {
        stopScrollAnimation()
        for runtime in runtimeTracksInSessionOrder() {
            runtime.player.stop()
        }
        session.isPlaying = false
        session.transportPosition = session.timelineStart
        transportStoppedAtTimelineStart = true
        playbackStartedAt = nil
        playbackStartedFromTransport = session.transportPosition
        isLoopPreQueued = false
        timer?.invalidate()
        applyAudibility()
        pauseEngine()
    }

    /// Stop the engine's render thread while no transport is running so an
    /// idle Takes costs ~0% CPU. Every resume path goes through `play()`,
    /// which calls `ensureEngineRunning()` and reschedules players from
    /// scratch, so nothing depends on the engine staying hot while paused.
    private func pauseEngine() {
        guard engine.isRunning else { return }
        engine.pause()
    }

    func seek(to seconds: TimeInterval) {
        guard session.isPlayable else { return }
        stopScrollAnimation()
        // While a loop is active, keep the playhead inside it.
        let clamped = TransportMapping.clampedTransport(
            seconds,
            timelineStart: session.playbackStart,
            timelineEnd: session.playbackEnd
        )
        session.transportPosition = clamped
        transportStoppedAtTimelineStart = false

        guard session.isPlaying else { return }
        do {
            try rescheduleAndStart(from: clamped)
            playbackStartedFromTransport = clamped
            playbackStartedAt = CACurrentMediaTime()
            applyAudibility()
        } catch let error as PlaybackError {
            playbackError = error
        } catch {
            playbackError = .schedulingFailed
        }
    }

    /// Switch Track (and Switch & Repeat's wrap): the next lane in displayed
    /// order that isn't rejected or missing (`ComparisonSession.switchTarget`).
    func selectNextTrack() {
        guard let target = session.switchTarget(forward: true) else { return }
        session.activeTrackID = target
        applyAudibility()
    }

    func selectPreviousTrack() {
        guard let target = session.switchTarget(forward: false) else { return }
        session.activeTrackID = target
        applyAudibility()
    }

    /// Apply the versions' rejection flags to the loaded lanes in place, so a
    /// rejection edit re-renders only the affected lane and strip. Nothing is
    /// rescheduled, and the active lane stays active and audible. The gapless
    /// pre-queue needs no re-arming: it queues every player, and the wrap
    /// picks the switch target (`selectNextTrack`) when it happens.
    func setRejectedTracks(_ rejected: Set<SessionTrack.ID>, movedFiles: [SessionTrack.ID: URL] = [:]) {
        var tracks = session.tracks
        for index in tracks.indices {
            let isRejected = rejected.contains(tracks[index].id)
            if tracks[index].loadedTrack.isRejected != isRejected { tracks[index].loadedTrack.isRejected = isRejected }
            if let url = movedFiles[tracks[index].id] { tracks[index].loadedTrack.url = url }
        }
        guard tracks != session.tracks else { return }
        session.tracks = tracks
    }

    func selectActiveTrack(_ trackID: SessionTrack.ID) {
        guard session.tracks.contains(where: { $0.id == trackID }) else { return }
        session.activeTrackID = trackID
        applyAudibility()
    }

    func canSelectTrackForHotkey(_ hotkey: Int) -> Bool {
        guard let trackIndex = trackIndex(forHotkey: hotkey) else { return false }
        return session.tracks.indices.contains(trackIndex)
    }

    func selectTrackForHotkey(_ hotkey: Int) {
        guard let trackIndex = trackIndex(forHotkey: hotkey) else { return }
        guard session.tracks.indices.contains(trackIndex) else { return }

        session.activeTrackID = session.tracks[trackIndex].id
        applyAudibility()
    }

    func reorderTrack(_ trackID: SessionTrack.ID, before destinationTrackID: SessionTrack.ID?) {
        var order = session.tracks.map(\.id)
        guard let sourceIndex = order.firstIndex(of: trackID), destinationTrackID != trackID else { return }
        order.remove(at: sourceIndex)
        let destinationIndex: Int
        if let destinationTrackID {
            guard let targetIndex = order.firstIndex(of: destinationTrackID) else { return }
            destinationIndex = targetIndex
        } else {
            destinationIndex = order.endIndex
        }
        order.insert(trackID, at: destinationIndex)
        reorderTracks(order)
    }

    func reorderTracks(_ order: [SessionTrack.ID]) {
        let tracks = Dictionary(uniqueKeysWithValues: session.tracks.map { ($0.id, $0) })
        guard order.count == tracks.count, Set(order) == Set(tracks.keys) else { return }
        session.tracks = order.compactMap { tracks[$0] }
        applyAudibility()
    }

    func replaceTrack(_ trackID: SessionTrack.ID, with url: URL) async {
        guard session.tracks.contains(where: { $0.id == trackID }) else { return }

        let generation = runtimeGeneration
        let operationContext = runtimeContext
        guard isCurrentRuntimeOperation(generation: generation, context: operationContext) else { return }

        do {
            let preparedLoad = try await prepareTrackLoad(from: url, generation: generation)
            guard isCurrentRuntimeOperation(generation: generation, context: operationContext) else { return }
            guard let index = session.tracks.firstIndex(where: { $0.id == trackID }) else { return }
            let wasPlaying = session.isPlaying
            let resumePosition = wasPlaying ? currentTransportPosition() : nil

            session.tracks[index].loadedTrack = preparedLoad.metadata
            configureEngine()
            attachRuntimeTrack(for: trackID, file: preparedLoad.file)
            finishTrackLoading(preferZero: !wasPlaying && transportStoppedAtTimelineStart)

            guard wasPlaying, let resumePosition else { return }
            restorePlaybackAfterTrackMutation(at: resumePosition)
        } catch is CancellationError {
            return
        } catch let error as PlaybackError {
            playbackError = error
        } catch {
            playbackError = .failedToOpenFile(url)
        }
    }

    func removeTrack(
        _ trackID: SessionTrack.ID,
        replacingActiveWith replacement: (id: SessionTrack.ID, position: TimeInterval?)? = nil
    ) {
        guard let removedIndex = session.tracks.firstIndex(where: { $0.id == trackID }) else { return }

        let wasActive = session.activeTrackID == trackID
        let activeReplacement = wasActive ? replacement : nil
        let savedLoop = session.loopRegion
        let savedRepeatMode = session.repeatMode
        let wasWrapping = wrappingModeActive
        invalidatePendingRuntimeWork()
        stopScrollAnimation()
        if activeReplacement != nil { pause() }
        let wasPlaying = session.isPlaying
        let resumePosition = wasPlaying ? currentTransportPosition() : nil

        session.tracks.remove(at: removedIndex)
        detachRuntimeTrack(for: trackID)
        deleteStreamingCacheFile(for: trackID)

        if let activeReplacement {
            session.activeTrackID = activeReplacement.id
        } else if wasActive {
            if session.tracks.indices.contains(removedIndex) {
                session.activeTrackID = session.tracks[removedIndex].id
            } else {
                session.activeTrackID = session.tracks.last?.id
            }
        }

        recalculateSessionDuration()

        if let activeReplacement {
            let position = activeReplacement.position ?? session.timelineStart
            session.transportPosition = position
            transportStoppedAtTimelineStart = position == session.timelineStart
            if let savedLoop,
               savedLoop.start >= session.timelineStart, savedLoop.end <= session.timelineEnd,
               position >= savedLoop.start, position < savedLoop.end {
                session.loopRegion = savedLoop
            } else {
                session.loopRegion = nil
            }
            session.repeatMode = savedRepeatMode
            playingReadoutText = position.formattedSignedTimestamp
        }

        if wasPlaying, let resumePosition {
            let restoredPosition = TransportMapping.clampedTransport(
                resumePosition,
                timelineStart: session.timelineStart,
                timelineEnd: session.timelineEnd
            )
            guard session.isPlayable, restoredPosition < session.playbackEnd else {
                stopAtEnd()
                return
            }
            session.isPlaying = true
            session.transportPosition = restoredPosition
            // Removing a track can shrink the timeline (and so the wrap point)
            // and detaches its player; a wrapping session's pre-queue was padded
            // to the old bounds, so rebuild it against the new range.
            if engineConfigured, wasWrapping || wrappingModeActive {
                do {
                    try rescheduleAndStart(from: restoredPosition)
                } catch let error as PlaybackError {
                    failImportPlaybackResume(with: error, at: restoredPosition)
                    return
                } catch {
                    failImportPlaybackResume(with: .schedulingFailed, at: restoredPosition)
                    return
                }
            }
            playbackStartedFromTransport = restoredPosition
            playbackStartedAt = CACurrentMediaTime()
            startTimer()
            applyAudibility()
        } else {
            applyAudibility()
        }
    }

    func clearTracks() {
        invalidatePendingRuntimeWork()
        runtimeContext = nil
        guard !session.tracks.isEmpty else { return }

        stopScrollAnimation()
        teardownRuntimeTracks()
        deleteAllStreamingCacheFiles()
        session.tracks.removeAll()
        session.activeTrackID = nil
        session.isBlindListeningModeEnabled = false
        clearLoop()
        session.isPlaying = false
        transportStoppedAtTimelineStart = true
        playbackStartedAt = nil
        playbackStartedFromTransport = 0
        isLoopPreQueued = false
        timer?.invalidate()
        recalculateSessionDuration()
        applyAudibility()
    }

    func cleanupStreamingDownloads() {
        deleteAllStreamingCacheFiles()
        try? streamingDownloadCache.deleteLaunchDirectory()
    }

    private func deleteStreamingCacheFile(for trackID: SessionTrack.ID) {
        guard let cacheFileURL = streamingCacheFilesByTrackID.removeValue(forKey: trackID) else { return }
        try? streamingDownloadCache.deleteOwnedItem(at: cacheFileURL)
        let parentDirectory = cacheFileURL.deletingLastPathComponent()
        try? streamingDownloadCache.deleteOwnedItem(at: parentDirectory)
    }

    private func deleteAllStreamingCacheFiles() {
        let trackIDs = Array(streamingCacheFilesByTrackID.keys)
        for trackID in trackIDs {
            deleteStreamingCacheFile(for: trackID)
        }
    }

    func setGain(_ trackID: SessionTrack.ID, db: Float) {
        guard let index = session.tracks.firstIndex(where: { $0.id == trackID }) else { return }
        session.tracks[index].loadedTrack.gainDB = db
        applyAudibility()
    }

    func nudgeActiveTrackOffset(direction: Int, largeStep: Bool) {
        guard let activeTrack = session.activeTrack else { return }

        let offsetConfiguration = settings?.offsetConfiguration ?? NumericControlConfiguration.offset
        let currentOffsetMs = Int((activeTrack.loadedTrack.offsetSeconds * 1000).rounded())
        let nudgedOffsetMs = offsetConfiguration.steppedValue(
            from: currentOffsetMs,
            direction: direction,
            largeStep: largeStep
        )
        setOffset(activeTrack.id, seconds: Double(nudgedOffsetMs) / 1000)
    }

    func setOffset(_ trackID: SessionTrack.ID, seconds: TimeInterval) {
        setOffsets([trackID: seconds])
    }

    /// Set several track offsets as a single edit: the timeline is
    /// recalculated and — when playing — the players rescheduled once, not
    /// once per track. Unchanged or unknown track IDs are ignored.
    func setOffsets(_ offsetsByTrackID: [SessionTrack.ID: TimeInterval]) {
        let resumePosition = session.isPlaying ? currentTransportPosition() : session.transportPosition

        var changed = false
        for (trackID, seconds) in offsetsByTrackID {
            guard let index = session.tracks.firstIndex(where: { $0.id == trackID }),
                  session.tracks[index].loadedTrack.offsetSeconds != seconds else { continue }
            session.tracks[index].loadedTrack.offsetSeconds = seconds
            changed = true
        }
        guard changed else { return }

        recalculateSessionDuration()

        guard session.isPlaying else { return }
        do {
            try rescheduleAndStart(from: resumePosition)
            playbackStartedFromTransport = session.transportPosition
            playbackStartedAt = CACurrentMediaTime()
            applyAudibility()
        } catch let error as PlaybackError {
            playbackError = error
        } catch {
            playbackError = .schedulingFailed
        }
    }

    // MARK: - Auto-align

    /// Compute and apply offsets that align every other track's audio with the
    /// active track (which stays put), correlating around the current playhead.
    /// Runs in the background; `isAligning` is true until results land (an
    /// indeterminate spinner). Tracks with no confident match keep their offsets
    /// and surface the tempo-analysis offer.
    func autoAlignTracks() {
        guard !isAligning, session.hasMultipleTracks, let anchor = session.activeTrack,
              !anchor.loadedTrack.isMissing else { return }
        // Missing versions have no audio to align.
        let others = session.tracks.filter { $0.id != anchor.id && !$0.loadedTrack.isMissing }
        guard !others.isEmpty else { return }

        let generation = runtimeGeneration
        let operationContext = runtimeContext
        guard isCurrentRuntimeOperation(generation: generation, context: operationContext) else { return }

        let anchorTrack = anchor.loadedTrack
        let playheadFileTime = min(
            max(currentTransportPosition() - anchorTrack.offsetSeconds, 0),
            anchorTrack.duration
        )
        let request = TrackAligner.Request(
            anchor: TrackAligner.Source(
                id: anchor.id,
                url: anchorTrack.url,
                displayName: anchorTrack.displayName,
                currentOffsetSeconds: anchorTrack.offsetSeconds
            ),
            anchorPlayheadFileTime: playheadFileTime,
            others: others.map { track in
                TrackAligner.Source(
                    id: track.id,
                    url: track.loadedTrack.url,
                    displayName: track.loadedTrack.displayName,
                    currentOffsetSeconds: track.loadedTrack.offsetSeconds
                )
            }
        )

        isAligning = true
        // A fresh run supersedes any lingering flash from the last one.
        alignmentOutcome = nil
        alignmentOutcomeClearTask?.cancel()
        // `align` is nonisolated async, so it hops off the main actor on its
        // own; the task only returns here to publish the results.
        alignmentTask = Task { [weak self] in
            let results = await TrackAligner.align(request)
            guard !Task.isCancelled else { return }
            self?.finishAlignment(
                results,
                generation: generation,
                context: operationContext
            )
        }
    }

    private func finishAlignment(
        _ results: [TrackAligner.Result],
        generation: UInt64,
        context: PlaylistRuntimeContext?
    ) {
        guard isCurrentRuntimeOperation(generation: generation, context: context) else { return }
        alignmentTask = nil
        isAligning = false

        let resultsByTrackID = Dictionary(
            results.map { ($0.trackID, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var updates: [SessionTrack.ID: TimeInterval] = [:]
        var unalignedTrackIDs: [SessionTrack.ID] = []
        var unalignedTrackNames: [String] = []
        // Walk the session's current tracks so removed ones are skipped and
        // the alert lists names in track order.
        for track in session.tracks {
            guard let result = resultsByTrackID[track.id] else { continue }
            if let newOffset = result.newOffsetSeconds {
                updates[track.id] = newOffset
            } else {
                unalignedTrackIDs.append(track.id)
                unalignedTrackNames.append(result.displayName)
            }
        }

        setOffsets(updates)
        if !unalignedTrackIDs.isEmpty {
            // Rather than alerting outright, offer the slower tempo analysis via
            // a warning control: the tracks may be the same material at a
            // different speed. Flash red for consistent failure feedback.
            tempoAnalysisOffer = TempoAnalysisOffer(
                trackIDs: unalignedTrackIDs,
                trackNames: unalignedTrackNames
            )
            flashOutcome(.failure)
        } else {
            flashOutcome(.success)
        }
    }

    /// Dismiss the tempo-analysis offer (e.g. when the popover is closed without
    /// acting on it).
    func dismissAlignmentAttention() {
        tempoAnalysisOffer = nil
    }

    /// Briefly flash the Auto-Align button green (success) or red (failure),
    /// clearing the flash after a couple seconds.
    private func flashOutcome(_ outcome: AlignmentOutcome) {
        alignmentOutcome = outcome
        alignmentOutcomeClearTask?.cancel()
        alignmentOutcomeClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.alignmentOutcome = nil
        }
    }

    /// Run the slow tempo-search pass on the tracks the quick pass couldn't
    /// align (user-confirmed from the offer alert). Progress is published via
    /// `alignmentProgress` for the toolbar button's progress circle.
    func startTempoAnalysis() {
        guard let offer = tempoAnalysisOffer else { return }
        tempoAnalysisOffer = nil

        guard !isAligning, let anchor = session.activeTrack, !anchor.loadedTrack.isMissing else { return }
        let generation = runtimeGeneration
        let operationContext = runtimeContext
        guard isCurrentRuntimeOperation(generation: generation, context: operationContext) else { return }
        let targets = session.tracks.filter {
            offer.trackIDs.contains($0.id) && $0.id != anchor.id && !$0.loadedTrack.isMissing
        }
        guard !targets.isEmpty else { return }

        let anchorTrack = anchor.loadedTrack
        let playheadFileTime = min(
            max(currentTransportPosition() - anchorTrack.offsetSeconds, 0),
            anchorTrack.duration
        )
        let request = TrackAligner.Request(
            anchor: TrackAligner.Source(
                id: anchor.id,
                url: anchorTrack.url,
                displayName: anchorTrack.displayName,
                currentOffsetSeconds: anchorTrack.offsetSeconds
            ),
            anchorPlayheadFileTime: playheadFileTime,
            others: targets.map { track in
                TrackAligner.Source(
                    id: track.id,
                    url: track.loadedTrack.url,
                    displayName: track.loadedTrack.displayName,
                    currentOffsetSeconds: track.loadedTrack.offsetSeconds
                )
            }
        )

        isAligning = true
        alignmentProgress = 0
        alignmentOutcome = nil
        alignmentOutcomeClearTask?.cancel()
        let publishProgress = makeProgressPublisher(
            generation: generation,
            context: operationContext
        )
        tempoAnalysisTask = Task { [weak self] in
            let results = await TrackAligner.alignTempo(request, onProgress: publishProgress)
            guard !Task.isCancelled else { return }
            self?.finishTempoAnalysis(
                results,
                generation: generation,
                context: operationContext
            )
        }
    }

    /// A background-thread-safe sink that drives `alignmentProgress`, kept
    /// monotonic since align callbacks can hop over independently.
    private func makeProgressPublisher(
        generation: UInt64,
        context: PlaylistRuntimeContext?
    ) -> @Sendable (Double) -> Void {
        { [weak self] progress in
            guard let self else { return }
            Task { @MainActor in
                guard self.isCurrentRuntimeOperation(generation: generation, context: context) else { return }
                self.alignmentProgress = max(self.alignmentProgress ?? 0, progress)
            }
        }
    }

    private func finishTempoAnalysis(
        _ results: [TrackAligner.TempoResult],
        generation: UInt64,
        context: PlaylistRuntimeContext?
    ) {
        guard isCurrentRuntimeOperation(generation: generation, context: context) else { return }
        tempoAnalysisTask = nil
        isAligning = false
        alignmentProgress = nil

        let resultsByTrackID = Dictionary(
            results.map { ($0.trackID, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var updates: [SessionTrack.ID: TimeInterval] = [:]
        var hasFailure = false
        for track in session.tracks {
            guard let result = resultsByTrackID[track.id] else { continue }
            guard let newOffset = result.newOffsetSeconds else {
                hasFailure = true
                continue
            }
            updates[track.id] = newOffset
        }

        setOffsets(updates)
        // Success or failure, the button pulse is the only feedback the user
        // needs — no lingering popover or badge.
        flashOutcome(hasFailure ? .failure : .success)
    }

    func skip(by delta: TimeInterval) {
        seek(to: currentTransportPosition() + delta)
    }

    // MARK: - Blind listening

    func setBlindListeningMode(_ isEnabled: Bool) {
        setBlindListeningMode(isEnabled) { tracks in
            tracks.shuffled()
        }
    }

    func toggleBlindListeningMode() {
        setBlindListeningMode(!session.isBlindListeningModeEnabled)
    }

    func setBlindListeningMode(
        _ isEnabled: Bool,
        shuffle: ([SessionTrack]) -> [SessionTrack]
    ) {
        guard session.isBlindListeningModeEnabled != isEnabled else { return }

        session.isBlindListeningModeEnabled = isEnabled
        if isEnabled {
            session.tracks = Self.blindListeningOrder(
                currentTracks: session.tracks,
                shuffledTracks: shuffle(session.tracks)
            )
            session.activeTrackID = session.tracks.first?.id
        }
        applyAudibility()
    }

    private func shuffleForBlindListeningIfNeeded(using shuffle: ([SessionTrack]) -> [SessionTrack]) {
        guard session.isBlindListeningModeEnabled else { return }
        session.tracks = Self.blindListeningOrder(
            currentTracks: session.tracks,
            shuffledTracks: shuffle(session.tracks)
        )
        session.activeTrackID = session.tracks.first?.id
    }

    nonisolated static func blindListeningOrder(
        currentTracks: [SessionTrack],
        shuffledTracks: [SessionTrack]
    ) -> [SessionTrack] {
        guard currentTracks.count > 1 else { return currentTracks }

        let currentIDs = currentTracks.map(\.id)
        let shuffledIDs = shuffledTracks.map(\.id)
        guard Set(currentIDs) == Set(shuffledIDs), shuffledIDs.count == currentIDs.count else {
            return currentTracks
        }

        if shuffledIDs != currentIDs {
            return shuffledTracks
        }

        var rotated = currentTracks
        let first = rotated.removeFirst()
        rotated.append(first)
        return rotated
    }

    // MARK: - Repeat & loop

    func setRepeatMode(_ mode: RepeatMode) {
        guard session.repeatMode != mode else { return }
        let wasWrapping = wrappingModeActive
        session.repeatMode = mode

        // When playing, a change that flips whether the range wraps (e.g. Off ↔
        // One) must add or drop the gapless pre-queue; a full reschedule from the
        // live transport does both. One ↔ Switch keeps the same schedule (the
        // wrap just flips which track is audible), so no reschedule is needed.
        guard session.isPlaying, engineConfigured, wasWrapping != wrappingModeActive else { return }

        let resumePosition = TransportMapping.clampedTransport(
            currentTransportPosition(),
            timelineStart: session.timelineStart,
            timelineEnd: session.timelineEnd
        )
        session.transportPosition = resumePosition
        do {
            try rescheduleAndStart(from: resumePosition)
            playbackStartedFromTransport = resumePosition
            playbackStartedAt = CACurrentMediaTime()
            applyAudibility()
        } catch let error as PlaybackError {
            failImportPlaybackResume(with: error, at: resumePosition)
        } catch {
            failImportPlaybackResume(with: .schedulingFailed, at: resumePosition)
        }
    }

    func cycleRepeatMode() {
        setRepeatMode(session.repeatMode.next)
    }

    /// Activate a loop: force Switch & Repeat so the loop is heard across tracks.
    /// A loop starts from its beginning unless the current playhead already sits
    /// inside it. Replacing an active loop while playing preserves playback when
    /// the new loop still contains the live transport.
    func beginLoop(_ region: LoopRegion) {
        let transport = session.isPlaying ? currentTransportPosition() : session.transportPosition
        session.loopRegion = region
        session.repeatMode = .switchAndRepeat

        guard transport >= region.start, transport < region.end else {
            seek(to: region.start)
            return
        }

        guard session.isPlaying else {
            session.transportPosition = transport
            return
        }

        // Rebind the gapless schedule to the new loop boundary from the live
        // playhead (which the new loop still contains). `seek` reschedules and
        // re-arms the pre-queue against the new range.
        seek(to: transport)
    }

    /// Update one edge of the active loop while dragging a resize handle.
    func resizeLoop(start: TimeInterval? = nil, end: TimeInterval? = nil) {
        guard let current = session.loopRegion else { return }
        guard let region = LoopRegion.normalized(
            start: start ?? current.start,
            end: end ?? current.end,
            timelineStart: session.timelineStart,
            timelineEnd: session.timelineEnd
        ) else { return }

        guard region != current else { return }

        let transport = session.isPlaying ? currentTransportPosition() : session.transportPosition
        session.loopRegion = region
        // The new bounds change where playback wraps, so the padded pre-queue
        // must be rebuilt; `seek` clamps into the new loop, reschedules and
        // re-arms it. (A per-drag reschedule is a transient user-action cost,
        // not the per-wrap gap this work removes.)
        seek(to: transport)
    }

    /// Clear the loop and turn repeat off.
    func deselectLoop() {
        guard session.loopRegion != nil else { return }
        let wasPlaying = session.isPlaying
        let resumePosition = wasPlaying ? currentTransportPosition() : nil
        clearLoop()
        guard wasPlaying, let resumePosition else { return }

        // The range is no longer wrapping (Repeat Off): rebuild the schedule so
        // playback flows past the old loop end and the pre-queue is torn down.
        let restoredPosition = TransportMapping.clampedTransport(
            resumePosition,
            timelineStart: session.timelineStart,
            timelineEnd: session.timelineEnd
        )
        session.transportPosition = restoredPosition
        do {
            try rescheduleAndStart(from: restoredPosition)
            playbackStartedFromTransport = restoredPosition
            playbackStartedAt = CACurrentMediaTime()
            applyAudibility()
        } catch let error as PlaybackError {
            failImportPlaybackResume(with: error, at: restoredPosition)
        } catch {
            failImportPlaybackResume(with: .schedulingFailed, at: restoredPosition)
        }
    }

    /// Drop the loop and turn repeat off, without touching the transport. Used by
    /// `deselectLoop` and when the timeline no longer holds the loop.
    private func clearLoop() {
        guard session.loopRegion != nil else { return }
        session.loopRegion = nil
        session.repeatMode = .off
    }

    // MARK: - Timeline zoom

    /// Whether the content is long enough to zoom into at all.
    var canZoomTimeline: Bool {
        session.duration > TimelineViewport.minimumVisibleSpan
    }

    /// Set the visible span directly (slider), anchored to the playhead (D3).
    func zoomVisibleSpan(to span: TimeInterval) {
        applyRezoom(span: span, cursorFraction: nil)
    }

    /// The bottom bar's zoom slider position (A2 §7): `TimelineViewport`'s
    /// log mapping of the visible span, 0 at fit and 1 at maximum zoom. It is
    /// derived from the same visible window ⌘+/⌘−, Zoom to Selection and pinch
    /// change, so the slider follows them.
    var zoomSliderValue: Double {
        TimelineViewport.sliderValue(visibleSpan: max(visibleSpan, 0.001), contentSpan: session.duration)
    }

    /// Move the zoom slider: the visible span for that position, anchored to
    /// the playhead like every other zoom step.
    func setZoomSliderValue(_ value: Double) {
        zoomVisibleSpan(to: TimelineViewport.visibleSpan(sliderValue: value, contentSpan: session.duration))
    }

    /// Step the zoom by one −/+ increment, anchored to the playhead (D4).
    func stepZoom(zoomingIn: Bool) {
        let span = TimelineViewport.steppedVisibleSpan(
            visibleSpan: max(visibleSpan, TimelineViewport.minimumVisibleSpan),
            zoomingIn: zoomingIn
        )
        applyRezoom(span: span, cursorFraction: nil)
    }

    /// Zoom all the way out so the complete timeline is visible.
    func zoomToFit() {
        let span = session.timelineEnd - session.timelineStart
        guard span > 0 else { return }
        setVisibleWindow(start: session.timelineStart, span: span)
    }

    /// Zoom the timeline to the current waveform loop selection.
    func zoomToSelection() {
        guard let loop = session.loopRegion else { return }
        let selectionSpan = loop.end - loop.start
        let selectionVisibleSpan = max(selectionSpan, TimelineViewport.minimumVisibleSpan)
        let selectionCenter = loop.start + selectionSpan / 2
        let viewport = TimelineViewport.clampedWindow(
            visibleStart: selectionCenter - selectionVisibleSpan / 2,
            visibleSpan: selectionVisibleSpan,
            contentStart: session.timelineStart,
            contentEnd: session.timelineEnd
        )
        setVisibleWindow(start: viewport.start, span: viewport.span)
    }

    /// Pinch-to-zoom, anchored to the cursor (D5). `magnification` is the
    /// trackpad delta; `fraction` is the cursor's `0...1` position across the
    /// timeline.
    func magnifyTimeline(by magnification: Double, atFraction fraction: Double) {
        guard visibleSpan > 0 else { return }
        let span = TimelineViewport.magnifiedVisibleSpan(
            visibleSpan: visibleSpan,
            magnification: magnification
        )
        applyRezoom(span: span, cursorFraction: fraction)
    }

    /// Native horizontal scroll view offset → visible timeline start. The
    /// scroll view owns gesture physics, including elastic bounce at the edges.
    func scrollTimeline(toVisibleStart newVisibleStart: TimeInterval) {
        guard visibleSpan > 0 else { return }
        setVisibleWindow(start: newVisibleStart)
    }

    /// Suppress playback-driven viewport follow while the native timeline
    /// scroll view is still moving, including inertial momentum.
    func setTimelineScrollActive(_ isActive: Bool) {
        guard isTimelineScrollActive != isActive else { return }
        isTimelineScrollActive = isActive

        if isActive {
            stopScrollAnimation()
            return
        }

        publishSettledViewport()
        guard session.isPlaying else { return }
        followPlayheadIfZoomed(transport: currentTransportPosition())
    }

    private func applyRezoom(span: TimeInterval, cursorFraction: Double?) {
        guard session.timelineEnd > session.timelineStart else { return }
        let clampedVisibleSpan = max(visibleSpan, 0.001)

        let anchorTime: TimeInterval
        let anchorFraction: Double
        if let cursorFraction {
            anchorFraction = min(max(cursorFraction, 0), 1)
            anchorTime = visibleStart + anchorFraction * clampedVisibleSpan
        } else {
            let anchor = TimelineViewport.anchor(
                transport: currentTransportPosition(),
                visibleStart: visibleStart,
                visibleSpan: clampedVisibleSpan
            )
            anchorTime = anchor.time
            anchorFraction = anchor.fraction
        }

        let result = TimelineViewport.rezoom(
            newSpan: span,
            anchorTime: anchorTime,
            anchorFraction: anchorFraction,
            contentStart: session.timelineStart,
            contentEnd: session.timelineEnd
        )
        setVisibleWindow(start: result.start, span: result.span)
    }

    /// While playing and zoomed in, page the window forward when the playhead
    /// runs off the edge (D6). Between pages `visibleStart` is left untouched so
    /// the timeline holds still. Suppressed while the viewport is already
    /// moving, whether from a programmatic tween or native user/inertial scroll.
    private func followPlayheadIfZoomed(transport: TimeInterval) {
        guard scrollAnimation == nil, !isTimelineScrollActive else { return }

        let contentSpan = session.timelineEnd - session.timelineStart
        guard contentSpan > 0,
              !TimelineViewport.isFit(visibleSpan: visibleSpan, contentSpan: contentSpan)
        else { return }

        guard let newStart = TimelineViewport.pagedStart(
            transport: transport,
            visibleStart: visibleStart,
            visibleSpan: visibleSpan,
            contentStart: session.timelineStart,
            contentEnd: session.timelineEnd
        ) else { return }

        // Animate the page turn rather than snapping the window forward.
        startScrollAnimation(to: newStart, duration: Self.pageAnimationDuration)
    }

    /// On play, if the playhead sits outside the visible window, animate the
    /// scroll that brings it into view rather than jumping — the motion shows
    /// where the view shifted.
    private func animateScrollToPlayheadIfNeeded() {
        let contentSpan = session.timelineEnd - session.timelineStart
        guard contentSpan > 0,
              !isTimelineScrollActive,
              !TimelineViewport.isFit(visibleSpan: visibleSpan, contentSpan: contentSpan),
              let newStart = TimelineViewport.pagedStart(
                  transport: currentTransportPosition(),
                  visibleStart: visibleStart,
                  visibleSpan: visibleSpan,
                  contentStart: session.timelineStart,
                  contentEnd: session.timelineEnd
              )
        else { return }

        startScrollAnimation(to: newStart, duration: Self.scrollCatchUpDuration)
    }

    /// Start a tween of `visibleStart` to `newStart`. Returns `false` (and does
    /// nothing) if the window is already there.
    @discardableResult
    private func startScrollAnimation(to newStart: TimeInterval, duration: CFTimeInterval) -> Bool {
        let from = visibleStart
        guard abs(newStart - from) > 0.0001 else { return false }

        scrollAnimation = ScrollAnimation(
            from: from,
            to: newStart,
            startedAt: CACurrentMediaTime(),
            duration: duration
        )
        scrollAnimationTimer?.invalidate()
        scrollAnimationTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.advanceScrollAnimation()
            }
        }
        return true
    }

    private func advanceScrollAnimation() {
        guard let animation = scrollAnimation else {
            stopScrollAnimation()
            return
        }

        let progress = min(1, (CACurrentMediaTime() - animation.startedAt) / animation.duration)
        // easeOutCubic — decelerates into place.
        let eased = 1 - pow(1 - progress, 3)
        setVisibleWindow(start: animation.from + (animation.to - animation.from) * eased)

        if progress >= 1 {
            setVisibleWindow(start: animation.to)
            stopScrollAnimation()
        }
    }

    private func stopScrollAnimation() {
        scrollAnimationTimer?.invalidate()
        scrollAnimationTimer = nil
        scrollAnimation = nil
        publishSettledViewport()
    }

    nonisolated static func transportPositionAfterTimelineRecalculation(
        currentPosition: TimeInterval,
        timelineStart: TimeInterval,
        timelineEnd: TimeInterval,
        preferZero: Bool
    ) -> TimeInterval {
        if preferZero, timelineStart <= 0, timelineEnd >= 0 {
            return 0
        }

        return TransportMapping.clampedTransport(
            currentPosition,
            timelineStart: timelineStart,
            timelineEnd: timelineEnd
        )
    }

    nonisolated static func silenceChunkDurations(
        duration: TimeInterval,
        maximumChunkDuration: TimeInterval = maximumSilenceBufferDuration
    ) -> [TimeInterval] {
        guard duration > 0, maximumChunkDuration > 0 else { return [] }

        var chunks: [TimeInterval] = []
        var remaining = duration
        while remaining > 0 {
            let chunk = min(remaining, maximumChunkDuration)
            chunks.append(chunk)
            remaining -= chunk
        }
        return chunks
    }

    /// What playback should do when it reaches the end of the playable range.
    enum EndAction: Equatable {
        case stop
        case restart
        case switchThenRestart
    }

    /// Decide the end-of-range behaviour from the repeat mode. With a single track
    /// there is no next track, so Switch & Repeat degrades to a plain restart.
    nonisolated static func advanceAtEnd(mode: RepeatMode, canSwitch: Bool) -> EndAction {
        switch mode {
        case .off:
            return .stop
        case .one:
            return .restart
        case .switchAndRepeat:
            return canSwitch ? .switchThenRestart : .restart
        }
    }

    private func configureEngine() {
        guard !engineConfigured else { return }

        engineConfigured = true
        applyAudibility()
    }

    private func attachRuntimeTrack(for trackID: SessionTrack.ID, file: AVAudioFile) {
        detachRuntimeTrack(for: trackID)

        let player = AVAudioPlayerNode()
        let mixer = AVAudioMixerNode()

        engine.attach(player)
        engine.attach(mixer)
        engine.connect(player, to: mixer, format: nil)
        engine.connect(mixer, to: engine.mainMixerNode, format: nil)

        runtimeTracksByID[trackID] = RuntimeTrack(file: file, player: player, mixer: mixer)
        applyAudibility()
    }

    private func teardownRuntimeTracks() {
        let trackIDs = Array(runtimeTracksByID.keys)
        for trackID in trackIDs {
            detachRuntimeTrack(for: trackID)
        }
        isLoopPreQueued = false
    }

    private func detachRuntimeTrack(for trackID: SessionTrack.ID) {
        guard let runtime = runtimeTracksByID.removeValue(forKey: trackID) else { return }
        runtime.player.stop()
        engine.detach(runtime.player)
        engine.detach(runtime.mixer)
    }

    private func ensureEngineRunning() throws {
        configureEngine()
        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                throw PlaybackError.engineStartFailed
            }
        }
    }

    func handleAudioEngineConfigurationChange() {
        guard session.isPlaying else { return }

        let resumePosition = currentTransportPosition()
        session.transportPosition = resumePosition

        do {
            try ensureEngineRunning()
            try rescheduleAndStart(from: resumePosition)
            playbackStartedFromTransport = session.transportPosition
            playbackStartedAt = CACurrentMediaTime()
            applyAudibility()
        } catch let error as PlaybackError {
            failImportPlaybackResume(with: error, at: resumePosition)
        } catch {
            failImportPlaybackResume(with: .schedulingFailed, at: resumePosition)
        }
    }

    /// Whether reaching the end of the playable range should wrap (loop) rather
    /// than stop — i.e. Repeat One, Switch & Repeat, or any active loop region
    /// (which forces Switch & Repeat). This is exactly the set of states where a
    /// gapless pre-queue applies.
    private var wrappingModeActive: Bool {
        guard session.isPlayable else { return false }
        return Self.advanceAtEnd(mode: session.repeatMode, canSwitch: session.canSwitchPlayback) != .stop
    }

    /// Full (re)schedule from `pos` for a playing session: stops every player,
    /// schedules the current iteration, starts them, and — when the range wraps
    /// — arms the gapless loop pre-queue. The caller sets the schedule anchors.
    /// This is the single entry point every non-wrap playback (re)start goes
    /// through, so any invalidating edit re-establishes the pre-queue for free.
    private func rescheduleAndStart(from pos: TimeInterval) throws {
        try reschedulePlayers(startingAt: pos)
        startScheduledPlayers()
        establishLoopPreQueue()
    }

    private func reschedulePlayers(startingAt globalTime: TimeInterval) throws {
        let transport = TransportMapping.clampedTransport(
            globalTime,
            timelineStart: session.timelineStart,
            timelineEnd: session.timelineEnd
        )

        if wrappingModeActive {
            // Schedule the (possibly partial) current iteration padded to the
            // wrap point so every player advances by the same amount and the
            // pre-queued next iteration lines up exactly at the wrap.
            guard session.isPlayable else { throw PlaybackError.schedulingFailed }
            let windowEnd = session.playbackEnd
            for sessionTrack in session.tracks {
                guard let runtime = runtimeTracksByID[sessionTrack.id] else { continue }
                runtime.player.stop()
                scheduleLoopIteration(
                    sessionTrack.loadedTrack,
                    file: runtime.file,
                    on: runtime.player,
                    windowStart: transport,
                    windowEnd: windowEnd
                )
            }
        } else {
            try scheduleTracks(
                session.tracks.map(\.id),
                startingAt: transport,
                stoppingExistingSchedule: true
            )
        }

        // Stopping the players wiped any queued iteration; the caller re-arms it
        // through `establishLoopPreQueue` (via `rescheduleAndStart`).
        isLoopPreQueued = false
        session.transportPosition = transport
    }

    /// Arm the gapless pre-queue: append one full loop iteration behind the
    /// currently-scheduled content on every player, so the next wrap is seamless.
    /// A no-op (and disarm) when the range does not wrap.
    private func establishLoopPreQueue() {
        guard wrappingModeActive else {
            isLoopPreQueued = false
            return
        }
        enqueueNextLoopIteration()
        isLoopPreQueued = true
    }

    /// Schedule one full `[playbackStart, playbackEnd]` iteration behind the
    /// existing queue on every player, without stopping them. Reuses the same
    /// transport→file mapping as one-shot scheduling.
    private func enqueueNextLoopIteration() {
        let windowStart = session.playbackStart
        let windowEnd = session.playbackEnd
        guard windowEnd > windowStart else { return }
        for sessionTrack in session.tracks {
            guard let runtime = runtimeTracksByID[sessionTrack.id] else { continue }
            scheduleLoopIteration(
                sessionTrack.loadedTrack,
                file: runtime.file,
                on: runtime.player,
                windowStart: windowStart,
                windowEnd: windowEnd
            )
        }
    }

    private func startScheduledPlayers() {
        guard session.isPlayable else { return }
        startScheduledPlayers(for: session.tracks.map(\.id))
    }

    private func startScheduledPlayers(for trackIDs: [SessionTrack.ID]) {
        guard session.isPlayable else { return }
        for trackID in trackIDs {
            guard let runtime = runtimeTracksByID[trackID] else { continue }
            runtime.player.play()
        }
    }

    private func scheduleTracks(
        _ trackIDs: [SessionTrack.ID],
        startingAt globalTime: TimeInterval,
        stoppingExistingSchedule: Bool
    ) throws {
        guard session.isPlayable else {
            throw PlaybackError.schedulingFailed
        }

        for trackID in trackIDs {
            guard let sessionTrack = session.tracks.first(where: { $0.id == trackID }),
                  let runtime = runtimeTracksByID[trackID] else {
                continue
            }
            if stoppingExistingSchedule {
                runtime.player.stop()
            }
            scheduleTrack(
                sessionTrack.loadedTrack,
                file: runtime.file,
                on: runtime.player,
                atGlobalTime: globalTime
            )
        }
    }

    /// Schedule one full loop iteration for a track over `[windowStart,
    /// windowEnd]`, padded with silence so the player advances by exactly the
    /// window length — keeping every player phase-locked across seamless wraps.
    /// Appends behind whatever is already queued (`at: nil`); never stops the
    /// player. Uses the shared `TransportMapping.loopIterationSegment` mapping.
    private func scheduleLoopIteration(
        _ track: LoadedTrack,
        file: AVAudioFile,
        on player: AVAudioPlayerNode,
        windowStart: TimeInterval,
        windowEnd: TimeInterval
    ) {
        let segment = TransportMapping.loopIterationSegment(
            offsetSeconds: track.offsetSeconds,
            fileLength: file.length,
            sampleRate: track.sampleRate,
            windowStart: windowStart,
            windowEnd: windowEnd
        )
        if segment.leadingSilence > 0 {
            scheduleSilence(on: player, format: file.processingFormat, duration: segment.leadingSilence)
        }
        if segment.frameCount > 0 {
            player.scheduleSegment(
                file,
                startingFrame: segment.startFrame,
                frameCount: AVAudioFrameCount(segment.frameCount),
                at: nil
            )
        }
        if segment.trailingSilence > 0, segment.trailingSilence.isFinite {
            scheduleSilence(on: player, format: file.processingFormat, duration: segment.trailingSilence)
        }
    }

    private func recalculateSessionDuration(preferZero: Bool = false) {
        let previousContentSpan = session.timelineEnd - session.timelineStart

        guard let range = TransportMapping.timelineRange(tracks: session.tracks.map(\.loadedTrack)) else {
            session.timelineStart = 0
            session.timelineEnd = 0
            session.transportPosition = 0
            setVisibleWindow(start: 0, span: 0)
            clearLoop()
            return
        }

        session.timelineStart = range.lowerBound
        session.timelineEnd = range.upperBound

        // Keep the loop within the (possibly changed) timeline; drop it if it no
        // longer fits, restoring the prior repeat mode.
        if let loop = session.loopRegion {
            if let clamped = LoopRegion.normalized(
                start: loop.start,
                end: loop.end,
                timelineStart: session.timelineStart,
                timelineEnd: session.timelineEnd
            ) {
                session.loopRegion = clamped
            } else {
                clearLoop()
            }
        }
        let recalculationPosition = currentTransportPosition()
        session.transportPosition = Self.transportPositionAfterTimelineRecalculation(
            currentPosition: recalculationPosition,
            timelineStart: session.timelineStart,
            timelineEnd: session.timelineEnd,
            preferZero: preferZero || recalculationPosition == 0
        )

        let viewport = TimelineViewport.adjustedForContentChange(
            visibleStart: visibleStart,
            visibleSpan: visibleSpan,
            previousContentSpan: previousContentSpan,
            contentStart: session.timelineStart,
            contentEnd: session.timelineEnd
        )
        setVisibleWindow(start: viewport.start, span: viewport.span)

        playbackError = nil
    }

    /// One-shot schedule of a track from `globalTime` to the wrap cap (the loop
    /// end when looping, else the natural file end), leaving the player idle
    /// afterwards. Shares `TransportMapping.loopIterationSegment` with the
    /// gapless pre-queue so there is a single transport→file mapping; the only
    /// difference is that this path discards the trailing silence pad (a
    /// one-shot player simply goes idle when its content ends).
    private func scheduleTrack(
        _ track: LoadedTrack,
        file: AVAudioFile,
        on player: AVAudioPlayerNode,
        atGlobalTime globalTime: TimeInterval
    ) {
        // A loop caps content at its end; without one, play to the natural file
        // end (an effectively unbounded window, no rounding loss).
        let windowEnd = session.loopRegion?.end ?? .greatestFiniteMagnitude
        let segment = TransportMapping.loopIterationSegment(
            offsetSeconds: track.offsetSeconds,
            fileLength: file.length,
            sampleRate: track.sampleRate,
            windowStart: globalTime,
            windowEnd: windowEnd
        )
        // No audible content in this window: leave the player idle, matching the
        // prior behaviour of scheduling nothing when out of range.
        guard segment.frameCount > 0 else { return }
        if segment.leadingSilence > 0 {
            scheduleSilence(on: player, format: file.processingFormat, duration: segment.leadingSilence)
        }
        player.scheduleSegment(
            file,
            startingFrame: segment.startFrame,
            frameCount: AVAudioFrameCount(segment.frameCount),
            at: nil
        )
    }

    private func scheduleSilence(on player: AVAudioPlayerNode, format: AVAudioFormat, duration: TimeInterval) {
        for chunkDuration in Self.silenceChunkDurations(duration: duration) {
            let frameLength = AVAudioFrameCount(max(0, chunkDuration * format.sampleRate))
            guard frameLength > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameLength) else {
                continue
            }

            buffer.frameLength = frameLength
            let audioBufferList = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            for audioBuffer in audioBufferList {
                if let data = audioBuffer.mData {
                    memset(data, 0, Int(audioBuffer.mDataByteSize))
                }
            }

            player.scheduleBuffer(buffer, at: nil, options: [])
        }
    }

    private func applyAudibility() {
        guard engineConfigured else { return }

        for sessionTrack in session.tracks {
            guard let runtime = runtimeTracksByID[sessionTrack.id] else { continue }
            let gain = TransportMapping.linearGain(fromDB: sessionTrack.loadedTrack.gainDB)
            runtime.mixer.outputVolume = session.activeTrackID == sessionTrack.id ? gain : 0
        }
    }

    private func runtimeTracksInSessionOrder() -> [RuntimeTrack] {
        session.tracks.compactMap { runtimeTracksByID[$0.id] }
    }

    private func trackIndex(forHotkey hotkey: Int) -> Int? {
        guard (0...9).contains(hotkey) else { return nil }

        if hotkey == 0 {
            guard !session.tracks.isEmpty else { return nil }
            return session.tracks.index(before: session.tracks.endIndex)
        }

        return hotkey - 1
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshTransportTick()
            }
        }
    }

    private func refreshTransportTick() {
        guard session.isPlaying else { return }
        let transport = currentTransportPosition()
        // Deliberately no `session.transportPosition` write here: `session` is
        // one observable property, so a per-tick write would invalidate every
        // view reading any part of it — the exact coarse invalidation this
        // architecture avoids. During playback the position is derived from
        // the schedule anchors (`displayTransportPosition()`); the stored
        // position is written only at anchor events (play/pause/seek/stop/
        // wrap), keeping it correct whenever playback is not running.
        followPlayheadIfZoomed(transport: transport)

        let readoutText = transport.formattedSignedTimestamp
        if readoutText != playingReadoutText {
            playingReadoutText = readoutText
        }

        guard transport >= session.playbackEnd else { return }

        switch Self.advanceAtEnd(mode: session.repeatMode, canSwitch: session.canSwitchPlayback) {
        case .stop:
            let reachedNaturalRepeatOffEnd = session.repeatMode == .off && session.loopRegion == nil
            stopAtEnd(notifyPlaybackEnded: reachedNaturalRepeatOffEnd)
        case .restart:
            handleLoopWrap(switchTrack: false)
        case .switchThenRestart:
            handleLoopWrap(switchTrack: true)
        }
    }

    /// Handle the transport reaching the wrap point.
    ///
    /// The gapless path: the next iteration is already sounding (it was
    /// pre-queued behind the current one), so this is pure bookkeeping — re-anchor
    /// the transport clock to the *exact* wrap moment (never `CACurrentMediaTime`,
    /// which the 20 Hz tick reads up to a tick late), advance the active track for
    /// Switch & Repeat (an audibility flip; every player keeps playing), and
    /// pre-queue the following iteration. No player is stopped, scheduled or
    /// started, so it stays flat as track count grows.
    ///
    /// The fallback path (no armed pre-queue, or the tick fell more than one
    /// iteration behind — e.g. a loop shorter than the tick interval): a full
    /// reschedule, as before.
    private func handleLoopWrap(switchTrack: Bool) {
        #if DEBUG
        let startedAt = DispatchTime.now()
        let trackCount = session.tracks.count
        func logWrap(preQueued: Bool) {
            let elapsedMicros = Double(DispatchTime.now().uptimeNanoseconds &- startedAt.uptimeNanoseconds) / 1000.0
            Self.loopWrapLog.debug(
                "wrap handled=\(preQueued ? "pre-queued" : "reschedule", privacy: .public) tracks=\(trackCount, privacy: .public) elapsed=\(elapsedMicros, format: .fixed(precision: 1), privacy: .public)us"
            )
        }
        #else
        func logWrap(preQueued: Bool) {}
        #endif

        if isLoopPreQueued,
           let previousStartedAt = playbackStartedAt,
           session.playbackEnd > session.playbackStart {
            let anchors = TransportMapping.wrapAnchors(
                previousStartHostTime: previousStartedAt,
                previousStartTransport: playbackStartedFromTransport,
                playbackStart: session.playbackStart,
                playbackEnd: session.playbackEnd
            )
            let iterationLength = session.playbackEnd - session.playbackStart
            // Only take the gapless path while the pre-queued iteration is still
            // the one sounding; if we fell further behind, its audio has already
            // run out, so rebuild the schedule instead of drifting.
            if CACurrentMediaTime() - anchors.startHostTime < iterationLength {
                playbackStartedAt = anchors.startHostTime
                playbackStartedFromTransport = anchors.startTransport
                session.transportPosition = anchors.startTransport
                if switchTrack {
                    selectNextTrack()
                }
                enqueueNextLoopIteration()
                logWrap(preQueued: true)
                return
            }
        }

        if switchTrack {
            selectNextTrack()
        }
        restartPlayback(from: session.playbackStart)
        logWrap(preQueued: false)
    }

    /// Stop playback at the end of the playable range (Repeat Off).
    /// Repeat Off: stop at the end of the playable range, leaving the playhead
    /// parked there. The next `play()` rewinds to the start of the range.
    private func stopAtEnd(notifyPlaybackEnded: Bool = false) {
        for runtime in runtimeTracksInSessionOrder() {
            runtime.player.stop()
        }
        session.isPlaying = false
        session.transportPosition = session.playbackEnd
        transportStoppedAtTimelineStart = false
        playbackStartedAt = nil
        playbackStartedFromTransport = session.transportPosition
        timer?.invalidate()
        applyAudibility()
        pauseEngine()

        if notifyPlaybackEnded {
            onPlaybackEnded?(runtimeContext)
        }
    }

    /// Jump the playhead back to `start` and keep playing without tearing the
    /// timer/scroll down — the loop/repeat wrap.
    private func restartPlayback(from start: TimeInterval) {
        let clamped = TransportMapping.clampedTransport(
            start,
            timelineStart: session.timelineStart,
            timelineEnd: session.timelineEnd
        )
        session.transportPosition = clamped
        do {
            try rescheduleAndStart(from: clamped)
            playbackStartedFromTransport = clamped
            playbackStartedAt = CACurrentMediaTime()
            applyAudibility()
        } catch let error as PlaybackError {
            playbackError = error
            stopAtEnd()
        } catch {
            playbackError = .schedulingFailed
            stopAtEnd()
        }
    }

    private func currentTransportPosition() -> TimeInterval {
        guard session.isPlaying, let playbackStartedAt else {
            return TransportMapping.clampedTransport(
                session.transportPosition,
                timelineStart: session.timelineStart,
                timelineEnd: session.timelineEnd
            )
        }

        let elapsed = CACurrentMediaTime() - playbackStartedAt
        return TransportMapping.clampedTransport(
            playbackStartedFromTransport + elapsed,
            timelineStart: session.timelineStart,
            timelineEnd: session.timelineEnd
        )
    }

    /// The transport position to display right now.
    ///
    /// While playing this is derived from the schedule anchors and the clock —
    /// not the periodically written `transportPosition` — so a
    /// display-refresh-rate caller (the `TimelineView`-driven playhead) gets
    /// smooth motion, and reading it in a view body does not subscribe that
    /// view to per-tick state writes. While paused it falls back to
    /// `transportPosition`, whose writes are then only user seeks.
    func displayTransportPosition() -> TimeInterval {
        currentTransportPosition()
    }

    /// Transport state relevant to Now Playing info and remote command
    /// enablement. Built to be read inside `withObservationTracking`: every
    /// field it derives from is observable, and while playing the elapsed time
    /// comes from the schedule anchors, so the snapshot's dependencies change
    /// on play/pause/seek/track-switch/loop-wrap — never on a 20 Hz tick. The
    /// system extrapolates playback position from `elapsed` + `rate`, so no
    /// periodic Now-Playing writes are needed.
    struct RemotePlaybackSnapshot: Equatable {
        var isPlayable: Bool
        var isPlaying: Bool
        var canSwitchPlayback: Bool
        var title: String
        var duration: TimeInterval
        var elapsed: TimeInterval
        var trackNumber: Int?
        var trackCount: Int
    }

    func remotePlaybackSnapshot() -> RemotePlaybackSnapshot {
        let title: String
        if session.isBlindListeningModeEnabled, let activeTrackIndex = session.activeTrackIndex {
            title = "Track \(activeTrackIndex + 1)"
        } else {
            title = session.activeTrack?.loadedTrack.displayName ?? "Takes"
        }

        return RemotePlaybackSnapshot(
            isPlayable: session.isPlayable,
            isPlaying: session.isPlaying,
            canSwitchPlayback: session.canSwitchPlayback,
            title: title,
            duration: session.playbackEnd - session.playbackStart,
            elapsed: currentTransportPosition() - session.playbackStart,
            trackNumber: session.activeTrackIndex.map { $0 + 1 },
            trackCount: session.tracks.count
        )
    }
}
