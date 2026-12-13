import SwiftUI

/// Thumb-zone anchored persistent mini-player pill positioned directly above FloatingTabDock.
struct MiniPlayerBar: View {
    let audioEngine: AudioEngineManager
    var accentColor: Color = OLEDTheme.accentDefault
    let onExpand: () -> Void

    var body: some View {
        if let track = audioEngine.currentTrack {
            let progress = audioEngine.duration > 0
                ? min(1.0, max(0.0, audioEngine.currentTime / audioEngine.duration))
                : 0.0

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    ArtworkView(
                        artworkData: track.cachedArtworkData,
                        artworkURL: track.artworkURL,
                        cornerRadius: 10,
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

                    Spacer(minLength: 8)

                    if audioEngine.isLoadingTrack {
                        ProgressView()
                            .tint(accentColor)
                            .frame(width: 34, height: 34)
                    } else {
                        Button {
                            audioEngine.togglePlayPause()
                        } label: {
                            Image(systemName: audioEngine.isPlaying ? "pause.fill" : "play.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(audioEngine.isPlaying ? "Pause" : "Play")
                    }

                    Button {
                        HapticsManager.shared.selectionTick()
                        Task {
                            await audioEngine.skipToNext()
                        }
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 34, height: 38)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Next Track")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                        Rectangle()
                            .fill(accentColor)
                            .frame(width: proxy.size.width * progress)
                    }
                }
                .frame(height: 2)
                .padding(.horizontal, 14)
            }
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(OLEDTheme.surfaceElevated.opacity(0.92))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(OLEDTheme.hairline, lineWidth: 0.5)
                    )
            )
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture {
                HapticsManager.shared.selectionTick()
                onExpand()
            }
            .padding(.horizontal, 16)
        }
    }
}
