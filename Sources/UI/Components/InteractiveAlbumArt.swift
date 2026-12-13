import SwiftUI

/// Display presentation mode for InteractiveAlbumArt.
enum ArtworkDisplayMode: String, CaseIterable, Identifiable {
    case cover = "Cover"
    case vinyl = "Vinyl"

    var id: String { rawValue }
}

/// 340x340pt interactive Cover (3D tilt, swipe-to-skip, double-tap favorite) and grooved Vinyl + Tonearm player.
struct InteractiveAlbumArt: View {
    let artworkData: Data?
    let artworkURL: String?
    let isPlaying: Bool
    let isVisualRenderingActive: Bool
    let isFavorite: Bool
    let accentColor: Color
    let onSkipNext: () -> Void
    let onSkipPrevious: () -> Void
    let onToggleFavorite: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayMode: ArtworkDisplayMode = .cover
    @State private var dragOffset: CGSize = .zero
    @State private var tiltX: Double = 0
    @State private var tiltY: Double = 0
    @State private var showFavoriteBurst = false
    @State private var vinylAngleOffset: Double = 0
    @State private var vinylSpinStartDate: Date?

    var body: some View {
        VStack(spacing: 14) {
            Picker("Artwork Style", selection: $displayMode) {
                ForEach(ArtworkDisplayMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 180)
            .onChange(of: displayMode) { _, newValue in
                HapticsManager.shared.selectionTick()
                if newValue == .vinyl && isPlaying {
                    HapticsManager.shared.vinylNeedleDrop()
                    vinylSpinStartDate = Date()
                }
            }

            ZStack {
                if displayMode == .cover {
                    coverCard
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                } else {
                    vinylTurntable
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                if showFavoriteBurst {
                    Image(systemName: isFavorite ? "heart.fill" : "heart.slash.fill")
                        .font(.system(size: 56, weight: .bold))
                        .foregroundStyle(isFavorite ? .pink : .white)
                        .shadow(color: .black.opacity(0.6), radius: 12)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 340, height: 340)
            .animation(.spring(response: 0.36, dampingFraction: 0.82), value: displayMode)
        }
        .onChange(of: isPlaying) { _, nowPlaying in
            if nowPlaying {
                vinylSpinStartDate = Date()
                if displayMode == .vinyl {
                    HapticsManager.shared.vinylNeedleDrop()
                }
            } else if let start = vinylSpinStartDate {
                vinylAngleOffset = (vinylAngleOffset + Date().timeIntervalSince(start) * 32.0)
                    .truncatingRemainder(dividingBy: 360.0)
                vinylSpinStartDate = nil
            }
        }
        .onAppear {
            if isPlaying {
                vinylSpinStartDate = Date()
            }
        }
    }

    // MARK: - Cover Mode (3D Tilt + Swipe-to-Skip + Double-Tap Favorite)

    private var coverCard: some View {
        ArtworkView(
            artworkData: artworkData,
            artworkURL: artworkURL,
            cornerRadius: 24,
            symbolName: "music.note",
            accentColor: accentColor
        )
        .frame(width: 340, height: 340)
        .shadow(color: accentColor.opacity(0.18), radius: 28, y: 12)
        .offset(x: dragOffset.width * 0.55)
        .rotation3DEffect(
            .degrees(tiltX),
            axis: (x: 1, y: 0, z: 0),
            perspective: 0.65
        )
        .rotation3DEffect(
            .degrees(tiltY),
            axis: (x: 0, y: 1, z: 0),
            perspective: 0.65
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onToggleFavorite()
            HapticsManager.shared.selectionTick()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.65)) {
                showFavoriteBurst = true
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(650))
                withAnimation(.easeOut(duration: 0.25)) {
                    showFavoriteBurst = false
                }
            }
        }
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in
                    dragOffset = value.translation
                    if !reduceMotion {
                        tiltY = max(-14, min(14, Double(value.translation.width) / 14.0))
                        tiltX = max(-14, min(14, -Double(value.translation.height) / 14.0))
                    }
                }
                .onEnded { value in
                    if value.translation.width < -90 {
                        HapticsManager.shared.selectionTick()
                        onSkipNext()
                    } else if value.translation.width > 90 {
                        HapticsManager.shared.selectionTick()
                        onSkipPrevious()
                    }
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.72)) {
                        dragOffset = .zero
                        tiltX = 0
                        tiltY = 0
                    }
                }
        )
    }

    // MARK: - Vinyl Mode (Grooved Spinning Disc + Animated Tonearm)

    private var vinylTurntable: some View {
        let shouldSpin = isPlaying && isVisualRenderingActive && !reduceMotion

        return TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !shouldSpin)) { timeline in
            let activeRotation: Double = {
                guard shouldSpin, let start = vinylSpinStartDate else {
                    return vinylAngleOffset
                }
                let elapsed = timeline.date.timeIntervalSince(start)
                return vinylAngleOffset + elapsed * 32.0
            }()

            ZStack(alignment: .topTrailing) {
                ZStack {
                    // Outer vinyl platter
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color(hex: "#18181D"),
                                    Color.black,
                                    Color(hex: "#121216"),
                                    Color.black
                                ],
                                center: .center,
                                startRadius: 56,
                                endRadius: 162
                            )
                        )
                        .frame(width: 320, height: 320)
                        .overlay(
                            Circle()
                                .stroke(OLEDTheme.hairline, lineWidth: 0.8)
                        )

                    // Concentric record grooves
                    ForEach([82, 98, 114, 130, 146], id: \.self) { radius in
                        Circle()
                            .stroke(Color.white.opacity(0.06), lineWidth: 0.5)
                            .frame(width: CGFloat(radius * 2), height: CGFloat(radius * 2))
                    }

                    // Center label artwork
                    ArtworkView(
                        artworkData: artworkData,
                        artworkURL: artworkURL,
                        cornerRadius: 62,
                        symbolName: "opticaldisc",
                        accentColor: accentColor
                    )
                    .frame(width: 124, height: 124)
                    .clipShape(Circle())

                    // Spindle dot
                    Circle()
                        .fill(Color.black)
                        .frame(width: 14, height: 14)
                        .overlay(Circle().stroke(Color.white.opacity(0.45), lineWidth: 1))
                }
                .rotationEffect(.degrees(activeRotation))
                .frame(width: 340, height: 340)

                // Tonearm pivot + needle arm
                tonearmView(engaged: isPlaying)
                    .padding(.top, 10)
                    .padding(.trailing, 12)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                onToggleFavorite()
                HapticsManager.shared.selectionTick()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.65)) {
                    showFavoriteBurst = true
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(650))
                    withAnimation(.easeOut(duration: 0.25)) {
                        showFavoriteBurst = false
                    }
                }
            }
        }
    }

    private func tonearmView(engaged: Bool) -> some View {
        ZStack(alignment: .top) {
            Circle()
                .fill(OLEDTheme.surfaceElevated)
                .frame(width: 28, height: 28)
                .overlay(Circle().stroke(Color.white.opacity(0.28), lineWidth: 1))

            VStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.white.opacity(0.85))
                    .frame(width: 3.5, height: 112)
                RoundedRectangle(cornerRadius: 2)
                    .fill(accentColor)
                    .frame(width: 9, height: 16)
            }
            .offset(y: 14)
        }
        .rotationEffect(.degrees(engaged ? 22 : -4), anchor: .top)
        .animation(.spring(response: 0.48, dampingFraction: 0.78), value: engaged)
        .allowsHitTesting(false)
    }
}
