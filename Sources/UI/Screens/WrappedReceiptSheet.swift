import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Transferable PNG wrapper for ShareLink export of the 1320x2868 True-Black OLED receipt.
struct ReceiptPNGTransfer: Transferable {
    let pngData: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in
            item.pngData
        }
    }
}

/// Aggregated listening statistics rendered inside WrappedReceiptSheet.
struct WrappedReceiptSummary {
    struct RankedEntry: Identifiable {
        let id = UUID()
        let title: String
        let subtitle: String
        let plays: Int
        let seconds: TimeInterval
    }

    let totalPlays: Int
    let totalSeconds: TimeInterval
    let topTracks: [RankedEntry]
    let topArtists: [RankedEntry]
    let sourceBreakdown: [(label: String, count: Int)]
    let generatedAt: Date

    static func build(from events: [PlayHistoryEvent]) -> WrappedReceiptSummary {
        var totalSeconds: TimeInterval = 0
        var trackBuckets: [String: (title: String, artist: String, plays: Int, seconds: TimeInterval)] = [:]
        var artistBuckets: [String: (plays: Int, seconds: TimeInterval)] = [:]
        var sourceCounts: [String: Int] = [:]

        for event in events {
            totalSeconds += max(0, event.secondsListened)

            let trackKey = "\(event.trackTitle.lowercased())|\(event.artistName.lowercased())"
            let existingTrack = trackBuckets[trackKey] ?? (event.trackTitle, event.artistName, 0, 0)
            trackBuckets[trackKey] = (
                existingTrack.title,
                existingTrack.artist,
                existingTrack.plays + 1,
                existingTrack.seconds + event.secondsListened
            )

            let artistKey = event.artistName
            let existingArtist = artistBuckets[artistKey] ?? (0, 0)
            artistBuckets[artistKey] = (
                existingArtist.plays + 1,
                existingArtist.seconds + event.secondsListened
            )

            let sourceLabel = event.sourceType.uppercased()
            sourceCounts[sourceLabel, default: 0] += 1
        }

        let topTracks = trackBuckets.values
            .sorted { lhs, rhs in
                if lhs.plays != rhs.plays { return lhs.plays > rhs.plays }
                return lhs.seconds > rhs.seconds
            }
            .prefix(5)
            .map {
                RankedEntry(
                    title: $0.title,
                    subtitle: $0.artist,
                    plays: $0.plays,
                    seconds: $0.seconds
                )
            }

        let topArtists = artistBuckets
            .sorted { lhs, rhs in
                if lhs.value.plays != rhs.value.plays { return lhs.value.plays > rhs.value.plays }
                return lhs.value.seconds > rhs.value.seconds
            }
            .prefix(5)
            .map {
                RankedEntry(
                    title: $0.key,
                    subtitle: "\($0.value.plays) plays",
                    plays: $0.value.plays,
                    seconds: $0.value.seconds
                )
            }

        let breakdown = sourceCounts
            .sorted { $0.value > $1.value }
            .map { (label: $0.key, count: $0.value) }

        return WrappedReceiptSummary(
            totalPlays: events.count,
            totalSeconds: totalSeconds,
            topTracks: Array(topTracks),
            topArtists: Array(topArtists),
            sourceBreakdown: breakdown,
            generatedAt: Date()
        )
    }
}

/// Shareable 1320x2868 True-Black OLED listening stats receipt sheet powered by ImageRenderer + ShareLink.
struct WrappedReceiptSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \PlayHistoryEvent.playedAt, order: .reverse) private var events: [PlayHistoryEvent]

    var accentColor: Color = OLEDTheme.accentDefault

    @State private var renderedImage: UIImage?
    @State private var renderedPNGData: Data?

    var body: some View {
        let summary = WrappedReceiptSummary.build(from: events)

        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 20) {
                    OLEDReceiptCardView(summary: summary, accentColor: accentColor)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .stroke(OLEDTheme.hairline, lineWidth: 0.8)
                        )
                        .padding(.horizontal, 16)

                    if let renderedImage, let renderedPNGData {
                        ShareLink(
                            item: ReceiptPNGTransfer(pngData: renderedPNGData),
                            preview: SharePreview(
                                "Spotiphone Wrapped Receipt",
                                image: Image(uiImage: renderedImage)
                            )
                        ) {
                            Label("Share 1320×2868 OLED Receipt", systemImage: "square.and.arrow.up")
                                .font(.headline)
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(Capsule().fill(accentColor))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 20)
                    } else {
                        ProgressView("Rendering 1320×2868 Receipt...")
                            .tint(accentColor)
                    }
                }
                .padding(.vertical, 16)
            }
            .background(OLEDTheme.canvas.ignoresSafeArea())
            .navigationTitle("Wrapped Receipt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(OLEDTheme.canvas, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(accentColor)
                }
            }
            .task(id: events.count) {
                renderReceiptPNG(summary: summary)
            }
        }
    }

    @MainActor
    private func renderReceiptPNG(summary: WrappedReceiptSummary) {
        let exportView = OLEDReceiptCardView(summary: summary, accentColor: accentColor)
            .frame(width: 440, height: 956)
            .background(Color.black)

        let renderer = ImageRenderer(content: exportView)
        renderer.scale = 3.0 // 440x956 @ 3x == 1320x2868 True-Black OLED PNG
        renderer.proposedSize = ProposedViewSize(width: 440, height: 956)

        if let uiImage = renderer.uiImage,
           let pngData = uiImage.pngData() {
            renderedImage = uiImage
            renderedPNGData = pngData
        }
    }
}

/// Pure #000000 thermal-receipt style listening summary card.
private struct OLEDReceiptCardView: View {
    let summary: WrappedReceiptSummary
    let accentColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .center, spacing: 6) {
                Text("SPOTIPHONE // RECEIPT")
                    .font(.system(size: 20, weight: .black, design: .monospaced))
                    .foregroundStyle(.white)
                Text("iPHONE 17 PRO MAX · TRUE-BLACK EDITION")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(accentColor)
                Text(summary.generatedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)

            dashedDivider

            HStack {
                metricBlock(label: "TOTAL PLAYS", value: "\(summary.totalPlays)")
                Spacer()
                metricBlock(label: "TIME LISTENED", value: formattedHoursMinutes(summary.totalSeconds))
            }

            dashedDivider

            sectionHeader("TOP TRACKS")
            if summary.topTracks.isEmpty {
                emptyRow("No listening history recorded yet.")
            } else {
                ForEach(Array(summary.topTracks.enumerated()), id: \.element.id) { index, item in
                    receiptRow(
                        rank: index + 1,
                        title: item.title,
                        subtitle: item.subtitle,
                        trailing: "\(item.plays)x · \(OLEDTheme.formatTime(item.seconds))"
                    )
                }
            }

            dashedDivider

            sectionHeader("TOP ARTISTS")
            if summary.topArtists.isEmpty {
                emptyRow("Play tracks to populate your artist chart.")
            } else {
                ForEach(Array(summary.topArtists.enumerated()), id: \.element.id) { index, item in
                    receiptRow(
                        rank: index + 1,
                        title: item.title,
                        subtitle: OLEDTheme.formatTime(item.seconds),
                        trailing: "\(item.plays) PLAYS"
                    )
                }
            }

            if !summary.sourceBreakdown.isEmpty {
                dashedDivider
                sectionHeader("AUDIO SOURCES")
                ForEach(summary.sourceBreakdown, id: \.label) { entry in
                    HStack {
                        Text(entry.label)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                        Spacer()
                        Text("\(entry.count) SESSIONS")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(accentColor)
                    }
                }
            }

            Spacer(minLength: 10)
            dashedDivider

            Text("THANK YOU FOR LISTENING IN TRUE-BLACK #000000")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
        .padding(24)
        .background(OLEDTheme.canvas)
    }

    private var dashedDivider: some View {
        Text(String(repeating: "-", count: 44))
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(Color.white.opacity(0.24))
            .lineLimit(1)
            .frame(maxWidth: .infinity)
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .bold, design: .monospaced))
            .foregroundStyle(accentColor)
    }

    private func metricBlock(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 22, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
        }
    }

    private func receiptRow(rank: Int, title: String, subtitle: String, trailing: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(String(format: "%02d.", rank))
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Text(trailing)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
        }
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.secondary)
    }

    private func formattedHoursMinutes(_ seconds: TimeInterval) -> String {
        let totalMinutes = Int(seconds / 60)
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        if hours > 0 {
            return "\(hours)h \(mins)m"
        }
        return "\(mins)m"
    }
}
