import SwiftData
import SwiftUI

/// Full playlist manager supporting Smart Playlists, Custom Playlists, batch offline download, drag-to-reorder, and inline metadata editing.
struct PlaylistDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Track.dateAdded, order: .reverse) private var allTracks: [Track]

    private let playlist: Playlist?
    private let smartKind: SmartPlaylistKind?
    let audioEngine: AudioEngineManager

    @State private var editMode: EditMode = .inactive
    @State private var editingTrack: Track?
    @State private var isBatchDownloading = false
    @State private var batchProgress: Double = 0
    @State private var batchStatusText: String?
    @State private var batchErrorMessage: String?

    init(playlist: Playlist, audioEngine: AudioEngineManager) {
        self.playlist = playlist
        self.smartKind = nil
        self.audioEngine = audioEngine
    }

    init(smartKind: SmartPlaylistKind, audioEngine: AudioEngineManager) {
        self.playlist = nil
        self.smartKind = smartKind
        self.audioEngine = audioEngine
    }

    var body: some View {
        List {
            Section {
                headerCard
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 16))
                    .listRowBackground(OLEDTheme.canvas)
                    .listRowSeparator(.hidden)
            }

            if displayedTracks.isEmpty {
                Text("No tracks in this playlist yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .listRowBackground(OLEDTheme.canvas)
            } else {
                Section {
                    ForEach(Array(displayedTracks.enumerated()), id: \.element.id) { index, track in
                        trackRow(track, index: index)
                            .listRowBackground(OLEDTheme.canvas)
                            .listRowSeparatorTint(OLEDTheme.hairline)
                    }
                    .onMove(perform: playlist != nil ? moveTracks : nil)
                    .onDelete(perform: playlist != nil ? removeTracks : nil)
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
        .environment(\.editMode, $editMode)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(OLEDTheme.canvas, for: .navigationBar)
        .toolbar {
            if playlist != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(editMode == .active ? "Done" : "Reorder") {
                        HapticsManager.shared.selectionTick()
                        editMode = (editMode == .active) ? .inactive : .active
                    }
                    .foregroundStyle(accentColor)
                }
            }
        }
        .sheet(item: $editingTrack) { track in
            EditTrackMetadataSheet(track: track, accentColor: accentColor)
                .presentationDetents([.medium])
                .presentationBackground(OLEDTheme.canvas)
        }
    }

    // MARK: - Computed Properties

    private var title: String {
        playlist?.name ?? smartKind?.rawValue ?? "Playlist"
    }

    private var symbolName: String {
        playlist?.symbolName ?? smartKind?.symbolName ?? "music.note.list"
    }

    private var accentColor: Color {
        if let playlist {
            return Color(hex: playlist.accentHex)
        }
        return smartKind?.accentColor ?? OLEDTheme.accentDefault
    }

    private var displayedTracks: [Track] {
        if let playlist {
            return playlist.orderedTracks
        }
        if let smartKind {
            return smartKind.filterTracks(from: allTracks)
        }
        return []
    }

    // MARK: - Subviews

    private var headerCard: some View {
        let tracks = displayedTracks
        let totalDuration = tracks.reduce(0) { $0 + $1.duration }

        return VStack(spacing: 14) {
            Image(systemName: symbolName)
                .font(.system(size: 38, weight: .bold))
                .foregroundStyle(accentColor)
                .frame(width: 82, height: 82)
                .background(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(accentColor.opacity(0.15))
                        .overlay(
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .stroke(OLEDTheme.hairline, lineWidth: 0.5)
                        )
                )

            VStack(spacing: 4) {
                Text(title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                if let subtitle = playlist?.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text("\(tracks.count) tracks · \(OLEDTheme.formatTime(totalDuration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button {
                    playAll(shuffled: false)
                } label: {
                    Label("Play All", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(accentColor))
                }
                .buttonStyle(.plain)
                .disabled(tracks.isEmpty)

                Button {
                    playAll(shuffled: true)
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            Capsule()
                                .fill(OLEDTheme.surfaceElevated)
                                .overlay(Capsule().stroke(OLEDTheme.hairline, lineWidth: 0.5))
                        )
                }
                .buttonStyle(.plain)
                .disabled(tracks.isEmpty)
            }

            if tracks.contains(where: { !$0.isSavedOffline }) {
                Button {
                    Task { await downloadEntirePlaylistOffline() }
                } label: {
                    HStack(spacing: 8) {
                        if isBatchDownloading {
                            ProgressView()
                                .tint(accentColor)
                                .scaleEffect(0.8)
                        } else {
                            Image(systemName: "arrow.down.circle.fill")
                                .foregroundStyle(accentColor)
                        }
                        Text(isBatchDownloading ? (batchStatusText ?? "Downloading...") : "Download Entire Playlist Offline")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(OLEDTheme.surfaceCard)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(OLEDTheme.hairline, lineWidth: 0.5)
                            )
                    )
                }
                .buttonStyle(.plain)
                .disabled(isBatchDownloading)
            }

            if isBatchDownloading {
                ProgressView(value: batchProgress)
                    .tint(accentColor)
            }

            if let batchErrorMessage {
                Text(batchErrorMessage)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(OLEDTheme.surfaceCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(OLEDTheme.hairline, lineWidth: 0.5)
                )
        )
    }

    private func trackRow(_ track: Track, index: Int) -> some View {
        Button {
            HapticsManager.shared.selectionTick()
            let snapshots = displayedTracks.map { $0.snapshot() }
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
                .frame(width: 46, height: 46)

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

                Text(OLEDTheme.formatTime(track.duration))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                audioEngine.enqueueNext(track.snapshot())
            } label: {
                Label("Play Next", systemImage: "text.insert")
            }
            Button {
                audioEngine.appendToQueue(track.snapshot())
            } label: {
                Label("Add to Queue", systemImage: "text.append")
            }
            Button {
                editingTrack = track
            } label: {
                Label("Edit Metadata", systemImage: "pencil")
            }
            Button {
                track.isFavorite.toggle()
                try? modelContext.save()
            } label: {
                Label(
                    track.isFavorite ? "Unfavorite" : "Favorite",
                    systemImage: track.isFavorite ? "heart.slash" : "heart"
                )
            }
            if !track.isSavedOffline {
                Button {
                    Task { _ = await saveSingleTrackOffline(track) }
                } label: {
                    Label("Save Offline", systemImage: "arrow.down.circle")
                }
            }
        }
    }

    // MARK: - Actions

    private func playAll(shuffled: Bool) {
        let snapshots = displayedTracks.map { $0.snapshot() }
        guard !snapshots.isEmpty else { return }
        HapticsManager.shared.selectionTick()
        if shuffled && !audioEngine.isShuffled {
            audioEngine.toggleShuffle()
        } else if !shuffled && audioEngine.isShuffled {
            audioEngine.toggleShuffle()
        }
        let startIndex = shuffled ? Int.random(in: 0..<snapshots.count) : 0
        Task {
            await audioEngine.play(tracks: snapshots, startIndex: startIndex)
        }
    }

    private func moveTracks(from source: IndexSet, to destination: Int) {
        guard let playlist else { return }
        var currentIDs = playlist.orderedTracks.map(\.id)
        currentIDs.move(fromOffsets: source, toOffset: destination)
        playlist.trackOrderIDs = currentIDs
        try? modelContext.save()
        HapticsManager.shared.selectionTick()
    }

    private func removeTracks(at offsets: IndexSet) {
        guard let playlist else { return }
        let ordered = playlist.orderedTracks
        let idsToRemove = Set(offsets.compactMap { ordered.indices.contains($0) ? ordered[$0].id : nil })
        playlist.tracks.removeAll { idsToRemove.contains($0.id) }
        playlist.trackOrderIDs.removeAll { idsToRemove.contains($0) }
        try? modelContext.save()
    }

    private func downloadEntirePlaylistOffline() async {
        let pending = displayedTracks.filter { !$0.isSavedOffline }
        guard !pending.isEmpty else { return }

        isBatchDownloading = true
        batchProgress = 0
        batchErrorMessage = nil
        defer {
            isBatchDownloading = false
            batchStatusText = nil
        }

        for (offset, track) in pending.enumerated() {
            batchStatusText = "Downloading \(offset + 1) of \(pending.count)..."
            _ = await saveSingleTrackOffline(track)
            batchProgress = Double(offset + 1) / Double(pending.count)
        }
        HapticsManager.shared.swipeQueueConfirm()
    }

    private func saveSingleTrackOffline(_ track: Track) async -> Bool {
        do {
            let cachedURL: URL
            let fileName: String
            switch track.source {
            case .localFile(let relativePath):
                track.isSavedOffline = true
                track.offlineRelativePath = relativePath
                try? modelContext.save()
                return true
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
            track.isSavedOffline = true
            track.offlineRelativePath = relativePath
            try? modelContext.save()
            return true
        } catch {
            batchErrorMessage = error.localizedDescription
            return false
        }
    }
}

/// Inline modal sheet for editing a Track's title, artist, and album metadata.
private struct EditTrackMetadataSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let track: Track
    var accentColor: Color

    @State private var title: String
    @State private var artist: String
    @State private var album: String

    init(track: Track, accentColor: Color) {
        self.track = track
        self.accentColor = accentColor
        _title = State(initialValue: track.title)
        _artist = State(initialValue: track.artist)
        _album = State(initialValue: track.album)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Track Metadata") {
                    TextField("Title", text: $title)
                        .foregroundStyle(.white)
                    TextField("Artist", text: $artist)
                        .foregroundStyle(.white)
                    TextField("Album", text: $album)
                        .foregroundStyle(.white)
                }
                .listRowBackground(OLEDTheme.surfaceCard)
            }
            .scrollContentBackground(.hidden)
            .background(OLEDTheme.canvas)
            .navigationTitle("Edit Metadata")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !cleanTitle.isEmpty {
                            track.title = cleanTitle
                        }
                        if !cleanArtist.isEmpty {
                            track.artist = cleanArtist
                        }
                        track.album = album.trimmingCharacters(in: .whitespacesAndNewlines)
                        try? modelContext.save()
                        HapticsManager.shared.swipeQueueConfirm()
                        dismiss()
                    }
                    .foregroundStyle(accentColor)
                }
            }
        }
    }
}
