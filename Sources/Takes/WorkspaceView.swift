import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceView: View {
    let coordinator: PlaylistCoordinator
    let persistence: PlaylistPersistenceController
    let appFileOpenRouter: AppFileOpenRouter
    let usesTemporaryDefaultWindowLayout: Bool
    @Binding private var lastMusicDestination: MusicPlaylistLibrary.Selection?
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var presentation: PlaylistPresentationState
    @StateObject private var openFiles: OpenFileCommandState
    @State private var mainWindow: NSWindow?
    @State private var didConfigure = false
    @State private var artworkResize: TakesWindowPolicy.ArtworkResize?
    /// Controls and Playlist toggles change the room reserved below the cover
    /// before the window reaches its new height; the cover holds its final
    /// height for the duration of that resize instead of following it.
    @State private var regionResize: RegionResize?
    /// A layout switch, or Showcase's readout coming or going.
    @State private var layoutResize: LayoutResize?
    @State private var layoutMenuIsOpen = false
    @State private var didStart = false
    @State private var keyMonitor: KeyMonitor?
    @State private var externalOpenTask: Task<Void, Never>?
    @State private var isDropTargeted = false
    @State private var retainedPlaylistSize = TakesWindowPolicy.defaultSize(showsArtwork: true)
    /// Process-lifetime artwork cache for the cover; loads only the version
    /// on display.
    @State private var artworkStore = PlaylistArtworkStore()
    @State private var hasToolbarRoomBesideCover = true
    @State private var isFullScreen = false
    @State private var artworkIsHovered = false
    @State private var fullScreenToolbar = FullScreenToolbar()
    @State private var fullScreenToolbarIsHovered = false
    @State private var mainWindowIsKey = true
    @State private var textInputIsFocused = false
    /// What the cover shows: `coverVersion` once its artwork has loaded or
    /// is known to be missing, or a placeholder artwork when there is no
    /// version (no track, or Blind Listening). Until a version's artwork
    /// resolves the previous cover stays up, so switching versions never
    /// flashes a placeholder.
    @State private var shownCover = DisplayedCover()
    /// This Blind Listening session's artwork, drawn each time the cover
    /// enters the blind state and kept until it leaves.
    @State private var blindArtwork: PlaceholderArtwork?
    @State private var isFileDialogPresented = false
    /// Track count before the first of a run of adds or removes, while the
    /// resize that fits them is pending (`fitWindowToContent`).
    @State private var contentFitBaseline: Int?
    @State private var contentFitTask: Task<Void, Never>?

    private var controller: PlaybackController { coordinator.controller }
    private var isComparison: Bool { coordinator.mode.itemID != nil }
    private var visibility: WorkspaceVisibility { settings.windowVisibility }
    /// The window buttons and the layout button always show in Compact and
    /// without the cover, and over Showcase's cover while it is hovered. They
    /// stay up while the cover grows or slides in, since its hover sensor
    /// can't see the pointer until the cover reaches it, and while the
    /// show/hide menu is open.
    private var showsTitlebarControls: Bool {
        !visibility.showsCover || artworkIsHovered || fullScreenToolbarIsHovered || layoutMenuIsOpen
            || artworkResize?.showsArtwork == true || layoutResize != nil
    }
    private var showsLayoutControl: Bool { showsTitlebarControls || (!visibility.showsPlayer && !visibility.showsPlaylist) }
    private var heightBelowArtwork: CGFloat { TakesWindowPolicy.heightBelowArtwork(for: visibility) }
    private var windowMinimumSize: CGSize { TakesWindowPolicy.minimumSize(for: visibility) }
    private var minimumHeightWithoutArtwork: CGFloat {
        TakesWindowPolicy.heightBelowArtwork(for: visibility.with(artwork: false))
    }
    private var commandContext: PlaylistCommandContext {
        .init(coordinator: coordinator, presentation: presentation, undoManager: undoManager)
    }
    private var imports: WorkspaceImports { .init(coordinator: coordinator) }

    init(
        coordinator: PlaylistCoordinator,
        persistence: PlaylistPersistenceController,
        appFileOpenRouter: AppFileOpenRouter,
        lastMusicDestination: Binding<MusicPlaylistLibrary.Selection?>,
        usesTemporaryDefaultWindowLayout: Bool = false
    ) {
        self.coordinator = coordinator
        self.persistence = persistence
        self.appFileOpenRouter = appFileOpenRouter
        _lastMusicDestination = lastMusicDestination
        self.usesTemporaryDefaultWindowLayout = usesTemporaryDefaultWindowLayout
        let presentation = PlaylistPresentationState()
        let imports = WorkspaceImports(coordinator: coordinator)
        _presentation = StateObject(wrappedValue: presentation)
        let state = OpenFileCommandState(
            loadStreamingURL: { rawURL, state in
                let destination = state.streamingDestination
                let operationID = UUID()
                let task = Task { @MainActor in
                    do {
                        try await persistence.importStream(from: rawURL, status: { status in
                            await MainActor.run { state.updateStreamingURLStatus(status, id: operationID) }
                        }) { url in
                            await !imports.submit([url], destination: destination, isWorkspaceOwned: true).isEmpty
                        }
                        guard state.isCurrentStreamingURLTask(operationID) else { return }
                        state.finishStreamingURLTask(id: operationID)
                        if let error = coordinator.errorMessage { state.streamingURLStatus = .failed(error) }
                        else { state.dismissStreamingURLPrompt() }
                    } catch is CancellationError {
                        state.finishStreamingURLTask(id: operationID)
                    } catch {
                        state.updateStreamingURLStatus(.failed(error.localizedDescription), id: operationID)
                        state.finishStreamingURLTask(id: operationID)
                    }
                }
                state.registerStreamingURLTask(task, id: operationID)
            },
            loadAppleMusicSelection: {
                let destination = coordinator.captureImportDestination()
                Task { @MainActor in
                    do {
                        let selection = try LibraryTrackSelectionLoader().selectedTracks()
                        await imports.submit(selection.urls, destination: destination)
                        if !selection.failures.isEmpty {
                            coordinator.reportError("\(selection.failures.count) selected Music tracks could not be imported.")
                        }
                    } catch { coordinator.reportError(error.localizedDescription) }
                }
            },
            loadFinderSelection: {
                let destination = coordinator.captureImportDestination()
                Task { @MainActor in
                    do {
                        let urls = try FinderSelectionLoader().selectedAudioFileURLs()
                        await imports.submit(urls, destination: destination)
                    } catch { coordinator.reportError(error.localizedDescription) }
                }
            },
            showActiveTrackInFinder: {
                let version = Self.finderTargetVersion(coordinator: coordinator, presentation: presentation)
                if let version, case let .available(url) = PlaylistWorkspaceStore.resolveFileReference(version.file) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            },
            removeActiveTrack: {
                if coordinator.mode == .playlist {
                    PlaylistCommandContext(coordinator: coordinator, presentation: presentation, undoManager: NSApp.mainWindow?.undoManager).remove()
                } else if let id = coordinator.activeComparisonVersionID {
                    coordinator.removeVersion(id, undoManager: NSApp.mainWindow?.undoManager)
                }
            },
            clearAllTracks: {
                if let id = coordinator.mode.itemID { coordinator.removeItem(id, undoManager: NSApp.mainWindow?.undoManager) }
                else { coordinator.clearPlaylist(undoManager: NSApp.mainWindow?.undoManager) }
            }
        )
        state.captureDestination = { coordinator.captureImportDestination() }
        _openFiles = StateObject(wrappedValue: state)
    }

    var body: some View {
        focusedContent
            .task {
                // SwiftUI keeps this view's state when the window closes and
                // reopens, so the key monitor and open handlers, which stop on
                // disappear, are installed on every appearance.
                setupKeyboard()
                if !didStart {
                    didStart = true
                    await persistence.start()
                    restoreModeHeight()
                }
                configureOpenRouter()
                appFileOpenRouter.mainWindow.windowDidAppear(openFiles: openFiles, playlist: commandContext)
            }
            .task(id: coverVersion?.id) {
                if let coverVersion { artworkStore.load(for: coverVersion) }
            }
            .onChange(of: resolvedCover, initial: true) { _, cover in
                guard let cover else { return }
                if cover.kind == .blind, shownCover.kind != .blind || blindArtwork == nil {
                    blindArtwork = PlaceholderArtwork.pick(.blindListening, after: blindArtwork)
                }
                shownCover = cover
            }
            .task(id: artworkResize) {
                guard let resize = artworkResize, let mainWindow else { return }
                await TakesWindowPolicy.resizeForVisibility(
                    mainWindow, to: resize.targetFrame, minimumHeight: minimumHeightWithoutArtwork, animate: !reduceMotion
                )
                guard !Task.isCancelled, artworkResize == resize else { return }
                artworkResize = nil
                updateWindowMinimumSize()
                // A screen-clamped toggle changes the height beyond the cover's.
                storePlaylistHeight()
            }
            .task(id: regionResize?.id) { await animateRegionResize() }
            .task(id: layoutResize?.id) { await animateLayoutResize() }
            .onChange(of: contentFitKey) { old, new in scheduleContentFit(from: old, to: new) }
            .onChange(of: coordinator.workspace.items.map { [$0.id] + $0.versions.map(\.id) }) { _, _ in
                presentation.prune(in: coordinator.workspace)
            }
            .onChange(of: isComparison) { wasComparison, _ in
                switchModeHeight(wasComparison: wasComparison)
                refreshTextInputFocus()
            }
            .onChange(of: visibility.showsPlaylist) { _, _ in refreshTextInputFocus() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndLiveResizeNotification)) { notification in
                guard notification.object as? NSWindow === mainWindow else { return }
                if visibility.showsPlaylist { storePlaylistHeight() }
                else { applyModeHeight() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { notification in
                guard let mainWindow, notification.object as? NSWindow === mainWindow else { return }
                isFullScreen = true
                // macOS fades them from here on.
                WindowButtonOpacity.apply(1, to: mainWindow)
                FullScreenToolbar.hideBackground(of: mainWindow)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { notification in
                guard let mainWindow, notification.object as? NSWindow === mainWindow else { return }
                configureFullScreenToolbar(of: mainWindow)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { notification in
                if notification.object as? NSWindow === mainWindow { fullScreenToolbar.stopTracking() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { notification in
                guard notification.object as? NSWindow === mainWindow else { return }
                isFullScreen = false
                updateWindowMinimumSize()
                if !visibility.showsPlaylist { applyModeHeight() }
            }
            .onChange(of: settings.appearanceTheme, initial: true) { _, theme in NSApp.appearance = theme.nsAppearance }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
                guard let mainWindow, notification.object as? NSWindow === mainWindow else { return }
                mainWindowIsKey = true
                refreshTextInputFocus()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
                if notification.object as? NSWindow === mainWindow { mainWindowIsKey = false }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { notification in
                guard let mainWindow, notification.object as? NSWindow === mainWindow else { return }
                refreshTextInputFocus()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSControl.textDidBeginEditingNotification)) { notification in
                guard isWorkspaceTextEditingNotification(notification) else { return }
                textInputIsFocused = true
            }
            .onReceive(NotificationCenter.default.publisher(for: NSControl.textDidEndEditingNotification)) { notification in
                guard isWorkspaceTextEditingNotification(notification) else { return }
                refreshTextInputFocus()
            }
            .onDisappear {
                keyMonitor?.stop()
                appFileOpenRouter.detachHandlers()
                appFileOpenRouter.mainWindow.windowDidDisappear()
            }
    }

    private var windowContent: some View {
        GeometryReader { proxy in
            let fraction = artworkResize?.fraction(at: proxy.size.height) ?? (visibility.showsArtwork ? 1 : 0)
            let playerFraction = regionResize?.playerFraction(at: proxy.size.height)
            let coverHeight = artworkResize?.coverHeight ?? regionResize?.coverHeight(at: playerFraction)
                ?? coverHeight(in: proxy.size)
            let morph = layoutResize?.morph(at: proxy.size.height)
            let cover = coverPlacement(in: proxy.size, coverHeight: coverHeight, artworkFraction: fraction, morph: morph)
            workspaceContent(artworkFraction: fraction, cover: cover)
                .environment(\.layoutMorph, morph)
                .environment(\.playerReveal, regionResize?.player.flatMap { player in
                    playerFraction.map { PlayerReveal(height: player.playerHeight, visibleHeight: player.playerHeight * $0) }
                })
        }
            .frame(minWidth: TakesWindowPolicy.minimumWidth,
                   minHeight: (artworkResize != nil ? minimumHeightWithoutArtwork
                       : regionResize?.minimumHeight ?? layoutResize?.minimumHeight ?? windowMinimumSize.height)
                       - TakesWindowPolicy.toolbarHeight)
            .ignoresSafeArea(.container, edges: .top)
            .background(WindowBackground().ignoresSafeArea())
            .background {
                MainWindowConfigurationView { window in configureWindow(window) }
            }
            .background {
                WindowButtonOpacity(window: isFullScreen ? nil : mainWindow, opacity: showsTitlebarControls ? 1 : 0)
                    .animation(.easeOut(duration: TakesWindowPolicy.titlebarControlsFadeDuration), value: showsTitlebarControls)
            }
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.size.width - CompactHeaderMetrics.height >= CompactHeaderMetrics.minimumToolbarWidthForSideButtons
            } action: { hasToolbarRoomBesideCover = $0 }
            .toolbar {
                WorkspaceToolbar(
                    coordinator: coordinator, visibility: visibility, showsLayoutControl: showsLayoutControl,
                    hasRoomForSideButtons: !visibility.showsArtwork || hasToolbarRoomBesideCover,
                    windowIsActive: mainWindowIsKey, isEnabled: persistence.restorationComplete,
                    isMenuOpen: $layoutMenuIsOpen, switchLayout: switchLayout, toggle: toggleVisibility
                )
            }
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .environment(\.transportAppearance, settings.transportAppearance)
            .overlay {
                if !mainWindowIsKey { InactiveWindowInteractionShield(window: mainWindow).ignoresSafeArea() }
            }
            .environment(\.isFileDropTargeted, isDropTargeted)
            .onDrop(of: WorkspaceDrop.registeredTypes, delegate: WorkspaceFileDropDelegate(
                isTargeted: $isDropTargeted, perform: importProviders
            ))
            // Drops on the toolbar go to the content behind it.
            .ignoresSafeArea(.container, edges: .top)
    }

    private var presentedContent: some View {
        withVersionLimitAlert(windowContent, isActive: !openFiles.isPromptingForStreamingURL)
            // Open and Locate share one importer. SwiftUI resets its presentation
            // binding before calling back, so keep the request until then.
            .onChange(of: hasFileDialogRequest) { _, requested in
                isFileDialogPresented = requested
            }
            .fileImporter(
                isPresented: $isFileDialogPresented,
                allowedContentTypes: [.audio],
                allowsMultipleSelection: presentation.locateVersionID == nil,
                onCompletion: handleFileDialogResult,
                onCancellation: clearFileDialogRequest
            )
            .fileDialogMessage(Text(locateFileMessage))
            .fileDialogConfirmationLabel(Text(presentation.locateVersionID == nil ? "Open" : "Locate"))
            .sheet(isPresented: $openFiles.isPromptingForStreamingURL) {
                withVersionLimitAlert(streamingSheet, isActive: true)
            }
            .sheet(item: $presentation.musicPlaylistRequest, onDismiss: refreshTextInputFocus) { request in
                MusicPlaylistSheet(request: request, lastDestination: $lastMusicDestination)
            }
            .alert("Some Files Couldn’t Be Moved", isPresented: Binding(
                get: { !coordinator.rejectedFileMoveFailures.isEmpty },
                set: { if !$0 { coordinator.dismissRejectedFileMoveFailures() } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                let failures = coordinator.rejectedFileMoveFailures
                let details = failures.prefix(5).map { "\($0.fileName) — \($0.message)" }
                let more = failures.count > 5 ? ["And \(failures.count - 5) more."] : []
                Text((details + more).joined(separator: "\n"))
            }
    }

    private func withVersionLimitAlert(_ content: some View, isActive: Bool) -> some View {
        content.alert(
            "Too Many Versions",
            isPresented: Binding(
                get: { isActive && coordinator.versionLimitAlert != nil },
                set: { if isActive && !$0 { coordinator.dismissVersionLimitAlert() } }
            ),
            presenting: coordinator.versionLimitAlert
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { alert in
            Text(alert.message)
        }
    }

    private var hasFileDialogRequest: Bool {
        openFiles.isImportingTracks || presentation.locateVersionID != nil
    }

    private func handleFileDialogResult(_ result: Result<[URL], Error>) {
        let versionID = presentation.locateVersionID
        let destination = openFiles.importDestination
        clearFileDialogRequest()
        guard case let .success(urls) = result else { return }
        if let versionID {
            guard let url = urls.first else { return }
            Task { await coordinator.locateFile(versionID: versionID, url: url) }
        } else {
            Task { await imports.submit(urls, destination: destination, undoManager: undoManager) }
        }
    }

    private func clearFileDialogRequest() {
        presentation.locateVersionID = nil
        openFiles.dismissOpenDialog()
        refreshTextInputFocus()
    }

    private var locateFileMessage: String {
        guard let version = coordinator.workspace.allVersions.first(where: { $0.id == presentation.locateVersionID }) else { return "" }
        return "Locate “\(version.file.storedURL.lastPathComponent)”"
    }

    private var focusedContent: some View {
        presentedContent
            .focusedSceneValue(\.openFileCommandState, persistence.restorationComplete ? openFiles : nil)
            .focusedSceneValue(\.playlistCommandContext, isComparison ? nil : commandContext)
            .focusedSceneValue(\.playlistOrganizationAvailability,
                               canUseShortcuts ? PlaylistOrganizationAvailability(commandContext) : nil)
            .focusedSceneValue(\.canShowActiveTrackInFinder,
                               Self.finderTargetVersion(coordinator: coordinator, presentation: presentation) != nil)
            .focusedSceneValue(\.canRemoveActiveTrack, isComparison ? controller.session.activeTrackID != nil : commandContext.canRemove)
            .focusedSceneValue(\.canClearTracks, !coordinator.workspace.items.isEmpty)
            .focusedSceneValue(\.canUseGlobalMenuShortcuts, canUseShortcuts)
            .focusedSceneValue(\.canDeselect, canUseShortcuts
                               && (isComparison ? controller.session.loopRegion != nil : !presentation.selection.isEmpty))
            .focusedSceneValue(\.mainWindowCommandState, MainWindowCommandState(
                resetWindowSizing: { resetWindowSize() },
                visibility: visibility,
                toggleVisibility: { toggleVisibility($0) },
                switchLayout: { switchLayout() }
            ))
    }

    /// Menu shortcuts: off while text is being edited, so a plain-key
    /// equivalent like Space can't take keystrokes from a text field.
    private var canUseShortcuts: Bool { shortcutsAreAvailable && !textInputIsFocused }

    /// Everything but text editing, which the key monitor reads from the
    /// first responder at each key press instead.
    private var shortcutsAreAvailable: Bool {
        persistence.restorationComplete && !openFiles.isPromptingForStreamingURL && !hasFileDialogRequest
            && presentation.musicPlaylistRequest == nil
    }

    /// Where the cover goes. During a layout change it moves and scales from
    /// one layout's place to the other's.
    private func coverPlacement(
        in size: CGSize, coverHeight: CGFloat, artworkFraction: CGFloat, morph: LayoutMorph?
    ) -> CoverPlacement {
        guard let morph, let layoutResize else {
            return CoverPlacement(visibility, windowWidth: size.width, showcaseHeight: coverHeight, showcaseFraction: artworkFraction)
        }
        func end(_ visibility: WorkspaceVisibility, _ windowSize: CGSize) -> CoverPlacement {
            let height = visibility.showsCover ? self.coverHeight(in: windowSize, for: visibility) : size.width
            return CoverPlacement(visibility, windowWidth: size.width, showcaseHeight: height,
                                  showcaseFraction: visibility.showsCover ? 1 : 0)
        }
        return CoverPlacement(from: end(morph.from, layoutResize.fromFrame.size),
                              to: end(morph.to, layoutResize.toFrame.size), morph: morph)
    }

    private func workspaceContent(artworkFraction: CGFloat, cover: CoverPlacement) -> some View {
        let animateClampedCover = artworkResize?.followsWindow == false && !reduceMotion
        return VStack(spacing: 0) {
            // Showcase's cover takes this space; the cover itself is the
            // overlay below, one view in both layouts.
            Color.clear
                .frame(height: cover.reservedHeight)
                .allowsHitTesting(false)
            if !bannerSitsAtTheBottom { persistenceBanner }
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    playlistSurface
                        .frame(width: isComparison ? retainedPlaylistSize.width : proxy.size.width,
                               height: isComparison ? retainedPlaylistSize.height : proxy.size.height, alignment: .topLeading)
                        .opacity(isComparison ? 0 : 1)
                        .allowsHitTesting(!isComparison)
                        // Takes its controls out of the Tab loop while compare covers it.
                        .disabled(isComparison)
                        .accessibilityHidden(isComparison)
                    if isComparison {
                        ContentView(
                            coordinator: coordinator,
                            openFileCommandState: openFiles,
                            mainWindow: mainWindow,
                            mainWindowIsKey: mainWindowIsKey,
                            windowIsDropTargeted: isDropTargeted,
                            importProviders: importProviders,
                            locateVersion: { presentation.locateVersionID = $0 }
                        )
                            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                            .transition(.opacity)
                            .zIndex(1)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .clipped()
                .animation(reduceMotion || !persistence.restorationComplete ? nil : .easeInOut(duration: 0.20),
                           value: isComparison)
                .onChange(of: proxy.size, initial: true) { _, size in
                    if !isComparison && size.width > 0 && size.height > 0 { retainedPlaylistSize = size }
                }
            }
            .overlay { if visibility.showsPlaylist { loadingOverlay } }
            .disabled(!persistence.restorationComplete)
            .geometryGroup()
        }
        // In Showcase the closed cover waits above the top edge, and its
        // bottom edge travels with the transport as it opens and closes.
        .overlay(alignment: .topLeading) {
            artworkCover
                .frame(width: cover.rect.width, height: cover.rect.height)
                .componentDebugLabel("Cover", enabled: settings.showsComponentDebugLabels && visibility.showsArtwork)
                .overlay {
                    if visibility.showsArtwork {
                        HoverSensor(trackingActivity: .activeAlways) { artworkIsHovered = $0 }
                    }
                }
                .clipped()
                .contentShape(Rectangle())
                .allowsHitTesting(visibility.showsArtwork)
                .accessibilityHidden(!visibility.showsArtwork)
                .accessibilityActions {
                    if visibility.showsArtwork && visibility.canToggle(.artwork) {
                        Button("Hide Artwork") { toggleVisibility(.artwork) }
                    }
                }
                .geometryGroup()
                .offset(x: cover.rect.minX, y: cover.rect.minY)
        }
        .overlay { if !visibility.showsPlaylist { loadingOverlay } }
        .overlay(alignment: .bottom) { if bannerSitsAtTheBottom { persistenceBanner } }
        .environment(\.controlBarTopPadding, TakesWindowPolicy.controlBarTopPadding(artworkFraction: artworkFraction))
        .animation(animateClampedCover ? .easeInOut(duration: TakesWindowPolicy.visibilityResizeDuration) : nil,
                   value: visibility.showsArtwork)
    }

    private var artworkCover: some View {
        artworkCoverView
            .overlay { FileDropShade() }
            .overlay(alignment: .bottom) {
                if !visibility.showsPlayer && artworkIsHovered {
                    HStack(spacing: 7) {
                        if visibility.layout == .compact {
                            // The small cover has room for Play alone.
                            TransportPlayButton(coordinator: coordinator, size: .mini)
                        } else if isComparison {
                            let buttons = CompareTransportButtons(
                                coordinator: coordinator, showsDebugLabels: settings.showsComponentDebugLabels
                            )
                            buttons.center(size: .mini)
                        } else {
                            BasicTransportButtons(coordinator: coordinator, size: .mini)
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(ArtworkControlsBackground())
                    .padding(.bottom, 10)
                    .windowActivityAppearance(isActive: mainWindowIsKey)
                    .disabled(!persistence.restorationComplete)
                }
            }
    }

    private var artworkCoverView: ArtworkCoverView {
        var view = ArtworkCoverView(cover: shownCover.artwork, placeholder: coverPlaceholder,
                                    showsTitlebarControls: visibility.showsCover && showsLayoutControl)
        if visibility.showsArtwork, !isComparison, !reduceMotion {
            view.transitionStyle = settings.trackChangeAnimation
            view.navigation = coordinator.artworkNavigation
        }
        return view
    }

    /// Without the playlist there is no room above it, and in Compact the
    /// banner would come between the header and its cover.
    private var bannerSitsAtTheBottom: Bool { !visibility.showsPlaylist || visibility.layout == .compact }

    @ViewBuilder
    private var persistenceBanner: some View {
        if let error = persistence.errorMessage {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                Text(error).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                if persistence.recoveryAvailable {
                    Button("Use Recovered Playlist") { Task { await persistence.acceptRecoveredWorkspace() } }
                } else if !persistence.savesEnabled {
                    Button("Retry") { Task { await persistence.retryRestoration() } }
                } else {
                    Button("Dismiss") { persistence.dismissError() }
                }
            }
            .padding(12)
            .background(.background)
        }
    }

    @ViewBuilder
    private var loadingOverlay: some View {
        if !persistence.restorationComplete {
            ProgressView("Restoring Playlist…").padding(24).background(.regularMaterial)
        } else if coordinator.isLoading {
            VStack(spacing: 12) {
                ProgressView("Importing tracks…")
                Button("Cancel Import") { coordinator.cancelCurrentImports() }
            }
            .padding(24)
            .background(.regularMaterial)
        }
    }

    private var playlistSurface: some View {
        VStack(spacing: 0) {
            WorkspacePlayer(isShown: visibility.showsControlBar) {
                PlaylistTransportView(coordinator: coordinator)
                    .windowActivityAppearance(isActive: mainWindowIsKey)
            }
            if visibility.showsPlaylist {
                ControlBarDivider()
                    .windowActivityAppearance(isActive: mainWindowIsKey)
                PlaylistView(coordinator: coordinator, presentation: presentation, openFiles: openFiles,
                             artworkStore: artworkStore, isDropTargeted: isDropTargeted)
                    .windowActivityAppearance(isActive: mainWindowIsKey)
                    .overlay { FileImportHighlight(isTargeted: isDropTargeted) }
                PlaylistBottomBar(coordinator: coordinator, presentation: presentation, openFiles: openFiles, undoManager: undoManager)
                    .componentDebugLabel("Bottom Bar", enabled: settings.showsComponentDebugLabels)
                    .windowActivityAppearance(isActive: mainWindowIsKey)
            }
        }
    }

    private var streamingSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Open Streaming URL").font(.headline)
            TextField("Apple Music, Spotify, or YouTube URL", text: $openFiles.streamingURLText)
                .textFieldStyle(.roundedBorder).disabled(openFiles.streamingURLStatus.isWorking)
                .onSubmit { openFiles.submitStreamingURL() }
            if let status = openFiles.streamingURLStatus.message {
                HStack {
                    if openFiles.streamingURLStatus.isWorking { ProgressView().controlSize(.small) }
                    Text(status).font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { openFiles.dismissStreamingURLPrompt() }.keyboardShortcut(.cancelAction)
                Button("Open") { openFiles.submitStreamingURL() }.keyboardShortcut(.defaultAction)
                    .disabled(openFiles.streamingURLStatus.isWorking || openFiles.streamingURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(20).frame(width: 440)
    }

    private static func finderTargetVersion(
        coordinator: PlaylistCoordinator, presentation: PlaylistPresentationState
    ) -> PlaylistVersion? {
        if let itemID = coordinator.mode.itemID {
            let session = coordinator.controller.session
            guard !session.isBlindListeningModeEnabled,
                  let activeTrack = session.activeTrack, !activeTrack.loadedTrack.isMissing else { return nil }
            return coordinator.workspace.items.first { $0.id == itemID }?
                .versions.first { $0.id == activeTrack.id }
        }
        guard presentation.selection.count == 1, let row = presentation.selection.first else { return nil }
        let items = coordinator.workspace.items
        switch row {
        case let .item(id):
            return items.first { $0.id == id }?.keyVersion
        case let .version(id):
            return items.lazy.flatMap(\.versions).first { $0.id == id }
        }
    }

    private func configureOpenRouter() {
        let openWindow = openWindow
        appFileOpenRouter.mainWindow.openWindow = { openWindow(id: TakesWindowPolicy.mainWindowID) }
        appFileOpenRouter.setHandler { urls, destination in
            let previous = externalOpenTask
            externalOpenTask = Task { @MainActor in
                await previous?.value
                await submitExternalAudio(urls, destination: destination, undoManager: undoManager)
            }
        }
        appFileOpenRouter.setStreamingURLHandler { urls in
            let previous = externalOpenTask
            externalOpenTask = Task { @MainActor in
                await previous?.value
                for rawURL in urls {
                    do {
                        try await persistence.importStream(from: rawURL) { url in
                            await !imports.submit(
                                [url], destination: .playlist, isWorkspaceOwned: true,
                                undoManager: undoManager
                            ).isEmpty
                        }
                    } catch { coordinator.reportError(error.localizedDescription) }
                }
            }
        }
    }

    private func importProviders(_ providers: [NSItemProvider]) -> Bool {
        // Internal comparison drags carry a file URL for dragging out to Finder.
        // Their private marker takes precedence over the external-file flavor.
        // Playlist row drags carry one too, and are handled by the playlist table.
        let internalTypes = [TrackReorderDrag.contentType.identifier, PlaylistItemDrag.type.identifier]
        guard !providers.contains(where: { provider in
            internalTypes.contains(where: provider.hasItemConformingToTypeIdentifier)
        }) else { return false }
        let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !files.isEmpty, persistence.restorationComplete else { return false }
        let destination: PlaylistImportDestination = NSEvent.modifierFlags.contains(.shift)
            ? .newComparison : coordinator.captureImportDestination()
        let undoManager = undoManager ?? mainWindow?.undoManager
        Task { @MainActor in
            var urls: [URL] = []
            for provider in files {
                let url: URL? = await withCheckedContinuation { continuation in
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { value, _ in
                        let url: URL?
                        if let value = value as? URL { url = value }
                        else if let data = value as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                        else if let text = value as? String { url = URL(string: text) }
                        else { url = nil }
                        continuation.resume(returning: url)
                    }
                }
                if let url { urls.append(url) }
            }
            await submitExternalAudio(
                AppOpenedURLResolver.audioFileURLs(from: urls), destination: destination,
                undoManager: undoManager
            )
        }
        return true
    }

    private func submitExternalAudio(
        _ urls: [URL], destination: PlaylistImportDestination, undoManager: UndoManager?
    ) async {
        let importedIDs = await imports.submit(urls, destination: destination, undoManager: undoManager)
        if destination == .newComparison,
           let itemID = importedIDs.first,
           coordinator.mode.itemID == itemID,
           !visibility.showsPlaylist {
            toggleVisibility(.playlist)
        }
    }

    private func toggleVisibility(_ region: WorkspaceVisibility.Region) {
        let previous = visibility
        guard previous.canToggle(region) else { return }
        var updated = previous
        updated.toggle(region)
        finishLayoutResize()
        switch (previous.layout, region) {
        case (.showcase, .artwork):
            finishRegionResize()
            setArtworkVisibility(updated)
            return
        case (.compact, .artwork), (.compact, .player):
            // The bar keeps its height, so the window does too.
            withAnimation(reduceMotion ? nil : .easeInOut(duration: TakesWindowPolicy.visibilityResizeDuration)) {
                settings.windowVisibility = updated
            }
            return
        case (.showcase, .player), (_, .playlist):
            break
        }
        finishArtworkResize()
        var player = region == .player ? regionResize?.player : nil
        if player == nil { finishRegionResize() }
        if region == .playlist && previous.showsPlaylist { storePlaylistHeight() }
        let previousMinimumHeight = windowMinimumSize.height
        let previousCoverHeight = mainWindow.map { coverHeight(in: $0.frame.size) }
        settings.windowVisibility = updated
        guard let mainWindow else {
            regionResize = nil
            return
        }
        let playerHeight = TakesWindowPolicy.playerHeightWithoutDivider(for: updated)
        let frame: CGRect?
        if mainWindow.styleMask.contains(.fullScreen) {
            frame = nil
        } else if var reversing = player {
            // Keep the original endpoints, including any screen clamping.
            reversing.showsPlayer = updated.showsPlayer
            player = reversing
            frame = reversing.targetFrame == mainWindow.frame ? nil : reversing.targetFrame
        } else if region == .player && updated.showsPlaylist {
            frame = frameSettingHeight(
                mainWindow.frame.height + (updated.showsPlayer ? playerHeight : -playerHeight), for: mainWindow
            )
        } else {
            frame = modeHeightFrame(useDefaultPlaylistHeight: true)
        }
        guard !reduceMotion, frame != nil || region == .player else {
            regionResize = nil
            updateWindowMinimumSize()
            if let frame { mainWindow.setFrame(frame, display: true) }
            return
        }
        if region == .player, player == nil {
            player = .init(
                from: mainWindow.frame, to: frame ?? mainWindow.frame,
                playerHeight: playerHeight, showsPlayer: updated.showsPlayer
            )
        }
        // Allow the heights between both layouts while the window travels.
        regionResize = RegionResize(
            frame: frame,
            finalCoverHeight: coverHeight(in: (frame ?? mainWindow.frame).size),
            initialCoverHeight: frame == nil ? previousCoverHeight : nil,
            minimumHeight: min(previousMinimumHeight, windowMinimumSize.height),
            player: player,
            fallbackPlayerFraction: previous.showsPlayer ? 1 : 0
        )
    }

    /// The window changes height by what the cover and the bar gain or lose,
    /// and both follow it (`LayoutMorph`).
    private func switchLayout() {
        finishArtworkResize()
        finishRegionResize()
        finishLayoutResize()
        let previous = visibility
        var updated = previous
        updated.setLayout(previous.layout.other)
        settings.windowVisibility = updated
        guard let mainWindow else { return }
        let frame = mainWindow.frame
        let target = mainWindow.styleMask.contains(.fullScreen) ? frame : TakesWindowPolicy.frameChangingHeader(
            currentFrame: frame, from: previous, to: updated, visibleFrame: TakesWindowPolicy.visibleFrame(for: mainWindow)
        )
        guard !reduceMotion else {
            updateWindowMinimumSize()
            if target != frame { mainWindow.setFrame(target, display: true) }
            storePlaylistHeight()
            return
        }
        layoutResize = LayoutResize(from: previous, to: updated, fromFrame: frame, toFrame: target)
    }

    private func animateLayoutResize() async {
        guard let resize = layoutResize, let mainWindow else { return }
        if resize.followsWindow {
            await TakesWindowPolicy.resizeForVisibility(
                mainWindow, to: resize.toFrame, minimumHeight: resize.minimumHeight, animate: true
            )
        } else {
            // Full-screen, or the screen leaves no height to travel.
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withAnimation(.easeInOut(duration: TakesWindowPolicy.visibilityResizeDuration)) {
                    layoutResize?.fallbackProgress = 1
                } completion: {
                    continuation.resume()
                }
            }
        }
        guard !Task.isCancelled, layoutResize?.id == resize.id else { return }
        layoutResize = nil
        updateWindowMinimumSize()
        // A screen-clamped change resizes the playlist too.
        storePlaylistHeight()
    }

    private func finishLayoutResize() {
        guard let resize = layoutResize else { return }
        layoutResize = nil
        if let mainWindow, !mainWindow.styleMask.contains(.fullScreen) { mainWindow.setFrame(resize.toFrame, display: true) }
        updateWindowMinimumSize()
    }

    private struct LayoutResize {
        let id = UUID()
        let from: WorkspaceVisibility
        let to: WorkspaceVisibility
        let fromFrame: CGRect
        let toFrame: CGRect
        var fallbackProgress: CGFloat = 0

        init(from: WorkspaceVisibility, to: WorkspaceVisibility, fromFrame: CGRect, toFrame: CGRect) {
            self.from = from
            self.to = to
            self.fromFrame = fromFrame
            self.toFrame = toFrame
        }

        private var travel: CGFloat { toFrame.height - fromFrame.height }
        var followsWindow: Bool { abs(travel) > 1 }
        /// Allows every height on the way.
        var minimumHeight: CGFloat {
            min(TakesWindowPolicy.minimumSize(for: from).height, TakesWindowPolicy.minimumSize(for: to).height)
        }

        func morph(at windowHeight: CGFloat) -> LayoutMorph {
            let progress = followsWindow ? min(max((windowHeight - fromFrame.height) / travel, 0), 1) : fallbackProgress
            return LayoutMorph(from: from, to: to, progress: progress)
        }
    }

    private func animateRegionResize() async {
        guard let resize = regionResize, let mainWindow else { return }
        if let frame = resize.frame {
            await TakesWindowPolicy.resizeForVisibility(
                mainWindow, to: frame, minimumHeight: resize.minimumHeight, animate: !reduceMotion
            )
        } else if let player = resize.player, player.fraction(at: mainWindow.frame.height) == nil {
            // Full-screen or screen-clamped: reveal the bar in the space
            // available when there is no window height change to follow.
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withAnimation(.easeInOut(duration: TakesWindowPolicy.visibilityResizeDuration)) {
                    regionResize?.fallbackPlayerFraction = player.showsPlayer ? 1 : 0
                } completion: {
                    continuation.resume()
                }
            }
        }
        guard !Task.isCancelled, regionResize?.id == resize.id else { return }
        regionResize = nil
        updateWindowMinimumSize()
    }

    private func finishRegionResize() {
        guard let resize = regionResize else { return }
        regionResize = nil
        if let frame = resize.frame { mainWindow?.setFrame(frame, display: true) }
        updateWindowMinimumSize()
    }

    private struct RegionResize {
        let id = UUID()
        let frame: CGRect?
        let finalCoverHeight: CGFloat
        let initialCoverHeight: CGFloat?
        let minimumHeight: CGFloat
        let player: TakesWindowPolicy.PlayerResize?
        var fallbackPlayerFraction: CGFloat

        func playerFraction(at windowHeight: CGFloat) -> CGFloat? {
            player.map { $0.fraction(at: windowHeight) ?? fallbackPlayerFraction }
        }

        func coverHeight(at playerFraction: CGFloat?) -> CGFloat {
            guard let initialCoverHeight, let player, let playerFraction else { return finalCoverHeight }
            let progress = player.showsPlayer ? playerFraction : 1 - playerFraction
            return initialCoverHeight + (finalCoverHeight - initialCoverHeight) * progress
        }
    }

    /// Showcase's cover height in a window of this size.
    private func coverHeight(in size: CGSize) -> CGFloat { coverHeight(in: size, for: visibility) }

    private func coverHeight(in size: CGSize, for visibility: WorkspaceVisibility) -> CGFloat {
        let reserved = TakesWindowPolicy.heightBelowArtwork(for: visibility)
        return reserved == 0 ? size.height : TakesWindowPolicy.artworkHeight(in: size, reserving: reserved)
    }

    private func setArtworkVisibility(_ updated: WorkspaceVisibility) {
        let showsArtwork = updated.showsArtwork
        if artworkResize != nil {
            // Keep both endpoints, including screen clamping, on reversal.
            artworkResize?.showsArtwork = showsArtwork
        } else if let mainWindow, !mainWindow.styleMask.contains(.fullScreen) {
            artworkResize = .init(
                from: mainWindow.frame, showsArtwork: showsArtwork, visibleFrame: TakesWindowPolicy.visibleFrame(for: mainWindow),
                heightBelowArtwork: TakesWindowPolicy.heightBelowArtwork(for: updated.with(artwork: true)),
                hiddenMinimumHeight: minimumHeightWithoutArtwork
            )
        }
        if !showsArtwork { artworkIsHovered = false }
        settings.windowVisibility = updated
    }

    private func finishArtworkResize() {
        guard let resize = artworkResize, let mainWindow else { return }
        artworkResize = nil
        mainWindow.setFrame(resize.targetFrame, display: true)
    }

    private func updateWindowMinimumSize() {
        guard let mainWindow, artworkResize == nil, regionResize == nil, layoutResize == nil, !mainWindow.styleMask.contains(.fullScreen) else { return }
        mainWindow.minSize = windowMinimumSize
    }

    private func isWorkspaceTextEditingNotification(_ notification: Notification) -> Bool {
        guard let mainWindow, mainWindow.attachedSheet == nil,
              let control = notification.object as? NSControl else { return false }
        return control.window === mainWindow
    }

    private func refreshTextInputFocus() {
        // Let AppKit restore the workspace responder after dismissing a sheet
        // or tearing down a field that was being edited.
        DispatchQueue.main.async {
            guard let mainWindow else { return }
            textInputIsFocused = !GlobalShortcutFocusPolicy.shouldHandleGlobalShortcut(firstResponder: mainWindow.firstResponder)
        }
    }

    private func configureWindow(_ window: NSWindow) {
        mainWindow = window
        mainWindowIsKey = window.isKeyWindow
        guard !didConfigure else { return }
        didConfigure = true
        isFullScreen = window.styleMask.contains(.fullScreen)
        TakesWindowPolicy.configureMainWindow(
            window,
            visibility: visibility,
            resetsLayoutForLaunch: usesTemporaryDefaultWindowLayout
        )
        if isFullScreen { configureFullScreenToolbar(of: window) }
    }

    private func configureFullScreenToolbar(of window: NSWindow) {
        FullScreenToolbar.hideBackground(of: window)
        fullScreenToolbar.trackHover(over: window) { fullScreenToolbarIsHovered = $0 }
    }

    /// The version whose cover the window shows: in playlist mode the playing
    /// (or current) version, as the readout shows. In comparison the cover
    /// follows the audible version, or shows the Blind Listening artwork in
    /// Blind Listening Mode.
    private var coverVersion: PlaylistVersion? {
        guard let itemID = coordinator.mode.itemID ?? coordinator.currentItemID,
              let item = coordinator.workspace.items.first(where: { $0.id == itemID }) else { return nil }
        if coordinator.mode.itemID == nil {
            return CoverVersionRule.playlist(item: item, currentVersionID: coordinator.currentVersionID)
        }
        let session = controller.session
        return CoverVersionRule.comparison(
            item: item,
            audibleVersionID: session.activeTrackID,
            isBlind: session.isBlindListeningModeEnabled
        )
    }

    // MARK: Mode heights

    /// Store the expanded playlist height, normalized for the layout.
    private func storePlaylistHeight(wasComparison: Bool? = nil) {
        guard !(wasComparison ?? isComparison), visibility.showsPlaylist, let mainWindow, artworkResize == nil, layoutResize == nil,
              !mainWindow.styleMask.contains(.fullScreen), persistence.restorationComplete else { return }
        TakesWindowPolicy.storePlaylistHeight(mainWindow.frame.size, for: visibility)
    }

    /// Entering compare stores the playlist's height and sizes the window to
    /// the item's lanes; leaving restores the playlist's height. The window
    /// still has the old mode's frame here, as the mode has only just changed.
    private func switchModeHeight(wasComparison: Bool) {
        guard persistence.restorationComplete else { return }
        finishArtworkResize()
        finishLayoutResize()
        storePlaylistHeight(wasComparison: wasComparison)
        updateWindowMinimumSize()
        applyModeHeight()
    }

    /// Help ▸ Debug ▸ Reset Window Size: Showcase's artwork on, the default width, and
    /// the mode's height (the playlist's default, which it then remembers,
    /// or compare's fit to its lanes).
    private func resetWindowSize() {
        guard let mainWindow, !mainWindow.styleMask.contains(.fullScreen) else { return }
        finishArtworkResize()
        finishLayoutResize()
        if visibility.layout == .showcase, !visibility.showsArtwork { settings.windowVisibility.toggle(.artwork) }
        updateWindowMinimumSize()
        let height = isComparison && visibility.showsPlaylist
            ? compareFittingHeight(width: TakesWindowPolicy.defaultWidth)
            : visibility.showsPlaylist ? TakesWindowPolicy.defaultSize(for: visibility).height
                : heightWithoutPlaylist(width: TakesWindowPolicy.defaultWidth)
        let frame = TakesWindowPolicy.frameResettingSize(
            currentFrame: mainWindow.frame, height: height, visibleFrame: TakesWindowPolicy.visibleFrame(for: mainWindow)
        )
        if frame != mainWindow.frame { mainWindow.setFrame(frame, display: true, animate: !reduceMotion) }
        if !isComparison { storePlaylistHeight() }
    }

    /// At launch the autosaved frame is whichever mode was on screen at
    /// quit; give the restored mode its height.
    private func restoreModeHeight() {
        updateWindowMinimumSize()
        guard !usesTemporaryDefaultWindowLayout else { return }
        applyModeHeight(animate: false)
    }

    private func applyModeHeight(useDefaultPlaylistHeight: Bool = false, animate: Bool = true) {
        guard regionResize == nil, let mainWindow,
              let frame = modeHeightFrame(useDefaultPlaylistHeight: useDefaultPlaylistHeight) else { return }
        mainWindow.setFrame(frame, display: true, animate: animate && !reduceMotion)
    }

    /// The window frame `applyModeHeight` resizes to.
    private func modeHeightFrame(useDefaultPlaylistHeight: Bool) -> CGRect? {
        guard let mainWindow, artworkResize == nil, layoutResize == nil, !mainWindow.styleMask.contains(.fullScreen) else { return nil }
        let width = mainWindow.frame.width
        let height: CGFloat
        if !visibility.showsPlaylist {
            height = heightWithoutPlaylist(width: width)
        } else if isComparison {
            height = compareFittingHeight(width: width)
        } else {
            let defaultHeight = useDefaultPlaylistHeight ? TakesWindowPolicy.defaultHeight(showsArtwork: false) : nil
            guard let stored = TakesWindowPolicy.storedPlaylistHeight() ?? defaultHeight else { return nil }
            height = TakesWindowPolicy.playlistHeight(restoring: stored, for: visibility, width: width)
        }
        return frameSettingHeight(height, for: mainWindow)
    }

    private func heightWithoutPlaylist(width: CGFloat) -> CGFloat {
        heightBelowArtwork + (visibility.showsCover ? width : 0)
    }

    private func compareFittingHeight(width: CGFloat) -> CGFloat {
        TakesWindowPolicy.compareFittingHeight(laneCount: contentFitKey.trackCount, for: visibility, width: width)
    }

    private func frameSettingHeight(_ height: CGFloat, for window: NSWindow) -> CGRect? {
        TakesWindowPolicy.frameSettingHeight(
            height, minimum: windowMinimumSize.height,
            currentFrame: window.frame, visibleFrame: TakesWindowPolicy.visibleFrame(for: window)
        )
    }

    // MARK: Fitting the window to its tracks

    /// What `TakesWindowPolicy.frameFittingContent` follows: the playlist's
    /// tracks, or the compared item's versions (its lanes).
    private struct ContentFitKey: Equatable {
        var mode: PlaylistCoordinator.Mode
        var trackCount: Int
    }

    private var contentFitKey: ContentFitKey {
        let workspace = coordinator.workspace
        if let itemID = coordinator.mode.itemID {
            let count = workspace.items.first(where: { $0.id == itemID })?.versions.count ?? 0
            return ContentFitKey(mode: coordinator.mode, trackCount: count)
        }
        return ContentFitKey(mode: .playlist, trackCount: workspace.allVersions.count)
    }

    /// Adds and removes resize the window as in v2.9.0; mode switches,
    /// restoration and the artwork toggle's resize don't. The fit waits for
    /// playlist presentation to settle so a run of changes resizes once.
    private func scheduleContentFit(from old: ContentFitKey, to new: ContentFitKey) {
        guard old.mode == new.mode else {
            contentFitTask?.cancel()
            contentFitBaseline = nil
            return
        }
        guard old.trackCount != new.trackCount, persistence.restorationComplete else { return }
        if contentFitBaseline == nil { contentFitBaseline = old.trackCount }
        contentFitTask?.cancel()
        contentFitTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled else { return }
            let previous = contentFitBaseline
            contentFitBaseline = nil
            guard let previous, contentFitKey.mode == new.mode else { return }
            fitWindowToContent(previousTrackCount: previous)
        }
    }

    private func fitWindowToContent(previousTrackCount: Int) {
        guard visibility.showsPlaylist, let mainWindow, artworkResize == nil, layoutResize == nil,
              !mainWindow.styleMask.contains(.fullScreen) else { return }
        let fittingHeight: CGFloat
        if isComparison {
            fittingHeight = compareFittingHeight(width: mainWindow.frame.width)
        } else {
            let rows = presentation.visibleRows(in: coordinator.workspace)
            let itemRows = rows.filter { if case .item = $0 { return true }; return false }.count
            fittingHeight = TakesWindowPolicy.playlistFittingHeight(
                itemRows: itemRows, versionRows: rows.count - itemRows, for: visibility, width: mainWindow.frame.width
            )
        }
        guard let frame = TakesWindowPolicy.frameFittingContent(
            previousTrackCount: previousTrackCount,
            newTrackCount: contentFitKey.trackCount,
            fittingHeight: fittingHeight,
            currentFrame: mainWindow.frame,
            visibleFrame: TakesWindowPolicy.visibleFrame(for: mainWindow)
        ) else { return }
        mainWindow.setFrame(frame, display: true, animate: !reduceMotion)
        storePlaylistHeight()
    }

    private struct DisplayedCover: Equatable {
        var artwork = ArtworkCoverSelection()
        var isBlind = false

        var kind: ShownCover { ShownCover(versionID: artwork.versionID, isBlind: isBlind) }
    }

    private var resolvedCover: DisplayedCover? {
        guard let artwork = ArtworkCoverSelection.resolved(versionID: coverVersion?.id, in: artworkStore) else { return nil }
        return DisplayedCover(artwork: artwork, isBlind: isComparison && controller.session.isBlindListeningModeEnabled)
    }

    /// The cover's picture when it has no image: the record for a version
    /// without artwork, this launch's empty-state artwork with no track, and
    /// this Blind Listening session's artwork when blind.
    private var coverPlaceholder: CoverPlaceholder {
        switch shownCover.kind {
        case .version: .record
        case .empty: .artwork(PlaceholderArtwork.emptyStateForThisLaunch)
        case .blind: blindArtwork.map(CoverPlaceholder.artwork) ?? .record
        }
    }

    private func setupKeyboard() {
        keyMonitor?.stop()
        let monitor = KeyMonitor { event in
            guard let mainWindow, event.window === mainWindow else { return false }
            // No text field uses it, so it works while editing too.
            if FullScreenHotkey.matches(event) {
                if !event.isARepeat { mainWindow.toggleFullScreen(nil) }
                return true
            }
            // Read the focus at the key press. The notification-driven flag
            // can go stale when a field is torn down mid-edit (a lane's
            // offset field when compare closes), which used to block every
            // global shortcut, Space included, until relaunch.
            let isEditingText = !GlobalShortcutFocusPolicy.shouldHandleGlobalShortcut(firstResponder: mainWindow.firstResponder)
            if textInputIsFocused != isEditingText { textInputIsFocused = isEditingText }
            guard !isEditingText, shortcutsAreAvailable else { return false }
            let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
            if isComparison {
                // Esc clears the loop, like Edit ▸ Deselect (⌘D). It no
                // longer leaves compare: the Playlist button and ⌘[ do that.
                if event.keyCode == 53 && flags.isEmpty {
                    guard controller.session.loopRegion != nil else { return false }
                    coordinator.deselectLoop(); return true
                }
                if let key = TrackNumberHotkey.hotkey(forKeyCode: event.keyCode, modifierFlags: flags), controller.canSelectTrackForHotkey(key) {
                    controller.selectTrackForHotkey(key); return true
                }
                if let direction = TrackSwitchArrowHotkey.direction(forKeyCode: event.keyCode, modifierFlags: flags), controller.session.canSwitchPlayback {
                    if direction == .previous { coordinator.previous() } else { coordinator.next() }; return true
                }
            } else if event.keyCode == 53 && flags.isEmpty && !presentation.selection.isEmpty {
                commandContext.deselectAll(); return true
            }
            switch event.keyCode {
            case 49 where flags.isEmpty:
                coordinator.togglePlayback(); return true
            case PlaylistRejectionCommand.keyCode where flags == PlaylistRejectionCommand.appKitModifiers:
                if let active = coordinator.activeComparisonVersionID {
                    coordinator.toggleRejection(versionIDs: [active], undoManager: undoManager)
                } else {
                    commandContext.toggleRejection()
                }
                return true
            case 7 where isComparison && (flags.isEmpty || flags == .shift):
                // Switch Track; the playlist uses ⌘← / ⌘→ instead.
                if flags == .shift { coordinator.previous() } else { coordinator.next() }; return true
            case 123, 124:
                let forward = event.keyCode == 124
                if flags == .command {
                    // Compare jumps to the ends of the timeline; the playlist
                    // goes to the previous or next track.
                    if isComparison {
                        coordinator.seek(to: forward ? controller.session.timelineEnd : controller.session.timelineStart)
                    } else if forward ? coordinator.canNext : coordinator.canPrevious {
                        if forward { coordinator.next() } else { coordinator.previous() }
                    }
                    return true
                }
                // Compare skips on the plain arrows; the playlist's arrows
                // move through the list, so it skips with ⌥.
                let skipFlags: NSEvent.ModifierFlags = isComparison ? [] : [.option]
                guard flags == skipFlags || flags == skipFlags.union(.shift) else { return false }
                coordinator.skip(by: (forward ? 1 : -1) * (flags.contains(.shift) ? 10 : 1)); return true
            default: return false
            }
        }
        monitor.start()
        keyMonitor = monitor
    }
}

/// Common handoff for the picker, drops, and app-open commands after they
/// resolve their source into URLs and capture a destination.
@MainActor
private struct WorkspaceImports {
    let coordinator: PlaylistCoordinator

    @discardableResult
    func submit(
        _ urls: [URL],
        destination: PlaylistImportDestination,
        isWorkspaceOwned: Bool = false,
        undoManager: UndoManager? = nil
    ) async -> [PlaylistItem.ID] {
        await coordinator.importFiles(
            urls, destination: destination, isWorkspaceOwned: isWorkspaceOwned,
            automaticGroupingMode: AppSettings.shared.automaticGroupingMode,
            undoManager: undoManager ?? NSApp.mainWindow?.undoManager
        )
    }
}

/// The playlist's control bar: Shuffle · Previous · Play · Next · Repeat,
/// the track's name, and its progress.
private struct PlaylistTransportView: View {
    let coordinator: PlaylistCoordinator
    @EnvironmentObject private var settings: AppSettings
    private var controller: PlaybackController { coordinator.controller }

    var body: some View {
        let version = currentVersion
        let buttons = PlaylistSideButtons(coordinator: coordinator, showsDebugLabels: showsLabels)
        WorkspaceControlBar(
            controller: controller,
            title: ControlBarReadoutTitle.playlist(version),
            artist: version?.metadata.artist ?? ""
        ) {
            buttons.shuffle()
        } center: { size, showsPrevious in
            BasicTransportButtons(coordinator: coordinator, size: size, showsPrevious: showsPrevious)
        } trailing: {
            buttons.repeatMode()
        } strip: { style in
            switch style {
            case .led:
                DotMatrixProgressBar(controller: controller, seek: seek, metrics: ControlBarReadoutMetrics.meterMetrics,
                                     barHeight: ControlBarReadoutMetrics.meterHeight)
            case .line:
                PlaybackProgressLine(controller: controller, seek: seek)
            }
        }
        .componentDebugLabel("Control Bar", enabled: showsLabels)
    }

    private func seek(to position: TimeInterval) {
        if coordinator.mode == .playlist { coordinator.seek(to: position) }
    }

    private var showsLabels: Bool { settings.showsComponentDebugLabels }

    /// The version the transport is showing: the current one, else the
    /// item's key version (same fallback the coordinator uses).
    private var currentVersion: PlaylistVersion? {
        guard let item = coordinator.workspace.items.first(where: { $0.id == coordinator.currentItemID }) else { return nil }
        return item.versions.first { $0.id == coordinator.currentVersionID } ?? item.keyVersion
    }
}

/// The playlist's Shuffle and Repeat, as `CompareTransportButtons` is
/// compare's.
@MainActor
struct PlaylistSideButtons {
    let coordinator: PlaylistCoordinator
    let showsDebugLabels: Bool

    func shuffle(size: TransportButtonSize = .regular) -> some View {
        let isOn = coordinator.workspace.isShuffleEnabled
        return Button {
            if coordinator.mode == .playlist { coordinator.toggleShuffle() }
        } label: { Image(systemName: "shuffle") }
            .buttonStyle(ControlBarSideButtonStyle(isOn: isOn, size: size))
            .help("Shuffle")
            .accessibilityLabel("Shuffle").accessibilityValue(isOn ? "On" : "Off")
            .componentDebugLabel("Shuffle", enabled: showsDebugLabels)
    }

    func repeatMode(size: TransportButtonSize = .regular) -> some View {
        let mode = coordinator.workspace.playlistRepeatMode
        return Button {
            if coordinator.mode == .playlist { coordinator.cyclePlaylistRepeatMode() }
        } label: {
            Image(systemName: mode == .one ? "repeat.1" : "repeat").symbolSwapTransition(mode == .one)
        }
        .buttonStyle(ControlBarSideButtonStyle(isOn: mode != .off, size: size))
        .help("Repeat")
        .accessibilityLabel("Repeat").accessibilityValue(mode.rawValue.capitalized)
        .componentDebugLabel("Repeat", enabled: showsDebugLabels)
    }
}

/// What the window does with a drag (`WorkspaceFileDropDelegate`). Takes
/// rows and lanes also carry file URLs, for dragging out to Finder; their
/// private types reserve them for reordering, so they import nothing here.
enum WorkspaceDrop: Equatable {
    /// Files from outside: file URLs without a Takes row or lane.
    case fileImport
    /// A Takes row or lane, over the window outside its own list.
    case internalDrag
    case unsupported

    /// Takes's private row and lane types. They are registered too, since
    /// `DropInfo` sees only the registered types: without them a row drag
    /// over the cover or control bar read as a file import.
    static let internalTypes = [PlaylistItemDrag.type, TrackReorderDrag.contentType]
    static let registeredTypes = [UTType.fileURL] + internalTypes

    init(hasFileURLs: Bool, hasInternalTypes: Bool) {
        self = hasInternalTypes ? .internalDrag : hasFileURLs ? .fileImport : .unsupported
    }

    /// A row or lane drag validates as a move and is declined on release,
    /// so AppKit slides it back. A move shows the plain pointer, where a
    /// copy showed the green plus; refusing it would make the window a
    /// refusing destination, where AppKit re-forms the drag and moves its
    /// count badge.
    var validates: Bool { self != .unsupported }
    var operation: DropOperation { self == .fileImport ? .copy : .move }
    /// Lights the window's drop highlight, and imports on release.
    var importsFiles: Bool { self == .fileImport }
}

/// Window-wide file drop (`WorkspaceDrop`).
private struct WorkspaceFileDropDelegate: DropDelegate {
    @Binding var isTargeted: Bool
    let perform: ([NSItemProvider]) -> Bool

    private static func drop(_ info: DropInfo) -> WorkspaceDrop {
        WorkspaceDrop(
            hasFileURLs: info.hasItemsConforming(to: [UTType.fileURL]),
            hasInternalTypes: info.hasItemsConforming(to: WorkspaceDrop.internalTypes)
        )
    }

    func validateDrop(info: DropInfo) -> Bool { Self.drop(info).validates }

    func dropEntered(info: DropInfo) { isTargeted = Self.drop(info).importsFiles }
    func dropExited(info: DropInfo) { isTargeted = false }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: Self.drop(info).operation)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard Self.drop(info).importsFiles else { return false }
        return perform(info.itemProviders(for: [UTType.fileURL]))
    }
}

/// In full screen macOS moves the toolbar to a window of its own, over the
/// top of the content.
@MainActor
final class FullScreenToolbar {
    private var hoverSensor: HoverSensor.HoverSensorView?
    private var windowButtonsObservation: NSKeyValueObservation?
    private var isPointerOver = false
    private var showsWindowButtons = false
    private var hoverEnd: Task<Void, Never>?
    /// Longer than macOS takes to show the window buttons once the pointer
    /// has left the toolbar for the menu bar.
    private static let hoverEndDelay = Duration.milliseconds(400)

    /// That window ignores `titlebarAppearsTransparent` and SwiftUI's hidden
    /// toolbar background, and would cover the top of the artwork.
    static func hideBackground(of window: NSWindow) {
        titlebar(of: window)?.subviews.forEach { if $0 is NSVisualEffectView { $0.isHidden = true } }
    }

    /// Reports whether the pointer is over the toolbar's window, where the
    /// cover can't see it, or in the menu bar above. There it is over no
    /// window of ours, but macOS shows the window buttons.
    func trackHover(over window: NSWindow, onHover: @escaping @MainActor (Bool) -> Void) {
        stopTracking()
        guard let content = Self.titlebar(of: window)?.window?.contentView,
              let closeButton = window.standardWindowButton(.closeButton) else { return }
        let update = { [weak self] in
            guard let self else { return }
            hoverEnd?.cancel()
            if isPointerOver || showsWindowButtons {
                onHover(true)
            } else {
                hoverEnd = Task {
                    try? await Task.sleep(for: Self.hoverEndDelay)
                    if !Task.isCancelled { onHover(false) }
                }
            }
        }
        let sensor = HoverSensor.HoverSensorView(trackingActivity: .activeAlways)
        sensor.onHover = { [weak self] in
            self?.isPointerOver = $0
            update()
        }
        sensor.frame = content.bounds
        sensor.autoresizingMask = [.width, .height]
        content.addSubview(sensor)
        hoverSensor = sensor
        windowButtonsObservation = closeButton.observe(\.alphaValue, options: [.initial]) { [weak self] button, _ in
            MainActor.assumeIsolated {
                self?.showsWindowButtons = button.alphaValue > 0
                update()
            }
        }
    }

    func stopTracking() {
        windowButtonsObservation = nil
        showsWindowButtons = false
        // Reports the pointer gone, if it was there.
        hoverSensor?.removeFromSuperview()
        hoverSensor = nil
    }

    private static func titlebar(of window: NSWindow) -> NSView? {
        window.standardWindowButton(.closeButton)?.superview
    }
}

/// Fades the window's close, minimise and zoom buttons. SwiftUI sets the
/// opacity on every frame of the fade, so they stay in step with the layout
/// button; an AppKit animation would start about a frame ahead. Hidden at
/// zero, so faded buttons take no clicks. In full screen macOS fades them, and
/// setting them here would leave them under the layout button.
struct WindowButtonOpacity: View, Animatable {
    let window: NSWindow?
    var opacity: Double

    nonisolated var animatableData: Double {
        get { opacity }
        set { opacity = newValue }
    }

    // SwiftUI interpolates a view's animatable data, but not a representable's.
    var body: some View { Setter(window: window, opacity: opacity) }

    private struct Setter: NSViewRepresentable {
        let window: NSWindow?
        let opacity: Double

        func makeNSView(context: Context) -> NSView { NSView() }
        func updateNSView(_ view: NSView, context: Context) {
            if let window { WindowButtonOpacity.apply(opacity, to: window) }
        }
    }

    static func apply(_ opacity: Double, to window: NSWindow) {
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(type) else { continue }
            button.alphaValue = opacity
            button.isHidden = opacity <= 0
        }
    }
}

/// Shared by the empty playlist and comparison timeline.
struct FileImportEmptyState: View {
    let icon: String
    let dragPrompt: String
    let clickPrompt: String
    let accessibilityLabel: String
    let isDropTargeted: Bool
    let open: () -> Void
    @State private var isHovered = false

    private var showsClickPrompt: Bool { isHovered && !isDropTargeted }

    var body: some View {
        Button(action: open) {
            VStack(spacing: 10) {
                ZStack {
                    Circle().fill(badgeFill)
                    Image(systemName: icon)
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(isDropTargeted ? AnyShapeStyle(Theme.primary) : AnyShapeStyle(.secondary))
                }
                .frame(width: 52, height: 52)

                // Both prompts take up space so their crossfade keeps the badge centred.
                ZStack {
                    Text(dragPrompt).opacity(showsClickPrompt ? 0 : 1)
                    Text(clickPrompt).opacity(showsClickPrompt ? 1 : 0)
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(accessibilityLabel)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.15), value: isHovered)
        .animation(.easeInOut(duration: 0.15), value: isDropTargeted)
    }

    private var badgeFill: AnyShapeStyle {
        if isDropTargeted { return AnyShapeStyle(Theme.primary.opacity(0.16)) }
        if isHovered { return AnyShapeStyle(.tertiary.opacity(0.55)) }
        return AnyShapeStyle(.quaternary.opacity(0.6))
    }
}

/// The v2.9.0 drop feedback. The clipped blur lets the glow follow the
/// window mask without drawing a hard outline over its corners.
struct FileImportHighlight: View {
    let isTargeted: Bool

    var body: some View {
        Rectangle()
            .fill(Theme.primary.opacity(0.11))
            .overlay {
                Rectangle()
                    .strokeBorder(Theme.primary.opacity(0.65), lineWidth: 4)
                    .blur(radius: 5)
            }
            .clipped()
            .opacity(isTargeted ? 1 : 0)
            .animation(.easeInOut(duration: 0.15), value: isTargeted)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The cover's and control bar's part of the drop feedback: they take the
/// drop too, so a window file drag shades them (`Theme.fileDropShade`)
/// while the list or lanes take the accent highlight.
struct FileDropShade: View {
    var color: Color = Theme.fileDropShade
    @Environment(\.isFileDropTargeted) private var isTargeted

    var body: some View {
        color
            .opacity(isTargeted ? 1 : 0)
            .animation(.easeInOut(duration: 0.15), value: isTargeted)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// What the cover shows (docs/placeholder-artwork-spec.md): a version's
/// artwork (or the record when it has none), the empty-state artwork when
/// there is no track, or the Blind Listening artwork.
enum ShownCover: Equatable {
    case version(PlaylistVersion.ID)
    case empty
    case blind

    /// Blind Listening wins only when no version is shown, which
    /// `CoverVersionRule.comparison` guarantees while blind.
    init(versionID: PlaylistVersion.ID?, isBlind: Bool) {
        if let versionID { self = .version(versionID) } else { self = isBlind ? .blind : .empty }
    }

    var versionID: PlaylistVersion.ID? {
        if case .version(let id) = self { id } else { nil }
    }
}

/// Which version's artwork the cover shows (A2 §13).
enum CoverVersionRule {
    /// Playlist: the playing (or current) version, as the readout shows.
    static func playlist(item: PlaylistItem, currentVersionID: PlaylistVersion.ID?) -> PlaylistVersion? {
        item.versions.first(where: { $0.id == currentVersionID }) ?? item.keyVersion
    }

    /// Compare: the audible version, or none when blind (the cover shows the
    /// Blind Listening artwork).
    static func comparison(item: PlaylistItem, audibleVersionID: PlaylistVersion.ID?, isBlind: Bool) -> PlaylistVersion? {
        guard !isBlind else { return nil }
        return item.versions.first(where: { $0.id == audibleVersionID }) ?? item.keyVersion
    }
}

/// Reports the window hosting the workspace. `WorkspaceView` is the only
/// owner of the main window; compare receives it as an input.
struct MainWindowConfigurationView: NSViewRepresentable {
    let configure: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        configureWindow(for: view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        configureWindow(for: view)
    }

    private func configureWindow(for view: NSView) {
        Task { @MainActor in
            guard let window = view.window else { return }
            configure(window)
        }
    }
}

struct InactiveWindowInteractionShield: NSViewRepresentable {
    weak var window: NSWindow?

    func makeNSView(context: Context) -> ShieldView {
        let view = ShieldView()
        view.targetWindow = window
        return view
    }

    func updateNSView(_ view: ShieldView, context: Context) {
        view.targetWindow = window
    }

    final class ShieldView: NSView {
        weak var targetWindow: NSWindow?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard !Self.shouldPassThrough(event: NSApp.currentEvent) else { return nil }
            return super.hitTest(point)
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            !Self.shouldPassThrough(event: event)
        }

        override func mouseDown(with event: NSEvent) {
            activateWindow()
        }

        override func rightMouseDown(with event: NSEvent) {
            activateWindow()
        }

        override func otherMouseDown(with event: NSEvent) {
            activateWindow()
        }

        private func activateWindow() {
            NSApp.activate()
            (targetWindow ?? window)?.makeKeyAndOrderFront(nil)
        }

        /// Command-clicks act without activating, and scrolling reaches the
        /// content beneath, as in any background window.
        private static func shouldPassThrough(event: NSEvent?) -> Bool {
            guard let event else { return false }
            return event.type == .scrollWheel
                || event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command)
        }
    }
}
