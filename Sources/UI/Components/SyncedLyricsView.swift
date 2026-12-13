import SwiftUI

/// Depth-of-field timestamped lyrics view with 24pt bold active line and tap-to-seek.
struct SyncedLyricsView: View {
    let track: TrackSnapshot
    let currentTime: TimeInterval
    let isVisualRenderingActive: Bool
    var accentColor: Color = OLEDTheme.accentDefault
    let onSeek: (TimeInterval) -> Void

    @State private var document: LyricsDocument?
    @State private var isLoading = false

    var body: some View {
        Group {
            if isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(accentColor)
                    Text("Fetching lyrics...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let document, document.isSynced, !document.lines.isEmpty {
                syncedScrollView(lines: document.lines)
            } else if let plain = document?.plainLyrics, !plain.isEmpty {
                ScrollView {
                    Text(plain)
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineSpacing(8)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 28)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text("No Lyrics Available")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Instrumental or lyrics not found on LRCLIB.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: track.id) {
            isLoading = true
            document = await LRCLIBService.shared.fetchLyrics(
                title: track.title,
                artist: track.artist,
                duration: track.duration
            )
            isLoading = false
        }
    }

    private func syncedScrollView(lines: [LyricLine]) -> some View {
        let activeIndex = LRCLIBService.activeLineIndex(in: lines, at: currentTime)

        return ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 20) {
                    Spacer().frame(height: 60)

                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                        let isActive = index == activeIndex
                        let distance = activeIndex.map { abs($0 - index) } ?? 3
                        let blurAmount: CGFloat = (!isActive && isVisualRenderingActive)
                            ? min(3.8, CGFloat(distance) * 0.85)
                            : 0
                        let textOpacity: Double = isActive ? 1.0 : max(0.24, 0.68 - Double(distance) * 0.14)

                        Button {
                            HapticsManager.shared.selectionTick()
                            onSeek(line.timestamp)
                        } label: {
                            Text(line.text)
                                .font(.system(size: isActive ? 24 : 20, weight: isActive ? .bold : .semibold, design: .rounded))
                                .foregroundStyle(isActive ? Color.white : Color.white.opacity(textOpacity))
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .scaleEffect(isActive ? 1.0 : 0.96, anchor: .leading)
                                .blur(radius: blurAmount)
                                .animation(.easeOut(duration: 0.22), value: activeIndex)
                        }
                        .buttonStyle(.plain)
                        .id(line.id)
                    }

                    Spacer().frame(height: 100)
                }
                .padding(.horizontal, 16)
            }
            .onChange(of: activeIndex) { _, newIndex in
                guard isVisualRenderingActive,
                      let newIndex,
                      lines.indices.contains(newIndex) else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(lines[newIndex].id, anchor: .center)
                }
            }
        }
    }
}
