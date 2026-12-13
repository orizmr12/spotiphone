import SwiftData
import SwiftUI

/// Remote and local search source selector.
enum SearchSourceTab: String, CaseIterable, Identifiable {
    case library = "Library"
    case youtube = "YouTube"
    case audius = "Audius"

    var id: String { rawValue }
}

/// Bottom-anchored thumb-reachable Search screen supporting Library, audio-only YouTube InnerTube, and Audius.
struct SearchView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Track.dateAdded, order: .reverse) private var libraryTracks: [Track]
    @Query(sort: \Playlist.createdAt, order: .reverse) private var playlists: [Playlist]

    let audioEngine: AudioEngineManager
    var accentColor: Color = OLEDTheme.accentDefault

    @State private var queryText: String = ""
    @State private var selectedSource: SearchSourceTab = .youtube
    @State private var remoteResults: [TrackSnapshot] = []
    @State private var isSearching = false
    @State private var searchError: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var pendingPlaylistSnapshot: TrackSnapshot?
    @State private var offlineSavingIDs: Set<UUID> = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                resultsListView

                bottomSearchControls
                    .padding(.bottom, OLEDTheme.bottomDockClearance)
            }
            .background(OLEDTheme.canvas.ignoresSafeArea())
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(OLEDTheme.canvas, for: .navigationBar)
            .sheet(item: $pendingPlaylistSnapshot) { snapshot in
                AddToPlaylistSheet(
                    snapshot: snapshot,
                    playlists: playlists,
                    accentColor: accentColor
                )
                .presentationDetents([.medium])
                .presentationBackground(OLEDTheme.canvas)
            }
            .onChange(of: queryText) { _, newValue in
                scheduleDebouncedSearch(query: newValue, source: selectedSource)
            }
            .onChange(of: selectedSource) { _, newSource in
                HapticsManager.shared.selectionTick()
                scheduleDebouncedSearch(query: queryText, source: newSource)
            }
        }
    }

    // MARK: - Results List

    private var displayedResults: [TrackSnapshot] {
        switch selectedSource {
        case .library:
            let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return libraryTracks.map { $0.snapshot() }
            }
            return libraryTracks.filter {
                $0.title.localizedCaseInsensitiveContains(trimmed) ||
                $0.artist.localizedCaseInsensitiveContains(trimmed) ||
                $0.album.localizedCaseInsensitiveContains(trimmed)
            }
            .map { $0.snapshot() }
        case .youtube, .audius:
            return remoteResults
        }
    }

    private var resultsListView: some View {
        Group {
            if isSearching && displayedResults.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    ProgressView()
                        .tint(accentColor)
                    Text("Searching \(selectedSource.rawValue)...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if let searchError, displayedResults.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "wifi.exclamationmark")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(searchError)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if displayedResults.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text(selectedSource == .library ? "No Matching Library Tracks" : "Search \(selectedSource.rawValue) Audio")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Audio-only streaming & offline burst caching.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                List {
                    ForEach(Array(displayedResults.enumerated()), id: \.element.id) { index, snapshot in
                        searchRow(snapshot: snapshot, index: index)
                            .listRowBackground(OLEDTheme.canvas)
                            .listRowSeparatorTint(OLEDTheme.hairline)
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button {
                                    let persisted = ensurePersistedTrack(from: snapshot)
                                    audioEngine.enqueueNext(persisted.snapshot())
                                } label: {
                                    Label("Play Next", systemImage: "text.insert")
                                }
                                .tint(accentColor)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button {
                                    let persisted = ensurePersistedTrack(from: snapshot)
                                    audioEngine.appendToQueue(persisted.snapshot())
                                } label: {
                                    Label("Queue", systemImage: "text.append")
                                }
                                .tint(.indigo)
                            }
                            .contextMenu {
                                Button {
                                    let persisted = ensurePersistedTrack(from: snapshot)
                                    audioEngine.enqueueNext(persisted.snapshot())
                                } label: {
                                    Label("Play Next", systemImage: "text.insert")
                                }

                                Button {
                                    let persisted = ensurePersistedTrack(from: snapshot)
                                    audioEngine.appendToQueue(persisted.snapshot())
                                } label: {
                                    Label("Add to Queue", systemImage: "text.append")
                                }

                                Button {
                                    pendingPlaylistSnapshot = snapshot
                                } label: {
                                    Label("Add to Playlist", systemImage: "plus.square.on.square")
                                }

                                Button {
                                    Task { await saveTrackOffline(snapshot) }
                                } label: {
                                    Label("Save Offline", systemImage: "arrow.down.circle")
                                }

                                Button {
                                    let persisted = ensurePersistedTrack(from: snapshot)
                                    persisted.isFavorite.toggle()
                                    try? modelContext.save()
                                } label: {
                                    Label("Toggle Favorite", systemImage: "heart")
                                }
                            }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.interactively)
            }
        }
    }

    private func searchRow(snapshot: TrackSnapshot, index: Int) -> some View {
        Button {
            HapticsManager.shared.selectionTick()
            let persisted = ensurePersistedTrack(from: snapshot)
            let queueSnapshots = displayedResults.map { item in
                item.id == snapshot.id ? persisted.snapshot() : item
            }
            Task {
                await audioEngine.play(tracks: queueSnapshots, startIndex: index)
            }
        } label: {
            HStack(spacing: 12) {
                ArtworkView(
                    artworkData: snapshot.cachedArtworkData,
                    artworkURL: snapshot.artworkURL,
                    cornerRadius: 10,
                    accentColor: accentColor
                )
                .frame(width: 50, height: 50)

                VStack(alignment: .leading, spacing: 3) {
                    Text(snapshot.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(snapshot.artist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        if snapshot.duration > 0 {
                            Text("· \(OLEDTheme.formatTime(snapshot.duration))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()

                if offlineSavingIDs.contains(snapshot.id) {
                    ProgressView()
                        .tint(accentColor)
                } else {
                    Text(snapshot.source.sourceTypeLabel.uppercased())
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(accentColor.opacity(0.14)))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Bottom Thumb-Reachable Search Controls

    private var bottomSearchControls: some View {
        VStack(spacing: 10) {
            Picker("Source", selection: $selectedSource) {
                ForEach(SearchSourceTab.allCases) { source in
                    Text(source.rawValue).tag(source)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)

                TextField("Search songs, artists, or vibes...", text: $queryText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(.white)
                    .submitLabel(.search)
                    .onSubmit {
                        scheduleDebouncedSearch(query: queryText, source: selectedSource, immediate: true)
                    }

                if isSearching {
                    ProgressView()
                        .tint(accentColor)
                        .scaleEffect(0.8)
                } else if !queryText.isEmpty {
                    Button {
                        queryText = ""
                        remoteResults = []
                        searchError = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(OLEDTheme.surfaceElevated)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(OLEDTheme.hairline, lineWidth: 0.5)
                    )
            )
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .background(OLEDTheme.canvas)
    }

    // MARK: - Debounced Search & Persistence Helpers

    private func scheduleDebouncedSearch(query: String, source: SearchSourceTab, immediate: Bool = false) {
        searchTask?.cancel()
        searchError = nil

        guard source != .library else {
            isSearching = false
            return
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            remoteResults = []
            isSearching = false
            return
        }

        searchTask = Task {
            if !immediate {
                try? await Task.sleep(for: .milliseconds(350))
            }
            guard !Task.isCancelled else { return }

            await MainActor.run {
                isSearching = true
                searchError = nil
            }

            do {
                let results: [TrackSnapshot]
                switch source {
                case .youtube:
                    results = try await InnerTubeService.shared.searchTracks(query: trimmed)
                case .audius:
                    results = try await AudiusService.shared.searchTracks(query: trimmed)
                case .library:
                    results = []
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    remoteResults = results
                    isSearching = false
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    searchError = error.localizedDescription
                    isSearching = false
                }
            }
        }
    }

    @discardableResult
    private func ensurePersistedTrack(from snapshot: TrackSnapshot) -> Track {
        if let existing = libraryTracks.first(where: { $0.source == snapshot.source }) {
            return existing
        }
        let created = Track(
            id: snapshot.id,
            title: snapshot.title,
            artist: snapshot.artist,
            album: snapshot.album,
            duration: snapshot.duration,
            source: snapshot.source,
            artworkURL: snapshot.artworkURL,
            cachedArtworkData: snapshot.cachedArtworkData,
            isSavedOffline: snapshot.isSavedOffline,
            offlineRelativePath: snapshot.offlineRelativePath
        )
        modelContext.insert(created)
        try? modelContext.save()
        return created
    }

    private func saveTrackOffline(_ snapshot: TrackSnapshot) async {
        offlineSavingIDs.insert(snapshot.id)
        defer { offlineSavingIDs.remove(snapshot.id) }

        let persisted = ensurePersistedTrack(from: snapshot)
        do {
            let cachedURL: URL
            let fileName: String
            switch snapshot.source {
            case .localFile:
                return
            case .youtubeInnerTube(let videoID):
                cachedURL = try await InnerTubeService.shared.fetchCachedAudioURL(for: videoID)
                fileName = "\(videoID)_140.m4a"
            case .audiusStream(let trackID):
                cachedURL = try await AudiusService.shared.fetchCachedAudioURL(for: trackID)
                fileName = "audius_\(trackID).m4a"
            }

            let relativePath = try await StreamCacheManager.shared.promoteToOffline(
                cachedURL: cachedURL,
                fileName: fileName
            )
            persisted.isSavedOffline = true
            persisted.offlineRelativePath = relativePath
            try? modelContext.save()
            HapticsManager.shared.swipeQueueConfirm()
        } catch {
            searchError = error.localizedDescription
        }
    }
}

/// Compact modal sheet for adding a search result to an existing SwiftData Playlist.
private struct AddToPlaylistSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Track.dateAdded, order: .reverse) private var existingTracks: [Track]

    let snapshot: TrackSnapshot
    let playlists: [Playlist]
    var accentColor: Color

    var body: some View {
        NavigationStack {
            List {
                if playlists.isEmpty {
                    Text("No custom playlists yet. Create one in Library first.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .listRowBackground(OLEDTheme.canvas)
                } else {
                    ForEach(playlists) { playlist in
                        Button {
                            addTrack(to: playlist)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: playlist.symbolName)
                                    .foregroundStyle(Color(hex: playlist.accentHex))
                                    .frame(width: 32, height: 32)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(Color(hex: playlist.accentHex).opacity(0.16))
                                    )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                    Text("\(playlist.tracks.count) tracks")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .listRowBackground(OLEDTheme.surfaceCard)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(OLEDTheme.canvas)
            .navigationTitle("Add to Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func addTrack(to playlist: Playlist) {
        let track: Track
        if let match = existingTracks.first(where: { $0.source == snapshot.source }) {
            track = match
        } else {
            track = Track(
                id: snapshot.id,
                title: snapshot.title,
                artist: snapshot.artist,
                album: snapshot.album,
                duration: snapshot.duration,
                source: snapshot.source,
                artworkURL: snapshot.artworkURL,
                cachedArtworkData: snapshot.cachedArtworkData
            )
            modelContext.insert(track)
        }

        if !playlist.tracks.contains(where: { $0.id == track.id }) {
            playlist.tracks.append(track)
            playlist.trackOrderIDs.append(track.id)
        }
        try? modelContext.save()
        HapticsManager.shared.swipeQueueConfirm()
    }
}
