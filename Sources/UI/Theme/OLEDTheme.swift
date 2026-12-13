import SwiftUI
import UIKit

/// True-Black OLED design tokens tailored for the iPhone 17 Pro Max 6.9-inch Super Retina XDR panel.
enum OLEDTheme {
    /// Pure #000000 canvas so LTPO OLED pixels physically power off.
    static let canvas = Color.black

    /// Subtle dark card surface (#0E0E11).
    static let surfaceCard = Color(hex: "#0E0E11")

    /// Elevated sheet / glass pill backing (#16161A).
    static let surfaceElevated = Color(hex: "#16161A")

    /// Crisp 0.5pt hairline border separating true-black surfaces.
    static let hairline = Color.white.opacity(0.11)

    /// Default electric sky accent tint.
    static let accentDefault = Color(hex: "#38BDF8")

    /// Clearance above the bottom FloatingTabDock + MiniPlayerBar stack.
    static let bottomDockClearance: CGFloat = 136

    /// Curated OLED accent hex palette for custom playlists.
    static let playlistPaletteHexes: [String] = [
        "#38BDF8",
        "#A78BFA",
        "#34D399",
        "#F472B6",
        "#FB923C",
        "#FACC15",
        "#F87171",
        "#E2E8F0"
    ]

    /// Curated SF Symbol choices for custom playlists.
    static let playlistSymbols: [String] = [
        "music.note.list",
        "headphones",
        "sparkles",
        "flame.fill",
        "moon.stars.fill",
        "bolt.fill",
        "car.fill",
        "figure.run",
        "waveform",
        "heart.fill"
    ]

    /// Formats seconds as `M:SS` or `H:MM:SS`.
    static func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// Formats byte count cleanly for storage readouts.
    static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB, .useKB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }
}

extension Color {
    /// Safe hex color initializer supporting 6-digit RGB hex strings with or without `#`.
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var rgb: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&rgb)

        let r, g, b: Double
        switch cleaned.count {
        case 6:
            r = Double((rgb & 0xFF0000) >> 16) / 255.0
            g = Double((rgb & 0x00FF00) >> 8) / 255.0
            b = Double(rgb & 0x0000FF) / 255.0
        default:
            r = 0.22
            g = 0.74
            b = 0.97
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }
}

/// Audio-only artwork renderer (cached Data -> remote URL -> True-Black SF Symbol placeholder). Never renders video.
struct ArtworkView: View {
    let artworkData: Data?
    let artworkURL: String?
    var cornerRadius: CGFloat = 12
    var symbolName: String = "music.note"
    var accentColor: Color = OLEDTheme.accentDefault

    var body: some View {
        ZStack {
            OLEDTheme.surfaceElevated

            if let artworkData, let uiImage = UIImage(data: artworkData) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else if let artworkURL, let url = URL(string: artworkURL) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    default:
                        placeholderIcon
                    }
                }
            } else {
                placeholderIcon
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(OLEDTheme.hairline, lineWidth: 0.5)
        )
    }

    private var placeholderIcon: some View {
        Image(systemName: symbolName)
            .font(.title3.weight(.semibold))
            .foregroundStyle(accentColor.opacity(0.85))
    }
}
