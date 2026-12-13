import CoreImage
import SwiftUI
import UIKit

/// Slow-breathing 4-color CoreImage CIKMeans ambient mesh layered strictly over #000000 (max 0.28 opacity).
struct AmbientMeshBackground: View {
    let artworkData: Data?
    let artworkURL: String?
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var palette: [Color] = AmbientMeshExtractor.defaultPalette

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isActive || reduceMotion)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            let phase = (isActive && !reduceMotion) ? time * 0.18 : 0.0

            ZStack {
                OLEDTheme.canvas

                GeometryReader { proxy in
                    let w = proxy.size.width
                    let h = proxy.size.height

                    ZStack {
                        meshBlob(
                            color: palette[safe: 0] ?? OLEDTheme.accentDefault,
                            center: UnitPoint(
                                x: 0.28 + 0.12 * cos(phase),
                                y: 0.22 + 0.08 * sin(phase * 0.8)
                            ),
                            radius: max(w, h) * 0.65
                        )
                        meshBlob(
                            color: palette[safe: 1] ?? Color(hex: "#A78BFA"),
                            center: UnitPoint(
                                x: 0.74 + 0.10 * sin(phase * 0.9),
                                y: 0.28 + 0.10 * cos(phase * 0.7)
                            ),
                            radius: max(w, h) * 0.60
                        )
                        meshBlob(
                            color: palette[safe: 2] ?? Color(hex: "#1E293B"),
                            center: UnitPoint(
                                x: 0.35 + 0.12 * sin(phase * 0.6),
                                y: 0.72 + 0.08 * cos(phase * 1.1)
                            ),
                            radius: max(w, h) * 0.65
                        )
                        meshBlob(
                            color: palette[safe: 3] ?? Color(hex: "#0F172A"),
                            center: UnitPoint(
                                x: 0.72 + 0.08 * cos(phase * 1.2),
                                y: 0.68 + 0.10 * sin(phase * 0.5)
                            ),
                            radius: max(w, h) * 0.55
                        )
                    }
                    .opacity(0.28)
                    .allowsHitTesting(false)
                }
            }
            .ignoresSafeArea()
        }
        .task(id: paletteCacheKey) {
            let extracted = await AmbientMeshExtractor.extractColors(
                artworkData: artworkData,
                artworkURL: artworkURL
            )
            withAnimation(.easeInOut(duration: 0.9)) {
                palette = extracted
            }
        }
    }

    private var paletteCacheKey: String {
        "\(artworkData?.count ?? 0)|\(artworkURL ?? "")"
    }

    private func meshBlob(color: Color, center: UnitPoint, radius: CGFloat) -> some View {
        RadialGradient(
            colors: [color, color.opacity(0.35), .clear],
            center: center,
            startRadius: 8,
            endRadius: radius
        )
    }
}

private enum AmbientMeshExtractor {
    static let defaultPalette: [Color] = [
        Color(hex: "#38BDF8"),
        Color(hex: "#6366F1"),
        Color(hex: "#0F172A"),
        Color(hex: "#1E1B4B")
    ]

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    static func extractColors(artworkData: Data?, artworkURL: String?) async -> [Color] {
        var resolvedData = artworkData
        if resolvedData == nil,
           let artworkURL,
           let url = URL(string: artworkURL) {
            resolvedData = try? await URLSession.shared.data(from: url).0
        }

        guard let data = resolvedData else {
            return defaultPalette
        }

        return await Task.detached(priority: .utility) {
            extractKMeansColors(from: data) ?? defaultPalette
        }.value
    }

    private static func extractKMeansColors(from data: Data) -> [Color]? {
        guard let uiImage = UIImage(data: data),
              let ciImage = CIImage(image: uiImage) else {
            return nil
        }

        // Downscale to 64x64 before CIKMeans so GPU/CPU cost stays negligible.
        let scaleX = 64.0 / max(1.0, ciImage.extent.width)
        let scaleY = 64.0 / max(1.0, ciImage.extent.height)
        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        guard let filter = CIFilter(name: "CIKMeans") else {
            return nil
        }
        filter.setValue(scaled, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: scaled.extent), forKey: "inputExtent")
        filter.setValue(4, forKey: "inputCount")
        filter.setValue(4, forKey: "inputPasses")
        filter.setValue(true, forKey: "inputPerceptual")

        guard let outputImage = filter.outputImage else {
            return nil
        }

        var bitmap = [UInt8](repeating: 0, count: 4 * 4)
        ciContext.render(
            outputImage,
            toBitmap: &bitmap,
            rowBytes: 16,
            bounds: CGRect(x: 0, y: 0, width: 4, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        var colors: [Color] = []
        colors.reserveCapacity(4)
        for idx in 0..<4 {
            let offset = idx * 4
            let r = Double(bitmap[offset]) / 255.0
            let g = Double(bitmap[offset + 1]) / 255.0
            let b = Double(bitmap[offset + 2]) / 255.0
            // Clamp very dark shades up slightly so mesh stays subtly luminous on #000000.
            let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let boost = luminance < 0.08 ? 0.14 : 0.0
            colors.append(
                Color(
                    .sRGB,
                    red: min(1.0, r + boost),
                    green: min(1.0, g + boost),
                    blue: min(1.0, b + boost),
                    opacity: 1.0
                )
            )
        }
        return colors
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
