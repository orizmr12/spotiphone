import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Auto-generated Smart Playlist categories displayed in the top 2x2 grid of LibraryView.
enum SmartPlaylistKind: String, CaseIterable, Identifiable, Hashable {
    case favorites = "Favorites"
    case mostPlayed = "Most Played"
    case recentlyAdded = "Recently Added"
    case offlineReady = "Offline Ready"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .favorites:
            return "heart.fill"
        case .mostPlayed:
            return "flame.fill"
        case .recentlyAdded:
            return "clock.arrow.circlepath"
        case .offlineReady:
            return "arrow.down.circle.fill"
        }
    }

    var accentColor: Color {
        switch self {
        case .favorites:
            return Color(hex: "#F472B6")
        case .mostPlayed:
            return Color(hex: "#FB923C")
        case .recentlyAdded:
            return Color(hex: "#38BDF8")
        case .offlineReady:
            return Color(hex: "#34D399")
        }
    }

    func filterTracks(from allTracks: [Track]) -> [Track] {
        switch self {
        case .favorites:
            return allTracks.filter(\.isFavorite)
                .sorted { $0.dateAdded > $1.dateAdded }
        case .mostPlayed:
            return allTracks.filter { $0.playCount > 0 }
                .sorted { $0.playCount > $1.playCount }
        case .recentlyAdded:
            return Array(allTracks.sorted { $0.dateAdded > $1.dateAdded }.prefix(40))
        case .offlineReady:
            return allTracks.filter(\.isSavedOffline)
                .sorted { $0.dateAdded > $1.dateAdded }
        }
    }
}

/// True-Black OLED Library featuring 2x2 Smart Playlists, Custom Playlists, YouTube Playlist URL Importer, and Local File Importer.
struct LibraryView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Track.dateAdded, order: .reverse) private var allTracks: [Track]
    @Query(sort: \Playlist.createdAt, order: .reverse) private var playlists: [Playlist]

    let audioEngine: AudioEngineManager
    var accentColor: Color = OLEDTheme.accentDefault

    @State private var showCreatePlaylistSheet = false
    @State private var showImportYouTubeSheet = false
    @State private var showFileImporter = false
    @State private var showBackupExporter = false
    @State private var backupDocument = OLEDLibraryBackupDocument()
    @State private var importErrorMessage: String?
    @State private var isImportingLocalFiles = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    smartPlaylistsGrid
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 10, trailing: 16))
                        .listRowBackground(OLEDTheme.canvas)
                        .listRowSeparator(.hidden)
                }

                Section {
                    actionButtonsRow
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(OLEDTheme.canvas)
                        .listRowSeparator(.hidden)
                }

                Section {
                    if playlists.isEmpty {
                        Text("Create a playlist or paste a YouTube playlist URL above.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .listRowBackground(OLEDTheme.canvas)
                    } else {
                        ForEach(playlists) { playlist in
                            NavigationLink {
                                PlaylistDetailView(playlist: playlist, audioEngine: audioEngine)
                            } label: {
                                playlistRow(playlist)
                            }
                            .listRowBackground(OLEDTheme.canvas)
                            .listRowSeparatorTint(OLEDTheme.hairline)
                        }
                        .onDelete(perform: deletePlaylists)
                    }
                } header: {
                    Text("Playlists")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                }

                if !allTracks.isEmpty {
                    Section {
                        ForEach(Array(allTracks.prefix(30).enumerated()), id: \.element.id) { index, track in
                            Button {
                                HapticsManager.shared.selectionTick()
                                let snapshots = Array(allTracks.prefix(30)).map { $0.snapshot() }
                                Task {
                                    await audioEngine.play(tracks: snapshots, startIndex: index)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkView(
                                        artworkData: track.cachedArtworkData,
                                        artworkURL: track.artworkURL,
                                        cornerRadius: 8,
                                        accentColor: accentColor
                                    )
                                    .frame(width: 44, height: 44)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(track.artist)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    if track.isSavedOffline {
                                        Image(systemName: "arrow.down.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(Color(hex: "#34D399"))
                                    }
                                    if track.isFavorite {
                                        Image(systemName: "heart.fill")
                                            .font(.caption)
                                            .foregroundStyle(Color(hex: "#F472B6"))
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(OLEDTheme.canvas)
                            .listRowSeparatorTint(OLEDTheme.hairline)
                        }
                    } header: {
                        Text("Tracks (\(allTracks.count))")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                    }
                }

                Color.clear
                    .frame(height: OLEDTheme.bottomDockClearance)
                    .listRowBackground(OLEDTheme.canvas)
                    .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(OLEDTheme.canvas.ignoresSafeArea())
            .navigationTitle("Library")
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(OLEDTheme.canvas, for: .navigationBar)
            .sheet(isPresented: $showCreatePlaylistSheet) {
                CreatePlaylistSheet()
                    .presentationDetents([.medium, .large])
                    .presentationBackground(OLEDTheme.canvas)
            }
            .sheet(isPresented: $showImportYouTubeSheet) {
                ImportYouTubePlaylistSheet(accentColor: accentColor)
                    .presentationDetents([.medium])
                    .presentationBackground(OLEDTheme.canvas)
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: LocalFileImporter.supportedContentTypes,
                allowsMultipleSelection: true
            ) { result in
                handleLocalFileImport(result)
            }
            .fileExporter(
                isPresented: $showBackupExporter,
                document: backupDocument,
                contentType: .json,
                defaultFilename: "Spotiphone-Backup"
            ) { result in
                if case .failure(let error) = result {
                    importErrorMessage = error.localizedDescription
                } else {
                    HapticsManager.shared.swipeQueueConfirm()
                }
            }
            .alert("Import Error", isPresented: Binding(
                get: { importErrorMessage != nil },
                set: { if !$0 { importErrorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { importErrorMessage = nil }
            } message: {
                Text(importErrorMessage ?? "")
            }
        }
    }

    // MARK: - Subviews

    private var smartPlaylistsGrid: some View {
        let columns = [
            GridItem(.flexible(), spacing: 10),
            GridItem(.flexible(), spacing: 10)
        ]

        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(SmartPlaylistKind.allCases) { kind in
                let count = kind.filterTracks(from: allTracks).count
                NavigationLink {
                    PlaylistDetailView(smartKind: kind, audioEngine: audioEngine)
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: kind.symbolName)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(kind.accentColor)
                            Spacer()
                            Text("\(count)")
                                .font(.caption.monospacedDigit().weight(.bold))
                                .foregroundStyle(.secondary)
                        }
                        Text(kind.rawValue)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(OLEDTheme.surfaceCard)
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(OLEDTheme.hairline, lineWidth: 0.5)
                            )
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var actionButtonsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Button {
                    HapticsManager.shared.selectionTick()
                    showCreatePlaylistSheet = true
                } label: {
                    Label("New Playlist", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            Capsule()
                                .fill(OLEDTheme.surfaceElevated)
                                .overlay(Capsule().stroke(OLEDTheme.hairline, lineWidth: 0.5))
                        )
                }
                .buttonStyle(.plain)

                Button {
                    HapticsManager.shared.selectionTick()
                    showImportYouTubeSheet = true
                } label: {
                    Label("Import YouTube Playlist", systemImage: "link.badge.plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(accentColor))
                }
                .buttonStyle(.plain)

                Button {
                    HapticsManager.shared.selectionTick()
                    showFileImporter = true
                } label: {
                    HStack(spacing: 6) {
                        if isImportingLocalFiles {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.7)
                        } else {
                            Image(systemName: "folder.badge.plus")
                        }
                        Text("Import Audio Files")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        Capsule()
                            .fill(OLEDTheme.surfaceElevated)
                            .overlay(Capsule().stroke(OLEDTheme.hairline, lineWidth: 0.5))
                    )
                }
                .buttonStyle(.plain)

                Button {
                    Task { await exportLibraryJSON() }
                } label: {
                    Label("JSON Backup", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            Capsule()
                                .fill(OLEDTheme.surfaceElevated)
                                .overlay(Capsule().stroke(OLEDTheme.hairline, lineWidth: 0.5))
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func exportLibraryJSON() async {
        let backup = LibraryBackupManager.buildBackup(from: modelContext, audioEngine: audioEngine)
        do {
            let data = try await LibraryBackupManager.shared.encodeBackup(backup)
            backupDocument = OLEDLibraryBackupDocument(data: data)
            showBackupExporter = true
        } catch {
            importErrorMessage = error.localizedDescription
        }
    }

    private func playlistRow(_ playlist: Playlist) -> some View {
        let totalDuration = playlist.tracks.reduce(0) { $0 + $1.duration }
        let color = Color(hex: playlist.accentHex)

        return HStack(spacing: 12) {
            Image(systemName: playlist.symbolName)
                .font(.title3.weight(.semibold))
                .foregroundStyle(color)
                .frame(width: 46, height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(color.opacity(0.16))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(OLEDTheme.hairline, lineWidth: 0.5)
                        )
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(playlist.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text("\(playlist.tracks.count) tracks · \(OLEDTheme.formatTime(totalDuration))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Actions

    private func deletePlaylists(at offsets: IndexSet) {
        for index in offsets {
            modelContext.delete(playlists[index])
        }
        try? modelContext.save()
    }

    private func handleLocalFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            isImportingLocalFiles = true
            Task {
                defer { isImportingLocalFiles = false }
                do {
                    _ = try await LocalFileImporter.importFiles(from: urls, into: modelContext)
                    HapticsManager.shared.swipeQueueConfirm()
                } catch {
                    importErrorMessage = error.localizedDescription
                }
            }
        case .failure(let error):
            importErrorMessage = error.localizedDescription
        }
    }
}

/// Modal sheet for creating a custom playlist with SF Symbol and accent color selection.
private struct CreatePlaylistSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var name: String = ""
    @State private var subtitle: String = ""
    @State private var selectedSymbol: String = OLEDTheme.playlistSymbols[0]
    @State private var selectedHex: String = OLEDTheme.playlistPaletteHexes[0]

    var body: some View {
        NavigationStack {
            Form {
                Section("Details") {
                    TextField("Playlist Name", text: $name)
                        .foregroundStyle(.white)
                    TextField("Subtitle (Optional)", text: $subtitle)
                        .foregroundStyle(.white)
                }
                .listRowBackground(OLEDTheme.surfaceCard)

                Section("Icon") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 12) {
                        ForEach(OLEDTheme.playlistSymbols, id: \.self) { symbol in
                            Button {
                                HapticsManager.shared.selectionTick()
                                selectedSymbol = symbol
                            } label: {
                                Image(systemName: symbol)
                                    .font(.title3)
                                    .foregroundStyle(selectedSymbol == symbol ? Color(hex: selectedHex) : .white)
                                    .frame(width: 44, height: 44)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10)
                                            .fill(selectedSymbol == symbol ? Color(hex: selectedHex).opacity(0.2) : OLEDTheme.surfaceElevated)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .listRowBackground(OLEDTheme.surfaceCard)

                Section("Accent Color") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                        ForEach(OLEDTheme.playlistPaletteHexes, id: \.self) { hex in
                            Button {
                                HapticsManager.shared.selectionTick()
                                selectedHex = hex
                            } label: {
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(width: 34, height: 34)
                                    .overlay(
                                        Circle()
                                            .stroke(Color.white, lineWidth: selectedHex == hex ? 2.5 : 0)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .listRowBackground(OLEDTheme.surfaceCard)
            }
            .scrollContentBackground(.hidden)
            .background(OLEDTheme.canvas)
            .navigationTitle("New Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmedName.isEmpty else { return }
                        let trimmedSub = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        let playlist = Playlist(
                            name: trimmedName,
                            subtitle: trimmedSub.isEmpty ? nil : trimmedSub,
                            symbolName: selectedSymbol,
                            accentHex: selectedHex
                        )
                        modelContext.insert(playlist)
                        try? modelContext.save()
                        HapticsManager.shared.swipeQueueConfirm()
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

/// Modal sheet for importing a YouTube or YouTube Music playlist URL directly into SwiftData.
private struct ImportYouTubePlaylistSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    var accentColor: Color
    @State private var urlInput: String = ""
    @State private var isImporting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("Paste a YouTube or YouTube Music playlist link (`?list=PL...`) or playlist ID.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                TextField("https://music.youtube.com/playlist?list=...", text: $urlInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(.white)
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(OLEDTheme.surfaceElevated)
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(OLEDTheme.hairline, lineWidth: 0.5)
                            )
                    )

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Button {
                    Task { await runImport() }
                } label: {
                    HStack {
                        if isImporting {
                            ProgressView()
                                .tint(.black)
                        }
                        Text(isImporting ? "Importing Audio Tracks..." : "Import Playlist")
                            .font(.headline)
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Capsule().fill(accentColor))
                }
                .buttonStyle(.plain)
                .disabled(isImporting || urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Spacer()
            }
            .padding(20)
            .background(OLEDTheme.canvas)
            .navigationTitle("Import YouTube Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private func runImport() async {
        isImporting = true
        errorMessage = nil
        defer { isImporting = false }

        do {
            _ = try await InnerTubeService.importPlaylist(urlOrID: urlInput, into: modelContext)
            HapticsManager.shared.swipeQueueConfirm()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
