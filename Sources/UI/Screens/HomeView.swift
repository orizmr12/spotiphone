import SwiftData
import SwiftUI

/// True-Black OLED Home screen featuring a 2x4 Quick Picks grid, Heavy Rotation shelf, and Recently Played list.
struct HomeView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Track.dateAdded, order: .reverse) private var allTracks: [Track]
    @Query(sort: \PlayHistoryEvent.playedAt, order: .reverse) private var historyEvents: [PlayHistoryEvent]

    let audioEngine: AudioEngineManager
    var accentColor: Color = OLEDTheme.accentDefault
    let onNavigateToSearch: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 28) {
                    if allTracks.isEmpty {
                        emptyLibraryCard
                    } else {
                        quickPicksSection
                        if !heavyRotationTracks.isEmpty {
                            heavyRotationSection
                        }
                        if !recentlyPlayedTracks.isEmpty {
                            recentlyPlayedSection
                        }
                    }

                    Color.clear.frame(height: OLEDTheme.bottomDockClearance)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
            }
            .background(OLEDTheme.canvas.ignoresSafeArea())
            .navigationTitle("Listen Now")
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(OLEDTheme.canvas, for: .navigationBar)
        }
    }

    // MARK: - Computed Collections

    private var quickPickTracks: [Track] {
        let prioritized = allTracks.sorted { lhs, rhs in
            if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite && !rhs.isFavorite }
            if lhs.playCount != rhs.playCount { return lhs.playCount > rhs.playCount }
            return lhs.dateAdded > rhs.dateAdded
        }
        return Array(prioritized.prefix(8))
    }

    private var heavyRotationTracks: [Track] {
        let played = allTracks.filter { $0.playCount > 0 }
            .sorted { $0.playCount > $1.playCount }
        return Array((played.isEmpty ? allTracks : played).prefix(10))
    }

    private var recentlyPlayedTracks: [Track] {
        let lookup = Dictionary(uniqueKeysWithValues: allTracks.map { ($0.id, $0) })
        var seen = Set<UUID>()
        var ordered: [Track] = []

        for event in historyEvents {
            if let track = lookup[event.trackID], seen.insert(track.id).inserted {
                ordered.append(track)
            }
            if ordered.count >= 12 { break }
        }

        if ordered.isEmpty {
            return allTracks
                .filter { $0.lastPlayedAt != nil }
                .sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
        }
        return ordered
    }

    // MARK: - Sections

    private var emptyLibraryCard: some View {
        VStack(spacing: 16) {
            Image(systemName: "waveform.and.magnifyingglass")
                .font(.system(size: 44))
                .foregroundStyle(accentColor)

            Text("True-Black OLED Audio")
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)

            Text("Search YouTube audio (itag 140), explore Audius indie tracks, or import MP3/FLAC/M4A files in Library.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button {
                HapticsManager.shared.selectionTick()
                onNavigateToSearch()
            } label: {
                Label("Find Music", systemImage: "magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(accentColor))
            }
            .buttonStyle(.plain)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(OLEDTheme.surfaceCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(OLEDTheme.hairline, lineWidth: 0.5)
                )
        )
        .padding(.top, 36)
    }

    private var quickPicksSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Quick Picks")
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)

            let columns = [
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10)
            ]

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(Array(quickPickTracks.enumerated()), id: \.element.id) { index, track in
                    Button {
                        playTrack(at: index, in: quickPickTracks)
                    } label: {
                        HStack(spacing: 10) {
                            ArtworkView(
                                artworkData: track.cachedArtworkData,
                                artworkURL: track.artworkURL,
                                cornerRadius: 8,
                                accentColor: accentColor
                            )
                            .frame(width: 46, height: 46)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(track.artist)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(OLEDTheme.surfaceCard)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .stroke(OLEDTheme.hairline, lineWidth: 0.5)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var heavyRotationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Heavy Rotation")
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(Array(heavyRotationTracks.enumerated()), id: \.element.id) { index, track in
                        Button {
                            playTrack(at: index, in: heavyRotationTracks)
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ArtworkView(
                                    artworkData: track.cachedArtworkData,
                                    artworkURL: track.artworkURL,
                                    cornerRadius: 16,
                                    accentColor: accentColor
                                )
                                .frame(width: 144, height: 144)

                                Text(track.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)

                                Text(track.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 144, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var recentlyPlayedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recently Played")
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)

            LazyVStack(spacing: 8) {
                ForEach(Array(recentlyPlayedTracks.enumerated()), id: \.element.id) { index, track in
                    Button {
                        playTrack(at: index, in: recentlyPlayedTracks)
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(
                                artworkData: track.cachedArtworkData,
                                artworkURL: track.artworkURL,
                                cornerRadius: 10,
                                accentColor: accentColor
                            )
                            .frame(width: 50, height: 50)

                            VStack(alignment: .leading, spacing: 3) {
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
                                    .foregroundStyle(accentColor)
                            }

                            Text(OLEDTheme.formatTime(track.duration))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(OLEDTheme.surfaceCard)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .stroke(OLEDTheme.hairline, lineWidth: 0.5)
                                )
                        )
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
                            track.isFavorite.toggle()
                            try? modelContext.save()
                        } label: {
                            Label(
                                track.isFavorite ? "Unfavorite" : "Favorite",
                                systemImage: track.isFavorite ? "heart.slash" : "heart"
                            )
                        }
                    }
                }
            }
        }
    }

    private func playTrack(at index: Int, in list: [Track]) {
        HapticsManager.shared.selectionTick()
        let snapshots = list.map { $0.snapshot() }
        Task {
            await audioEngine.play(tracks: snapshots, startIndex: index)
        }
    }
}
