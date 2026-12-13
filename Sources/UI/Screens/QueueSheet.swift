import SwiftUI

/// Drag-to-reorder Up Next queue, shuffle, and repeat mode sheet.
struct QueueSheet: View {
    @Environment(\.dismiss) private var dismiss
    let audioEngine: AudioEngineManager
    var accentColor: Color = OLEDTheme.accentDefault

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button {
                        audioEngine.toggleShuffle()
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(audioEngine.isShuffled ? .black : .white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                Capsule().fill(audioEngine.isShuffled ? accentColor : OLEDTheme.surfaceElevated)
                            )
                    }
                    .buttonStyle(.plain)

                    Button {
                        audioEngine.cycleRepeatMode()
                    } label: {
                        Label(repeatLabel, systemImage: repeatSymbol)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(audioEngine.repeatMode != .off ? .black : .white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                Capsule().fill(audioEngine.repeatMode != .off ? accentColor : OLEDTheme.surfaceElevated)
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                List {
                    ForEach(Array(audioEngine.queue.enumerated()), id: \.element.id) { index, track in
                        let isCurrent = index == audioEngine.currentIndex

                        Button {
                            HapticsManager.shared.selectionTick()
                            let snapshotQueue = audioEngine.queue
                            Task {
                                await audioEngine.play(tracks: snapshotQueue, startIndex: index)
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
                                        .font(.subheadline.weight(isCurrent ? .bold : .semibold))
                                        .foregroundStyle(isCurrent ? accentColor : .white)
                                        .lineLimit(1)
                                    Text(track.artist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                if isCurrent {
                                    Image(systemName: "waveform")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(accentColor)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(isCurrent ? OLEDTheme.surfaceElevated : OLEDTheme.canvas)
                        .listRowSeparatorTint(OLEDTheme.hairline)
                    }
                    .onMove { source, destination in
                        audioEngine.moveQueueItem(from: source, to: destination)
                    }
                    .onDelete { offsets in
                        audioEngine.removeQueueItem(at: offsets)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.editMode, .constant(.active))
            }
            .background(OLEDTheme.canvas.ignoresSafeArea())
            .navigationTitle("Up Next (\(audioEngine.queue.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(OLEDTheme.canvas, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(accentColor)
                }
            }
        }
    }

    private var repeatLabel: String {
        switch audioEngine.repeatMode {
        case .off:
            return "Repeat Off"
        case .all:
            return "Repeat All"
        case .one:
            return "Repeat One"
        }
    }

    private var repeatSymbol: String {
        switch audioEngine.repeatMode {
        case .off, .all:
            return "repeat"
        case .one:
            return "repeat.1"
        }
    }
}
