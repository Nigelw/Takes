import Foundation
import Synchronization
import Testing
@testable import Takes

struct StreamingTrackImportTests {
    @Test
    func detectsSupportedStreamingSourcePlatforms() throws {
        #expect(StreamingSourcePlatform.detect(from: URL(string: "https://music.apple.com/us/album/example/123?i=456")!) == .appleMusic)
        #expect(StreamingSourcePlatform.detect(from: URL(string: "https://open.spotify.com/track/abc")!) == .spotify)
        #expect(StreamingSourcePlatform.detect(from: URL(string: "https://music.youtube.com/watch?v=abc")!) == .youtube)
        #expect(StreamingSourcePlatform.detect(from: URL(string: "https://example.com/track")!) == nil)
    }

    @Test
    func loadsAppleMusicMetadataFromLookupAPI() async throws {
        let resolver = PlatformMetadataResolver(dataLoader: { request in
            #expect(request.url?.absoluteString == "https://itunes.apple.com/lookup?id=456&entity=song&country=US")
            return Data("""
            {
              "resultCount": 1,
              "results": [
                {
                  "kind": "song",
                  "trackName": "Cut To The Feeling",
                  "artistName": "Carly Rae Jepsen",
                  "trackTimeMillis": 207960
                }
              ]
            }
            """.utf8)
        })

        let metadata = try await resolver.metadata(
            for: URL(string: "https://music.apple.com/us/album/example/123?i=456")!,
            platform: .appleMusic
        )

        #expect(metadata.title == "Cut To The Feeling")
        #expect(metadata.artistName == "Carly Rae Jepsen")
        #expect(metadata.duration == 207.96)
    }

    @Test
    func loadsSpotifyMetadataFromEmbedPage() async throws {
        let resolver = PlatformMetadataResolver(dataLoader: { request in
            #expect(request.url?.absoluteString == "https://open.spotify.com/embed/track/abc?utm_source=takes")
            return Data(Self.spotifyEmbedHTML.utf8)
        })

        let metadata = try await resolver.metadata(
            for: URL(string: "https://open.spotify.com/track/abc?si=share")!,
            platform: .spotify
        )

        #expect(metadata.title == "Cut To The Feeling")
        #expect(metadata.artistName == "Carly Rae Jepsen")
        #expect(metadata.duration == 207.959)
    }

    @Test
    func matchScorerPrefersOfficialAudioResultOverLyricVideo() {
        let metadata = StreamingTrackMetadata(
            title: "Cut To The Feeling",
            artistName: "Carly Rae Jepsen",
            duration: 207.96,
            sourcePlatform: .spotify
        )
        let candidates = [
            YouTubeSearchCandidate(
                id: "lyrics",
                title: "Carly Rae Jepsen - Cut To The Feeling (Lyrics)",
                uploader: "Lyrics Channel",
                channel: "Lyrics Channel",
                duration: 213
            ),
            YouTubeSearchCandidate(
                id: "official",
                title: "Carly Rae Jepsen - Cut To The Feeling (Audio)",
                uploader: "Carly Rae Jepsen",
                channel: "Carly Rae Jepsen",
                duration: 206
            )
        ]

        let match = YouTubeMatchScorer.bestMatch(for: metadata, candidates: candidates)

        #expect(match?.url.absoluteString == "https://www.youtube.com/watch?v=official")
    }

    @Test
    func ytdlpSearchArgumentsUseFlatPlaylistShape() {
        let searcher = YTDLPYouTubeSearcher()
        let arguments = searcher.arguments(for: "Carly Rae Jepsen Cut To The Feeling audio")

        #expect(arguments.contains("--dump-single-json"))
        #expect(arguments.contains("--flat-playlist"))
        #expect(arguments.contains("--skip-download"))
        #expect(arguments.last == "ytsearch5:Carly Rae Jepsen Cut To The Feeling audio")
    }

    @Test
    func ytdlpYouTubeMetadataArgumentsDumpSingleJSONWithoutDownloading() {
        let resolver = YTDLPYouTubeMetadataResolver()
        let arguments = resolver.arguments(for: URL(string: "https://www.youtube.com/watch?v=abc")!)

        #expect(arguments.contains("--dump-single-json"))
        #expect(arguments.contains("--skip-download"))
        #expect(arguments.contains("--no-playlist"))
        #expect(arguments.last == "https://www.youtube.com/watch?v=abc")
    }

    @Test
    func youtubeVideoMetadataPrefersArtistAndTrackFieldsForFilename() {
        let metadata = YouTubeVideoMetadata(
            title: "ignored upload title",
            track: "Cut To The Feeling",
            artist: "Carly Rae Jepsen",
            creator: nil,
            uploader: nil,
            channel: nil,
            altTitle: nil
        )

        #expect(metadata.displayTitle == "Carly Rae Jepsen – Cut To The Feeling")
        #expect(metadata.downloadFilenameBase == "Carly Rae Jepsen – Cut To The Feeling")
    }

    @Test
    func youtubeVideoMetadataParsesArtistAndTitleFromUploadTitle() throws {
        let metadata = try JSONDecoder().decode(
            YouTubeVideoMetadata.self,
            from: Data("""
            {
              "title": "Carly Rae Jepsen - Cut To The Feeling (Audio)",
              "uploader": "Carly Rae Jepsen - Topic"
            }
            """.utf8)
        )

        #expect(metadata.downloadFilenameBase == "Carly Rae Jepsen – Cut To The Feeling (Audio)")
    }

    @Test
    func directYoutubeResolverUsesMetadataForDownloadFilename() async throws {
        let resolver = StreamingTrackResolver(
            youtubeMetadataResolver: StubYouTubeVideoMetadataResolver(
                metadata: YouTubeVideoMetadata(
                    title: "ignored upload title",
                    track: "Cut To The Feeling",
                    artist: "Carly Rae Jepsen",
                    creator: nil,
                    uploader: nil,
                    channel: nil,
                    altTitle: nil
                )
            )
        )

        let match = try await resolver.resolveYouTubeMatch(
            for: URL(string: "https://music.youtube.com/watch?v=abc")!,
            using: URL(fileURLWithPath: "/usr/local/bin/yt-dlp"),
            statusHandler: { _ in }
        )

        #expect(match.title == "Carly Rae Jepsen – Cut To The Feeling")
        #expect(match.downloadFilenameBase == "Carly Rae Jepsen – Cut To The Feeling")
    }

    @Test
    func cancellingPlaylistDownloadDuringMetadataStopsBeforeDownloadWithoutFailure() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let importer = PlaylistStreamingImporter(
            directoryURL: root, resolver: WaitingResolver(), manager: StubYTDLPManager()
        )
        let statuses = Mutex<[StreamingURLPromptStatus]>([])
        let (started, signal) = AsyncStream<Void>.makeStream()
        let task = Task {
            defer { signal.finish() }
            return try await importer.download(from: "https://open.spotify.com/track/example") { status in
                statuses.withLock { $0.append(status) }
                if case .readingMetadata = status { signal.yield() }
            }
        }

        for await _ in started { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(statuses.withLock { $0 } == [.preparingDownloader, .readingMetadata("Spotify")])
        #expect(!FileManager.default.fileExists(atPath: importer.destination.path))
    }

    private struct StubYTDLPManager: YTDLPManaging {
        func executableURL() async throws -> URL { URL(fileURLWithPath: "/unused/yt-dlp") }
    }

    private struct WaitingResolver: StreamingTrackResolving {
        func resolveYouTubeMatch(
            for sourceURL: URL,
            using downloaderURL: URL,
            statusHandler: @escaping @Sendable (StreamingURLPromptStatus) async -> Void
        ) async throws -> StreamingYouTubeMatch {
            await statusHandler(.readingMetadata("Spotify"))
            try await Task.sleep(for: .seconds(10))
            throw StreamingTrackImportError.missingTrackMetadata
        }
    }

    @Test
    func ytdlpArgumentsUseM4AAudioOnlyShapeAndPerLoadOutputTemplate() {
        let directory = URL(fileURLWithPath: "/tmp/Takes Streaming/load-1", isDirectory: true)
        let downloader = YTDLPDownloader(binaryURL: URL(fileURLWithPath: "/usr/local/bin/yt-dlp"))

        let arguments = downloader.arguments(
            for: URL(string: "https://music.youtube.com/watch?v=abc")!,
            outputDirectory: directory,
            filenameBase: "Carly Rae Jepsen – Cut To The Feeling"
        )

        #expect(arguments.contains("--no-playlist"))
        #expect(arguments.contains("--format"))
        #expect(arguments.contains(YTDLPDownloader.audioFormatSelector))
        #expect(arguments.contains("--output"))
        #expect(arguments.contains("/tmp/Takes Streaming/load-1/Carly Rae Jepsen – Cut To The Feeling.m4a"))
        #expect(arguments.last == "https://music.youtube.com/watch?v=abc")
    }

    @Test
    func streamingDownloadFilenamesUseArtistTitleAndRemovePathSeparators() {
        #expect(
            StreamingDownloadFilename.makeBase(artist: "AC/DC", title: "Back: In Black")
                == "AC DC – Back In Black"
        )
        #expect(StreamingDownloadFilename.sanitizeBase("  ") == "Streaming Audio")
    }

    @Test
    func parsesYTDLPDownloadProgress() {
        let progress = YTDLPDownloader.downloadProgressFraction(
            from: "[download]  42.7% of 3.12MiB at 1.2MiB/s"
        )

        #expect(abs((progress ?? 0) - 0.427) < 0.000_1)
        #expect(YTDLPDownloader.downloadProgressFraction(from: "[ExtractAudio] Destination: track.m4a") == nil)
    }

    @Test
    @MainActor
    func managedToolsAndDownloadsShareTheWorkspaceRoot() {
        let root = PlaylistWorkspaceStore().directoryURL
        #expect(YTDLPManager().rootURL == root.appendingPathComponent("Tools/yt-dlp", isDirectory: true))
        #expect(PlaylistStreamingImporter().directoryURL == root.appendingPathComponent("Downloads", isDirectory: true))
        #if DEBUG
        #expect(TakesStorage.rootURL(environment: [:]).lastPathComponent == "Takes Internal")
        let override = ["TAKES_PLAYLIST_WORKSPACE_DIRECTORY": "/private/tmp/takes-custom"]
        #expect(TakesStorage.rootURL(environment: override).path == "/private/tmp/takes-custom")
        #else
        #expect(root.lastPathComponent == "Takes")
        #endif
    }

    @Test
    func ytdlpManagerUsesManifestExecutableBeforeSystemFallback() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let executableURL = try Self.writeManagedYTDLPExecutable(
            root: root,
            contents: Data("managed yt-dlp".utf8)
        )
        let now = Date(timeIntervalSince1970: 100)
        try Self.writeYTDLPManifest(root: root, executableURL: executableURL, lastCheckedAt: now)
        let systemURL = URL(fileURLWithPath: "/usr/local/bin/yt-dlp")
        let manager = YTDLPManager(
            rootURL: root,
            systemExecutableURL: { systemURL },
            dateProvider: { now }
        )

        let resolvedURL = try await manager.executableURL()

        #expect(resolvedURL == executableURL.standardizedFileURL)
    }

    @Test
    func ytdlpManagerFallsBackWhenManifestChecksumDoesNotMatch() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let executableURL = try Self.writeManagedYTDLPExecutable(
            root: root,
            contents: Data("managed yt-dlp".utf8)
        )
        try Self.writeYTDLPManifest(root: root, executableURL: executableURL, checksum: "not-the-checksum")
        let systemURL = URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp")
        let manager = YTDLPManager(
            rootURL: root,
            systemExecutableURL: { systemURL },
            downloadAsset: { _ in throw StreamingTrackImportError.downloaderUnavailable }
        )

        let resolvedURL = try await manager.executableURL()

        #expect(resolvedURL == systemURL)
    }

    @Test
    func ytdlpManagerInstallsLatestMacOSBinaryWhenManagedToolIsMissing() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let binaryData = Data("downloaded yt-dlp".utf8)
        let checksum = YTDLPManager.sha256Checksum(for: binaryData)
        let binaryURL = URL(string: "https://example.com/yt-dlp_macos")!
        let checksumsURL = URL(string: "https://example.com/SHA2-256SUMS")!
        let manager = YTDLPManager(
            rootURL: root,
            binaryURL: binaryURL,
            checksumsURL: checksumsURL,
            systemExecutableURL: { nil },
            downloadAsset: { url in
                if url == binaryURL {
                    return YTDLPDownloadedAsset(
                        data: binaryData,
                        finalURL: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/2026.06.09/yt-dlp_macos")!
                    )
                }
                if url == checksumsURL {
                    return YTDLPDownloadedAsset(
                        data: Data("\(checksum)  yt-dlp_macos\n".utf8),
                        finalURL: url
                    )
                }
                throw StreamingTrackImportError.downloaderUnavailable
            },
            dateProvider: { Date(timeIntervalSince1970: 1) },
            verifyExecutableVersion: { _ in "2026.06.09" }
        )

        let resolvedURL = try await manager.executableURL()
        let manifestData = try Data(contentsOf: root.appendingPathComponent("manifest.json"))
        let manifest = try JSONDecoder().decode(YTDLPManagedToolManifest.self, from: manifestData)

        #expect(resolvedURL.path.hasSuffix("/2026.06.09/yt-dlp_macos"))
        #expect(FileManager.default.isExecutableFile(atPath: resolvedURL.path))
        #expect(try Data(contentsOf: resolvedURL) == binaryData)
        #expect(manifest.version == "2026.06.09")
        #expect(manifest.checksum == checksum)
        #expect(manifest.executablePath == resolvedURL.path)
        #expect(manifest.lastCheckedAt == Date(timeIntervalSince1970: 1))
    }

    @Test
    func ytdlpManagerFallsBackWhenDownloadedChecksumDoesNotMatch() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let binaryURL = URL(string: "https://example.com/yt-dlp_macos")!
        let checksumsURL = URL(string: "https://example.com/SHA2-256SUMS")!
        let systemURL = URL(fileURLWithPath: "/usr/local/bin/yt-dlp")
        let manager = YTDLPManager(
            rootURL: root,
            binaryURL: binaryURL,
            checksumsURL: checksumsURL,
            systemExecutableURL: { systemURL },
            downloadAsset: { url in
                if url == binaryURL {
                    return YTDLPDownloadedAsset(data: Data("bad binary".utf8), finalURL: url)
                }
                return YTDLPDownloadedAsset(
                    data: Data("\(String(repeating: "0", count: 64))  yt-dlp_macos\n".utf8),
                    finalURL: url
                )
            }
        )

        let resolvedURL = try await manager.executableURL()

        #expect(resolvedURL == systemURL)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("manifest.json").path))
        #expect((try FileManager.default.contentsOfDirectory(atPath: root.path)).isEmpty)
    }

    @Test
    func ytdlpManagerFallsBackWhenInstalledBinaryFailsVersionCheck() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let binaryData = Data("downloaded yt-dlp".utf8)
        let checksum = YTDLPManager.sha256Checksum(for: binaryData)
        let binaryURL = URL(string: "https://example.com/yt-dlp_macos")!
        let checksumsURL = URL(string: "https://example.com/SHA2-256SUMS")!
        let systemURL = URL(fileURLWithPath: "/usr/local/bin/yt-dlp")
        let manager = YTDLPManager(
            rootURL: root,
            binaryURL: binaryURL,
            checksumsURL: checksumsURL,
            systemExecutableURL: { systemURL },
            downloadAsset: { url in
                if url == binaryURL {
                    return YTDLPDownloadedAsset(data: binaryData, finalURL: url)
                }
                return YTDLPDownloadedAsset(data: Data("\(checksum)  yt-dlp_macos\n".utf8), finalURL: url)
            },
            verifyExecutableVersion: { _ in throw StreamingTrackImportError.downloaderUnavailable }
        )

        let resolvedURL = try await manager.executableURL()

        #expect(resolvedURL == systemURL)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("manifest.json").path))
        #expect((try FileManager.default.contentsOfDirectory(atPath: root.path)).isEmpty)
    }

    @Test
    func ytdlpManagerRemovesAbandonedStagingDirectoriesBeforeInstall() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let abandonedStagingDirectory = root.appendingPathComponent(".staging-abandoned", isDirectory: true)
        try FileManager.default.createDirectory(at: abandonedStagingDirectory, withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: abandonedStagingDirectory.appendingPathComponent("yt-dlp_macos").path,
            contents: Data("partial".utf8)
        )

        let binaryData = Data("downloaded yt-dlp".utf8)
        let checksum = YTDLPManager.sha256Checksum(for: binaryData)
        let binaryURL = URL(string: "https://example.com/yt-dlp_macos")!
        let checksumsURL = URL(string: "https://example.com/SHA2-256SUMS")!
        let manager = YTDLPManager(
            rootURL: root,
            binaryURL: binaryURL,
            checksumsURL: checksumsURL,
            systemExecutableURL: { nil },
            downloadAsset: { url in
                if url == binaryURL {
                    return YTDLPDownloadedAsset(data: binaryData, finalURL: url)
                }
                return YTDLPDownloadedAsset(data: Data("\(checksum)  yt-dlp_macos\n".utf8), finalURL: url)
            },
            verifyExecutableVersion: { _ in "2026.07.04" }
        )

        _ = try await manager.executableURL()

        #expect(!FileManager.default.fileExists(atPath: abandonedStagingDirectory.path))
    }

    @Test
    func ytdlpManagerCleansStagingDirectoryWhenInstallIsCancelled() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let binaryData = Data("downloaded yt-dlp".utf8)
        let checksum = YTDLPManager.sha256Checksum(for: binaryData)
        let binaryURL = URL(string: "https://example.com/yt-dlp_macos")!
        let checksumsURL = URL(string: "https://example.com/SHA2-256SUMS")!
        let verifier = InstallCancellationVerifier()
        let manager = YTDLPManager(
            rootURL: root,
            binaryURL: binaryURL,
            checksumsURL: checksumsURL,
            systemExecutableURL: { nil },
            downloadAsset: { url in
                if url == binaryURL {
                    return YTDLPDownloadedAsset(data: binaryData, finalURL: url)
                }
                return YTDLPDownloadedAsset(data: Data("\(checksum)  yt-dlp_macos\n".utf8), finalURL: url)
            },
            verifyExecutableVersion: { executableURL in
                await verifier.recordStagingDirectory(executableURL.deletingLastPathComponent())
                try await Task.sleep(for: .seconds(10))
                return "2026.07.04"
            }
        )

        let installTask = Task {
            try await manager.executableURL()
        }
        let stagingDirectory = await verifier.stagingDirectory()

        installTask.cancel()
        await #expect(throws: CancellationError.self) {
            try await installTask.value
        }

        #expect(!FileManager.default.fileExists(atPath: stagingDirectory.path))
        #expect((try FileManager.default.contentsOfDirectory(atPath: root.path)).isEmpty)
    }

    @Test
    func ytdlpManagerRejectsManifestExecutableOutsideRoot() async throws {
        let root = try Self.makeTemporaryDirectory()
        let outside = try Self.makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let executableURL = try Self.writeManagedYTDLPExecutable(
            root: outside,
            contents: Data("outside yt-dlp".utf8)
        )
        try Self.writeYTDLPManifest(root: root, executableURL: executableURL)
        let systemURL = URL(fileURLWithPath: "/usr/local/bin/yt-dlp")
        let manager = YTDLPManager(
            rootURL: root,
            systemExecutableURL: { systemURL },
            downloadAsset: { _ in throw StreamingTrackImportError.downloaderUnavailable }
        )

        let resolvedURL = try await manager.executableURL()

        #expect(resolvedURL == systemURL)
    }

    @Test
    func ytdlpManagerSkipsNetworkWhenWeeklyCheckIsFresh() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let executableURL = try Self.writeManagedYTDLPExecutable(
            root: root,
            contents: Data("managed yt-dlp".utf8)
        )
        let now = Date(timeIntervalSince1970: 10_000)
        try Self.writeYTDLPManifest(root: root, executableURL: executableURL, lastCheckedAt: now)
        let recorder = DownloadRequestRecorder()
        let manager = YTDLPManager(
            rootURL: root,
            systemExecutableURL: { nil },
            downloadAsset: { url in
                await recorder.record(url)
                throw StreamingTrackImportError.downloaderUnavailable
            },
            dateProvider: { now.addingTimeInterval(YTDLPManager.updateCheckInterval - 1) }
        )

        let resolvedURL = try await manager.executableURL()

        #expect(resolvedURL == executableURL.standardizedFileURL)
        #expect(await recorder.urls().isEmpty)
    }

    @Test
    func ytdlpManagerPreservesOldManifestWhenWeeklyUpdateFails() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let executableURL = try Self.writeManagedYTDLPExecutable(
            root: root,
            contents: Data("managed yt-dlp".utf8)
        )
        let installedAt = Date(timeIntervalSince1970: 100)
        let lastCheckedAt = Date(timeIntervalSince1970: 200)
        try Self.writeYTDLPManifest(
            root: root,
            executableURL: executableURL,
            installedAt: installedAt,
            lastCheckedAt: lastCheckedAt
        )
        let oldManifest = try Self.readYTDLPManifest(root: root)
        let now = lastCheckedAt.addingTimeInterval(YTDLPManager.updateCheckInterval + 1)
        let binaryData = Data("new yt-dlp".utf8)
        let binaryURL = URL(string: "https://example.com/yt-dlp_macos")!
        let checksumsURL = URL(string: "https://example.com/SHA2-256SUMS")!
        let manager = YTDLPManager(
            rootURL: root,
            binaryURL: binaryURL,
            checksumsURL: checksumsURL,
            systemExecutableURL: { nil },
            downloadAsset: { url in
                if url == binaryURL {
                    return YTDLPDownloadedAsset(data: binaryData, finalURL: url)
                }
                return YTDLPDownloadedAsset(
                    data: Data("\(String(repeating: "0", count: 64))  yt-dlp_macos\n".utf8),
                    finalURL: url
                )
            },
            dateProvider: { now },
            verifyExecutableVersion: { _ in "2026.07.11" }
        )

        let resolvedURL = try await manager.executableURL()
        let manifest = try Self.readYTDLPManifest(root: root)

        #expect(resolvedURL == executableURL.standardizedFileURL)
        #expect(manifest == oldManifest)
    }

    @Test
    func ytdlpManagerRefreshesWeeklyCheckWithoutDownloadingBinaryWhenChecksumMatches() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let executableURL = try Self.writeManagedYTDLPExecutable(
            root: root,
            contents: Data("managed yt-dlp".utf8)
        )
        let installedAt = Date(timeIntervalSince1970: 100)
        let lastCheckedAt = Date(timeIntervalSince1970: 200)
        let checksum = try YTDLPManager.sha256Checksum(for: executableURL)
        try Self.writeYTDLPManifest(
            root: root,
            executableURL: executableURL,
            installedAt: installedAt,
            lastCheckedAt: lastCheckedAt
        )
        let now = lastCheckedAt.addingTimeInterval(YTDLPManager.updateCheckInterval + 1)
        let binaryURL = URL(string: "https://example.com/yt-dlp_macos")!
        let checksumsURL = URL(string: "https://example.com/SHA2-256SUMS")!
        let recorder = DownloadRequestRecorder()
        let manager = YTDLPManager(
            rootURL: root,
            binaryURL: binaryURL,
            checksumsURL: checksumsURL,
            systemExecutableURL: { nil },
            downloadAsset: { url in
                await recorder.record(url)
                guard url == checksumsURL else {
                    throw StreamingTrackImportError.downloaderUnavailable
                }
                return YTDLPDownloadedAsset(
                    data: Data("\(checksum)  yt-dlp_macos\n".utf8),
                    finalURL: URL(string: "https://release-assets.githubusercontent.com/github-production-release-asset/SHA2-256SUMS")!
                )
            },
            dateProvider: { now },
            verifyExecutableVersion: { _ in
                Issue.record("Matching checksum should not download or verify a replacement binary.")
                return "2026.07.04"
            }
        )

        let resolvedURL = try await manager.executableURL()
        let manifest = try Self.readYTDLPManifest(root: root)

        #expect(resolvedURL == executableURL.standardizedFileURL)
        #expect(await recorder.urls() == [checksumsURL])
        #expect(manifest.version == "2026.07.04")
        #expect(manifest.installedAt == installedAt)
        #expect(manifest.lastCheckedAt == now)
        #expect(manifest.checksum == checksum)
        #expect(manifest.executablePath == executableURL.path)
    }

    @Test
    func ytdlpManagerSwitchesManifestAfterVerifiedWeeklyRelease() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let oldExecutableURL = try Self.writeManagedYTDLPExecutable(
            root: root,
            contents: Data("old yt-dlp".utf8)
        )
        let installedAt = Date(timeIntervalSince1970: 100)
        let lastCheckedAt = Date(timeIntervalSince1970: 200)
        try Self.writeYTDLPManifest(
            root: root,
            executableURL: oldExecutableURL,
            installedAt: installedAt,
            lastCheckedAt: lastCheckedAt
        )
        let now = lastCheckedAt.addingTimeInterval(YTDLPManager.updateCheckInterval + 1)
        let binaryData = Data("new yt-dlp".utf8)
        let checksum = YTDLPManager.sha256Checksum(for: binaryData)
        let binaryURL = URL(string: "https://example.com/yt-dlp_macos")!
        let checksumsURL = URL(string: "https://example.com/SHA2-256SUMS")!
        let manager = YTDLPManager(
            rootURL: root,
            binaryURL: binaryURL,
            checksumsURL: checksumsURL,
            systemExecutableURL: { nil },
            downloadAsset: { url in
                if url == binaryURL {
                    return YTDLPDownloadedAsset(
                        data: binaryData,
                        finalURL: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/2026.07.11/yt-dlp_macos")!
                    )
                }
                if url == checksumsURL {
                    return YTDLPDownloadedAsset(data: Data("\(checksum)  yt-dlp_macos\n".utf8), finalURL: url)
                }
                throw StreamingTrackImportError.downloaderUnavailable
            },
            dateProvider: { now },
            verifyExecutableVersion: { _ in "2026.07.11" }
        )

        let resolvedURL = try await manager.executableURL()
        let manifest = try Self.readYTDLPManifest(root: root)

        #expect(resolvedURL != oldExecutableURL.standardizedFileURL)
        #expect(try Data(contentsOf: resolvedURL) == binaryData)
        #expect(manifest.version == "2026.07.11")
        #expect(manifest.channel == YTDLPManager.stableChannel)
        #expect(manifest.installedAt == installedAt)
        #expect(manifest.lastCheckedAt == now)
        #expect(manifest.checksum == checksum)
        #expect(manifest.executablePath == resolvedURL.path)
        #expect(FileManager.default.fileExists(atPath: oldExecutableURL.path) == false)
    }

    @Test
    func ytdlpManagerParsesMacOSChecksumAndVersion() {
        let checksums = Data("""
        e5d57466682cfa9d61e9cf7c8a4f09b00f4a62af37d3bbdc4bcffdf63615feac  yt-dlp
        b82c3626952e6c14eaf654cc565866775ffd0b9ffb7021628ac59b42c2f4f244  yt-dlp_macos
        62a3108d7c37090107f0bb9a2369b953b35e43f4bc76ab0ea87e4ab593c23ec7  yt-dlp_macos.zip
        """.utf8)
        let downloadURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/2026.06.09/yt-dlp_macos")!

        #expect(
            YTDLPManager.checksum(for: "yt-dlp_macos", in: checksums)
                == "b82c3626952e6c14eaf654cc565866775ffd0b9ffb7021628ac59b42c2f4f244"
        )
        #expect(YTDLPManager.version(fromDownloadURL: downloadURL) == "2026.06.09")
    }

    @Test
    func downloaderFailuresUseFriendlyPromptMessage() {
        let error = StreamingTrackImportError.downloaderFailed(
            status: 1,
            message: "ERROR: unable to download webpage"
        )

        #expect(error.localizedDescription == "An error occurred. Check your connection and try again.")
    }

    @Test
    func missingCompatibleAudioUsesFriendlyPromptMessage() {
        #expect(YTDLPDownloader.messageIndicatesMissingCompatibleAudio("ERROR: requested format is not available") == true)
        #expect(
            StreamingTrackImportError.noCompatibleAudioStream.localizedDescription
                == "Could not find a compatible M4A audio stream for that track."
        )
        #expect(
            StreamingTrackImportError.downloadedFileMissing(URL(fileURLWithPath: "/tmp/download.m4a")).localizedDescription
                == "Could not find a compatible M4A audio stream for that track."
        )
    }

    private static let spotifyEmbedHTML = """
    <html><body>
    <script id="__NEXT_DATA__" type="application/json">
    {
      "props": {
        "pageProps": {
          "state": {
            "data": {
              "entity": {
                "title": "Cut To The Feeling",
                "artists": [{ "name": "Carly Rae Jepsen" }],
                "duration": 207959
              }
            }
          }
        }
      }
    }
    </script>
    </body></html>
    """

    private static func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("TakesStreamingTrackImportTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func writeManagedYTDLPExecutable(root: URL, contents: Data) throws -> URL {
        let versionDirectory = root.appendingPathComponent("2026.07.04", isDirectory: true)
        try FileManager.default.createDirectory(at: versionDirectory, withIntermediateDirectories: true)
        let executableURL = versionDirectory.appendingPathComponent("yt-dlp_macos")
        FileManager.default.createFile(atPath: executableURL.path, contents: contents)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: executableURL.path
        )
        return executableURL
    }

    private static func writeYTDLPManifest(
        root: URL,
        executableURL: URL,
        checksum: String? = nil,
        channel: String = YTDLPManager.stableChannel,
        installedAt: Date = Date(timeIntervalSince1970: 0),
        lastCheckedAt: Date = Date()
    ) throws {
        let resolvedChecksum: String
        if let checksum {
            resolvedChecksum = checksum
        } else {
            resolvedChecksum = try YTDLPManager.sha256Checksum(for: executableURL)
        }
        let manifest = YTDLPManagedToolManifest(
            version: "2026.07.04",
            channel: channel,
            installedAt: installedAt,
            lastCheckedAt: lastCheckedAt,
            checksum: resolvedChecksum,
            executablePath: executableURL.path
        )
        let data = try JSONEncoder().encode(manifest)
        try data.write(to: root.appendingPathComponent("manifest.json"))
    }

    private static func readYTDLPManifest(root: URL) throws -> YTDLPManagedToolManifest {
        let data = try Data(contentsOf: root.appendingPathComponent("manifest.json"))
        return try JSONDecoder().decode(YTDLPManagedToolManifest.self, from: data)
    }
}

private actor DownloadRequestRecorder {
    private var recordedURLs: [URL] = []

    func record(_ url: URL) {
        recordedURLs.append(url)
    }

    func urls() -> [URL] {
        recordedURLs
    }
}

private actor InstallCancellationVerifier {
    private var recordedStagingDirectory: URL?

    func recordStagingDirectory(_ url: URL) {
        recordedStagingDirectory = url
    }

    func stagingDirectory() async -> URL {
        while recordedStagingDirectory == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return recordedStagingDirectory!
    }
}

private struct StubYouTubeVideoMetadataResolver: YouTubeVideoMetadataResolving {
    let metadata: YouTubeVideoMetadata

    func metadata(for sourceURL: URL, using downloaderURL: URL) async throws -> YouTubeVideoMetadata {
        metadata
    }
}

/// Cancellation of yt-dlp downloads, run offline against stub children and a
/// local stub executable.
struct YTDLPCancellationTests {
    private final class StubChild: YTDLPTerminatable {
        private let count = Mutex(0)

        var terminationCount: Int { count.withLock { $0 } }

        func terminate() {
            count.withLock { $0 += 1 }
        }
    }

    @Test
    func registeringWithoutCancellationLeavesChildRunning() {
        let cancellation = YTDLPCancellableProcess<StubChild>()
        let child = StubChild()

        cancellation.register(child)

        #expect(child.terminationCount == 0)
        #expect(!cancellation.isCancelled)
    }

    @Test
    func cancellingAfterRegistrationTerminatesOnce() {
        let cancellation = YTDLPCancellableProcess<StubChild>()
        let child = StubChild()

        cancellation.register(child)
        cancellation.cancel()
        cancellation.cancel()

        #expect(child.terminationCount == 1)
        #expect(cancellation.isCancelled)
    }

    @Test
    func cancellingBeforeRegistrationTerminatesOnRegistrationOnce() {
        let cancellation = YTDLPCancellableProcess<StubChild>()
        let child = StubChild()

        cancellation.cancel()
        #expect(cancellation.isCancelled)
        #expect(child.terminationCount == 0)

        cancellation.register(child)
        #expect(child.terminationCount == 1)

        cancellation.cancel()
        #expect(child.terminationCount == 1)
    }

    @Test
    func concurrentCancellationTerminatesOnce() async {
        let cancellation = YTDLPCancellableProcess<StubChild>()
        let child = StubChild()
        cancellation.register(child)

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<32 {
                group.addTask { cancellation.cancel() }
            }
        }

        #expect(child.terminationCount == 1)
    }

    @Test
    func downloadCompletesNormally() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let downloader = YTDLPDownloader(binaryURL: try Self.writeStub(in: root, body: """
            while [ "$#" -gt 0 ]; do
              if [ "$1" = "--output" ]; then out="$2"; fi
              shift
            done
            printf 'audio' > "$out"
            """))
        let output = root.appendingPathComponent("Output", isDirectory: true)

        let url = try await downloader.download(
            URL(string: "https://example.com/track")!,
            into: output,
            filenameBase: "Track"
        )

        #expect(url == downloader.downloadedFileURL(in: output, filenameBase: "Track"))
        #expect(try String(contentsOf: url, encoding: .utf8) == "audio")
    }

    @Test
    func downloadReportsFailure() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let downloader = YTDLPDownloader(binaryURL: try Self.writeStub(in: root, body: """
            echo "boom" >&2
            exit 3
            """))

        await #expect(throws: StreamingTrackImportError.downloaderFailed(status: 3, message: "boom\n")) {
            try await downloader.download(
                URL(string: "https://example.com/track")!,
                into: root.appendingPathComponent("Output", isDirectory: true),
                filenameBase: "Track"
            )
        }
    }

    @Test
    func cancellationBeforeLaunchNeverStartsTheChild() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = root.appendingPathComponent("launched")
        let downloader = YTDLPDownloader(binaryURL: try Self.writeStub(in: root, body: """
            touch '\(marker.path)'
            """))

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await downloader.download(
                URL(string: "https://example.com/track")!,
                into: root.appendingPathComponent("Output", isDirectory: true),
                filenameBase: "Track"
            )
        }

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test
    func cancellationDuringDownloadStopsTheChild() async throws {
        let root = try Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pidFile = root.appendingPathComponent("pid")
        let downloader = YTDLPDownloader(binaryURL: try Self.writeStub(in: root, body: """
            echo $$ > '\(pidFile.path)'
            exec /bin/sleep 30
            """))

        let task = Task {
            try await downloader.download(
                URL(string: "https://example.com/track")!,
                into: root.appendingPathComponent("Output", isDirectory: true),
                filenameBase: "Track"
            )
        }
        let pid = try await Self.waitForPID(in: pidFile)

        task.cancel()
        await #expect(throws: CancellationError.self) {
            try await task.value
        }

        // The download waits for the child to exit, so it has been reaped.
        #expect(kill(pid, 0) == -1)
        #expect(errno == ESRCH)
    }

    private static func waitForPID(in file: URL) async throws -> pid_t {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if let text = try? String(contentsOf: file, encoding: .utf8),
               let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return pid
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("The stub never started")
        throw CancellationError()
    }

    private static func writeStub(in directory: URL, body: String) throws -> URL {
        let url = directory.appendingPathComponent("yt-dlp-stub")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private static func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("TakesYTDLPCancellationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
