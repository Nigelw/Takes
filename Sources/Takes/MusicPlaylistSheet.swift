import SwiftUI

struct MusicPlaylistSheet: View {
    let request: MusicPlaylistRequest

    @Environment(\.dismiss) private var dismiss
    @State private var library: MusicPlaylistLibrary?
    @State private var urls: [URL] = []
    @State private var destination: String?
    @State private var newPlaylistName = ""
    @State private var isAdding = false
    @State private var errorMessage: String?
    @State private var result: MusicPlaylistLibrary.TransferResult?
    @State private var missingFiles: [ImportFailure] = []

    // Existing playlists use Music's nonempty persistent IDs.
    private static let newPlaylist = ""

    private var choice: MusicPlaylistLibrary.Destination? {
        guard let destination else { return nil }
        if destination == Self.newPlaylist {
            let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : .new(name)
        }
        return .existing(destination)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add to Music Playlist")
                .font(.headline)

            if let result {
                Text("\(result.added) added · \(result.alreadyPresent) already in playlist · \(result.failures.count) couldn’t be added")
                failureList(result.failures)
            } else if let errorMessage {
                Text(errorMessage)
                failureList(missingFiles)
            } else if let library {
                picker(library)
                if isAdding {
                    ProgressView("Adding to Music…")
                        .controlSize(.small)
                }
            } else {
                ProgressView("Loading Music playlists…")
                    .controlSize(.small)
            }

            HStack {
                Spacer()
                if result != nil || errorMessage != nil {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(isAdding)
                    Button("Add") { add() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(choice == nil || isAdding)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .interactiveDismissDisabled(isAdding)
        .task { await load() }
    }

    private func picker(_ library: MusicPlaylistLibrary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Playlist", selection: $destination) {
                Text("Choose a Playlist").tag(nil as String?)
                ForEach(library.playlists) { playlist in
                    Text(playlist.displayName).tag(Optional(playlist.id))
                }
                if !library.playlists.isEmpty { Divider() }
                Text("New Playlist…").tag(Optional(Self.newPlaylist))
            }
            if destination == Self.newPlaylist {
                TextField("Playlist Name", text: $newPlaylistName)
            }
            Text(urls.count == 1 ? "1 recording selected" : "\(urls.count) recordings selected")
                .foregroundStyle(.secondary)
            failureList(missingFiles)
        }
        .disabled(isAdding)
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
        let files = request.resolveFiles()
        urls = files.urls
        missingFiles = files.failures
        guard !urls.isEmpty else {
            errorMessage = "None of the selected recordings are available."
            return
        }
        do {
            let library = try await MusicPlaylistLibrary.load()
            self.library = library
            if library.playlists.isEmpty { destination = Self.newPlaylist }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func add() {
        guard let library, let choice, !isAdding else { return }
        isAdding = true
        Task {
            do {
                var transfer = try await library.add(urls, to: choice)
                transfer.failures.insert(contentsOf: missingFiles, at: 0)
                result = transfer
            } catch {
                errorMessage = error.localizedDescription
            }
            isAdding = false
        }
    }
}
