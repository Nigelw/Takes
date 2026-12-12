import SwiftUI

struct MusicPlaylistSheet: View {
    let request: MusicPlaylistRequest
    @Binding var lastDestination: MusicPlaylistLibrary.Selection?

    @Environment(\.dismiss) private var dismiss
    @State private var library: MusicPlaylistLibrary?
    @State private var availableCounts: (all: Int, kept: Int, rejected: Int)?
    @State private var destination: MusicPlaylistLibrary.Selection?
    @State private var newPlaylistName = ""
    @State private var isAdding = false
    @State private var errorMessage: String?
    @State private var result: MusicPlaylistLibrary.TransferResult?
    @State private var missingFiles: [ImportFailure] = []
    @State private var cancelButtonWidth: CGFloat = 0
    @State private var mixedAddButtonsWidth: CGFloat = 0

    private static let sheetPadding: CGFloat = 20
    private static let buttonSpacing: CGFloat = 6

    private var choice: MusicPlaylistLibrary.Destination? {
        switch destination {
        case .library:
            return .library
        case let .playlist(_, id):
            return .existing(id)
        case .newPlaylist:
            let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : .new(name)
        case nil:
            return nil
        }
    }

    private var addTitle: String {
        guard let count = availableCounts?.all else {
            return request.isMixed ? "Add All Tracks" : "Add Tracks"
        }
        if count == 1 { return "Add 1 Track" }
        return request.isMixed ? "Add All \(count) Tracks" : "Add \(count) Tracks"
    }

    private var canAdd: Bool {
        library != nil && choice != nil && !isAdding && result == nil && errorMessage == nil
    }

    private var dialogWidth: CGFloat {
        guard request.isMixed else { return TakesWindowPolicy.defaultWidth }
        let buttonRowWidth = cancelButtonWidth + mixedAddButtonsWidth + 2 * Self.buttonSpacing
        let fittedWidth = (buttonRowWidth + 2 * Self.sheetPadding).rounded(.up)
        return max(TakesWindowPolicy.defaultWidth + 88, fittedWidth)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add Tracks to Apple Music")
                .font(.headline)

            if let result {
                let failed = result.failures.count
                VStack(alignment: .leading, spacing: 8) {
                    if result.added > 0 {
                        Label {
                            Text(result.added == 1 ? "1 track added" : "\(result.added) tracks added")
                        } icon: {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.green)
                                .frame(width: 16)
                                .accessibilityHidden(true)
                        }
                    }
                    if failed > 0 {
                        Label {
                            Text(failed == 1 ? "1 track couldn’t be added" : "\(failed) tracks couldn’t be added")
                        } icon: {
                            Image(systemName: "xmark")
                                .foregroundStyle(.red)
                                .frame(width: 16)
                                .accessibilityHidden(true)
                        }
                    }
                }
                failureList(result.failures)
            } else if let errorMessage {
                Text(errorMessage)
                failureList(missingFiles)
            } else if let library {
                picker(library)
                if isAdding {
                    ProgressView("Adding to Music…")
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                }
            } else {
                ProgressView("Loading playlists…")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
            }

            buttons
        }
        .padding(Self.sheetPadding)
        .frame(width: dialogWidth)
        .onExitCommand { if !isAdding { dismiss() } }
        .interactiveDismissDisabled(isAdding)
        .task { await load() }
    }

    @ViewBuilder
    private var buttons: some View {
        if result != nil || errorMessage != nil {
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        } else if request.isMixed {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Self.buttonSpacing) {
                    cancelButton
                        .frame(maxWidth: .infinity, alignment: .leading)
                    mixedAddButtons
                }
                VStack(alignment: .trailing, spacing: 8) {
                    mixedAddButtons
                    cancelButton
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        } else {
            HStack {
                cancelButton
                Spacer()
                Button(addTitle) { add(.all) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canAdd)
            }
        }
    }

    private var cancelButton: some View {
        Button("Cancel", role: .cancel) { dismiss() }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(isAdding)
            .fixedSize(horizontal: true, vertical: false)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cancelButtonWidth = $0 }
    }

    private var mixedAddButtons: some View {
        HStack(spacing: Self.buttonSpacing) {
            Button(availableCounts.map { "Add \($0.rejected) Rejected" } ?? "Add Rejected") { add(.rejected) }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(availableCounts?.rejected == 0)
            Button(availableCounts.map { "Add \($0.kept) Kept" } ?? "Add Kept") { add(.kept) }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(availableCounts?.kept == 0)
            Button(addTitle) { add(.all) }
                .keyboardShortcut(.defaultAction)
        }
        .fixedSize(horizontal: true, vertical: false)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { mixedAddButtonsWidth = $0 }
        .disabled(!canAdd)
    }

    private func picker(_ library: MusicPlaylistLibrary) -> some View {
        let title: String
        let playlistID: String?
        switch destination {
        case .library:
            title = "Apple Music Library"
            playlistID = nil
        case .newPlaylist:
            title = "New Playlist…"
            playlistID = nil
        case let .playlist(_, id):
            title = library.playlists.first { $0.id == id }?.name ?? "Choose a Playlist"
            playlistID = id
        case nil:
            title = "Choose a Playlist"
            playlistID = nil
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Destination:")
                    .fixedSize()
                VStack(spacing: 10) {
                    Menu {
                        Button("Apple Music Library") { select(.library) }
                        Divider()
                        MusicPlaylistMenuItems(items: library.menuItems, selection: playlistID) { playlistID in
                            select(.playlist(libraryID: library.id, playlistID: playlistID))
                        }
                        if !library.menuItems.isEmpty { Divider() }
                        Button("New Playlist…") { select(.newPlaylist) }
                    } label: {
                        Text(title)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityLabel("Destination")
                    .accessibilityValue(title)
                    if destination == .newPlaylist {
                        TextField("Playlist Name", text: $newPlaylistName)
                            .onSubmit { add(.all) }
                    }
                }
            }
            failureList(missingFiles)
        }
        .disabled(isAdding)
    }

    private func select(_ selection: MusicPlaylistLibrary.Selection) {
        destination = selection
        lastDestination = selection
    }

    @ViewBuilder
    private func failureList(_ failures: [ImportFailure]) -> some View {
        if !failures.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(failures.indices, id: \.self) { index in
                        let failure = failures[index]
                        VStack(alignment: .leading, spacing: 2) {
                            Text(failure.fileName)
                            Text(failure.message).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.trailing, 8)
            }
            .font(.callout)
            .frame(height: CGFloat(min(failures.count, 4)) * 46)
        }
    }

    private func load() async {
        let files = request.resolveFiles(in: .all)
        availableCounts = (files.urls.count, files.keptCount, files.rejectedCount)
        missingFiles = files.failures
        guard !files.urls.isEmpty else {
            errorMessage = "None of the selected recordings are available."
            return
        }
        do {
            let library = try await MusicPlaylistLibrary.load()
            self.library = library
            destination = library.initialSelection(restoring: lastDestination)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func add(_ scope: MusicPlaylistRequest.Scope) {
        guard canAdd, let library, let choice else { return }
        lastDestination = destination
        isAdding = true
        Task {
            defer { isAdding = false }
            let files = request.resolveFiles(in: scope)
            guard !files.urls.isEmpty else {
                result = .init(failures: files.failures)
                return
            }
            do {
                var transfer = try await library.add(files.urls, to: choice)
                transfer.failures.insert(contentsOf: files.failures, at: 0)
                result = transfer
            } catch {
                missingFiles = files.failures
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct MusicPlaylistMenuItems: View {
    let items: [MusicPlaylistLibrary.MenuItem]
    let selection: String?
    let select: (String) -> Void

    var body: some View {
        ForEach(items) { item in
            switch item {
            case let .folder(folder, children):
                Menu(folder.name) {
                    MusicPlaylistMenuItems(items: children, selection: selection, select: select)
                }
            case let .playlist(playlist):
                Button {
                    select(playlist.id)
                } label: {
                    if selection == playlist.id {
                        Label(playlist.name, systemImage: "checkmark")
                    } else {
                        Text(playlist.name)
                    }
                }
            }
        }
    }
}
