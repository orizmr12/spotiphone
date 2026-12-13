import SwiftUI

/// High-contrast oversized minimalist Driving & Gym mode on pure #000000.
struct DrivingModeView: View {
    @Environment(\.dismiss) private var dismiss
    let audioEngine: AudioEngineManager
    var accentColor: Color = OLEDTheme.accentDefault
    let onToggleFavorite: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            HStack {
                Label("DRIVING MODE", systemImage: "car.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accentColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(OLEDTheme.surfaceElevated))

                Spacer()

                Button {
                    HapticsManager.shared.selectionTick()
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Exit Driving Mode")
            }
            .padding(.top, 16)

            Spacer()

            if let track = audioEngine.currentTrack {
                VStack(spacing: 12) {
                    ArtworkView(
                        artworkData: track.cachedArtworkData,
                        artworkURL: track.artworkURL,
                        cornerRadius: 20,
                        accentColor: accentColor
                    )
                    .frame(width: 140, height: 140)

                    Text(track.title)
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                    Text(track.artist)
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 20)
            } else {
                Text("Nothing Playing")
                    .font(.title.bold())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            // Progress bar
            VStack(spacing: 8) {
                ProgressView(
                    value: audioEngine.duration > 0 ? min(1.0, audioEngine.currentTime / audioEngine.duration) : 0
                )
                .tint(accentColor)
                .scaleEffect(y: 2.0)

                HStack {
                    Text(OLEDTheme.formatTime(audioEngine.currentTime))
                    Spacer()
                    Text(OLEDTheme.formatTime(audioEngine.duration))
                }
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)

            // Oversized touch targets for eyes-free / glove-friendly control
            HStack(spacing: 28) {
                Button {
                    HapticsManager.shared.selectionTick()
                    Task { await audioEngine.skipToPrevious() }
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 88, height: 88)
                        .background(Circle().fill(OLEDTheme.surfaceElevated))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Previous Track")

                Button {
                    audioEngine.togglePlayPause()
                } label: {
                    Image(systemName: audioEngine.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 46, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 112, height: 112)
                        .background(Circle().fill(accentColor))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(audioEngine.isPlaying ? "Pause" : "Play")

                Button {
                    HapticsManager.shared.selectionTick()
                    Task { await audioEngine.skipToNext() }
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 88, height: 88)
                        .background(Circle().fill(OLEDTheme.surfaceElevated))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Next Track")
            }

            Button {
                onToggleFavorite()
            } label: {
                let isFav = audioEngine.currentTrack?.isFavorite ?? false
                Label(isFav ? "Favorited" : "Favorite Track", systemImage: isFav ? "heart.fill" : "heart")
                    .font(.headline)
                    .foregroundStyle(isFav ? Color(hex: "#F472B6") : .white)
                    .padding(.horizontal, 26)
                    .padding(.vertical, 14)
                    .background(
                        Capsule()
                            .fill(OLEDTheme.surfaceElevated)
                            .overlay(Capsule().stroke(OLEDTheme.hairline, lineWidth: 0.5))
                    )
            }
            .buttonStyle(.plain)
            .padding(.bottom, 28)
        }
        .padding(.horizontal, 16)
        .background(OLEDTheme.canvas.ignoresSafeArea())
    }
}
