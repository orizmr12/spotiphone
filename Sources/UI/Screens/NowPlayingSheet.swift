import SwiftData
import SwiftUI

/// Full-screen 6.9-inch iPhone 17 Pro Max OLED Now Playing sheet with thumb-zone transport, Lyrics, Visualizer, Route Picker, A-B Loop, and Sleep Timer.
struct NowPlayingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var storedTracks: [Track]

    let audioEngine: AudioEngineManager
    var accentColor: Color = OLEDTheme.accentDefault

    @State private var showLyrics = false
    @State private var showQueueSheet = false
    @State private var showEQSheet = false
    @State private var showDrivingMode = false

    @State private var isScrubbing = false
    @State private var scrubValue: TimeInterval = 0

    var body: some View {
        ZStack {
            AmbientMeshBackground(
                artworkData: audioEngine.currentTrack?.cachedArtworkData,
                artworkURL: audioEngine.currentTrack?.artworkURL,
                isActive: audioEngine.isVisualRenderingActive
            )

            VStack(spacing: 14) {
                topBar

                if let track = audioEngine.currentTrack {
                    if showLyrics {
                        SyncedLyricsView(
                            track: track,
                            currentTime: audioEngine.currentTime,
                            isVisualRenderingActive: audioEngine.isVisualRenderingActive,
                            accentColor: accentColor
                        ) { targetTime in
                            audioEngine.seek(to: targetTime)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Spacer(minLength: 4)

                        InteractiveAlbumArt(
                            artworkData: track.cachedArtworkData,
                            artworkURL: track.artworkURL,
                            isPlaying: audioEngine.isPlaying,
                            isVisualRenderingActive: audioEngine.isVisualRenderingActive,
                            isFavorite: track.isFavorite,
                            accentColor: accentColor,
                            onSkipNext: {
                                Task { await audioEngine.skipToNext() }
                            },
                            onSkipPrevious: {
                                Task { await audioEngine.skipToPrevious() }
                            },
                            onToggleFavorite: toggleCurrentTrackFavorite
                        )

                        Spacer(minLength: 4)
                    }

                    SpectrumVisualizerView(
                        magnitudes: audioEngine.fftMagnitudes,
                        isPlaying: audioEngine.isPlaying,
                        isVisualRenderingActive: audioEngine.isVisualRenderingActive,
                        accentColor: accentColor
                    )
                    .frame(height: 36)
                    .padding(.horizontal, 24)

                    // Lower 45% thumb-reachable control cluster
                    VStack(spacing: 16) {
                        trackMetadataRow(track)
                        scrubberSection
                        primaryTransportRow
                        utilityActionRow
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 14)
                } else {
                    Spacer()
                    Text("No Track Loaded")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
        .sheet(isPresented: $showQueueSheet) {
            QueueSheet(audioEngine: audioEngine, accentColor: accentColor)
                .presentationDetents([.medium, .large])
                .presentationBackground(OLEDTheme.canvas)
        }
        .sheet(isPresented: $showEQSheet) {
            EqualizerSheet(audioEngine: audioEngine, accentColor: accentColor)
                .presentationDetents([.large])
                .presentationBackground(OLEDTheme.canvas)
        }
        .fullScreenCover(isPresented: $showDrivingMode) {
            DrivingModeView(
                audioEngine: audioEngine,
                accentColor: accentColor,
                onToggleFavorite: toggleCurrentTrackFavorite
            )
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack {
            Button {
                HapticsManager.shared.selectionTick()
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)

            Spacer()

            Picker("Center Mode", selection: $showLyrics) {
                Text("Art").tag(false)
                Text("Lyrics").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(width: 150)
            .onChange(of: showLyrics) { _, _ in
                HapticsManager.shared.selectionTick()
            }

            Spacer()

            Button {
                HapticsManager.shared.selectionTick()
                showDrivingMode = true
            } label: {
                Image(systemName: "car.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Driving Mode")
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
    }

    // MARK: - Track Info & Scrubber

    private func trackMetadataRow(_ track: TrackSnapshot) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(track.artist)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                toggleCurrentTrackFavorite()
            } label: {
                Image(systemName: track.isFavorite ? "heart.fill" : "heart")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(track.isFavorite ? Color(hex: "#F472B6") : .white.opacity(0.8))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Favorite")
        }
    }

    private var scrubberSection: some View {
        let maxDuration = max(1.0, audioEngine.duration)
        let displayedTime = isScrubbing ? scrubValue : audioEngine.currentTime
        let remaining = max(0, audioEngine.duration - displayedTime)

        return VStack(spacing: 6) {
            Slider(
                value: Binding(
                    get: { min(maxDuration, max(0, displayedTime)) },
                    set: { newVal in
                        isScrubbing = true
                        scrubValue = newVal
                    }
                ),
                in: 0...maxDuration
            ) { editing in
                if !editing && isScrubbing {
                    isScrubbing = false
                    audioEngine.seek(to: scrubValue)
                }
            }
            .tint(accentColor)

            HStack {
                Text(OLEDTheme.formatTime(displayedTime))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer()

                if let a = audioEngine.loopPointA {
                    let bText = audioEngine.loopPointB.map { OLEDTheme.formatTime($0) } ?? "..."
                    Text("A \(OLEDTheme.formatTime(a)) → B \(bText)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(accentColor)
                } else if case .minutes = audioEngine.sleepTimerOption,
                          let sleepRemaining = audioEngine.sleepTimerRemaining {
                    Label(OLEDTheme.formatTime(sleepRemaining), systemImage: "moon.zzz.fill")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(accentColor)
                } else if audioEngine.sleepTimerOption == .endOfTrack {
                    Label("End of Track", systemImage: "moon.zzz.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accentColor)
                }

                Spacer()

                Text("-\(OLEDTheme.formatTime(remaining))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Transport & Utilities

    private var primaryTransportRow: some View {
        HStack(spacing: 22) {
            Button {
                audioEngine.toggleShuffle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(audioEngine.isShuffled ? accentColor : .white.opacity(0.65))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)

            Button {
                HapticsManager.shared.selectionTick()
                Task { await audioEngine.skipToPrevious() }
            } label: {
                Image(systemName: "backward.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
            }
            .buttonStyle(.plain)

            Button {
                audioEngine.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 68, height: 68)

                    if audioEngine.isLoadingTrack {
                        ProgressView()
                            .tint(.black)
                    } else {
                        Image(systemName: audioEngine.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(.black)
                            .offset(x: audioEngine.isPlaying ? 0 : 2)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(audioEngine.isPlaying ? "Pause" : "Play")

            Button {
                HapticsManager.shared.selectionTick()
                Task { await audioEngine.skipToNext() }
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
            }
            .buttonStyle(.plain)

            Button {
                audioEngine.cycleRepeatMode()
            } label: {
                Image(systemName: audioEngine.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(audioEngine.repeatMode != .off ? accentColor : .white.opacity(0.65))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
        }
    }

    private var utilityActionRow: some View {
        HStack {
            AudioRoutePickerButton(tintColor: .white.opacity(0.85), activeTintColor: accentColor)
                .frame(width: 38, height: 38)

            Spacer()

            Menu {
                Button("15 Minutes") { audioEngine.setSleepTimer(.minutes(15)) }
                Button("30 Minutes") { audioEngine.setSleepTimer(.minutes(30)) }
                Button("45 Minutes") { audioEngine.setSleepTimer(.minutes(45)) }
                Button("60 Minutes") { audioEngine.setSleepTimer(.minutes(60)) }
                Button("End of Current Track") { audioEngine.setSleepTimer(.endOfTrack) }
                if audioEngine.sleepTimerOption != .off {
                    Divider()
                    Button("Turn Off Sleep Timer", role: .destructive) {
                        audioEngine.setSleepTimer(.off)
                    }
                }
            } label: {
                Image(systemName: audioEngine.sleepTimerOption == .off ? "moon" : "moon.fill")
                    .font(.title3)
                    .foregroundStyle(audioEngine.sleepTimerOption == .off ? .white.opacity(0.8) : accentColor)
                    .frame(width: 40, height: 40)
            }

            Spacer()

            Button {
                cycleABLoop()
            } label: {
                Text(abButtonLabel)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(audioEngine.loopPointA != nil ? .black : .white.opacity(0.85))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        Capsule().fill(audioEngine.loopPointA != nil ? accentColor : Color.white.opacity(0.1))
                    )
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                HapticsManager.shared.selectionTick()
                showEQSheet = true
            } label: {
                Image(systemName: "slider.vertical.3")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                HapticsManager.shared.selectionTick()
                showQueueSheet = true
            } label: {
                Image(systemName: "list.bullet")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 2)
    }

    private var abButtonLabel: String {
        if audioEngine.loopPointA == nil {
            return "A-B"
        } else if audioEngine.loopPointB == nil {
            return "Set B"
        } else {
            return "A↔B"
        }
    }

    private func cycleABLoop() {
        if audioEngine.loopPointA == nil {
            audioEngine.setLoopPointA()
        } else if audioEngine.loopPointB == nil {
            audioEngine.setLoopPointB()
        } else {
            audioEngine.clearABLoop()
        }
    }

    private func toggleCurrentTrackFavorite() {
        guard var current = audioEngine.currentTrack else { return }
        current.isFavorite.toggle()
        audioEngine.currentTrack = current
        if audioEngine.queue.indices.contains(audioEngine.currentIndex) {
            audioEngine.queue[audioEngine.currentIndex].isFavorite = current.isFavorite
        }

        if let stored = storedTracks.first(where: { $0.id == current.id || $0.source == current.source }) {
            stored.isFavorite = current.isFavorite
            try? modelContext.save()
        }
        HapticsManager.shared.selectionTick()
    }
}
