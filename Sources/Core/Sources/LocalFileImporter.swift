import AVFoundation
import Foundation
import OSLog
import SwiftData
import UIKit
import UniformTypeIdentifiers

/// Typed error surface for local audio file importing and metadata extraction.
enum LocalImportError: LocalizedError, Sendable {
    case securityScopedAccessDenied(String)
    case unsupportedFormat(String)
    case copyFailed(String)

    var errorDescription: String? {
        switch self {
        case .securityScopedAccessDenied(let fileName):
            return "Permission denied while reading \"\(fileName)\"."
        case .unsupportedFormat(let ext):
            return "Unsupported audio format: .\(ext). Supported: MP3, M4A, FLAC, WAV."
        case .copyFailed(let message):
            return "Failed to import audio file: \(message)"
        }
    }
}

/// Extracted metadata and storage path for a locally imported audio file.
struct ImportedAudioMetadata: Sendable {
    let title: String
    let artist: String
    let album: String
    let duration: TimeInterval
    let artworkData: Data?
    let relativePath: String
}

/// Imports local MP3/M4A/FLAC/WAV files into Documents/LocalAudio and extracts tags + 480x480 JPEG artwork.
enum LocalFileImporter {
    private static let logger = Logger(subsystem: "com.local.oledplayer", category: "LocalImport")
    private static let allowedExtensions: Set<String> = ["mp3", "m4a", "flac", "wav"]

    /// UTTypes accepted by SwiftUI `.fileImporter`.
    static let supportedContentTypes: [UTType] = {
        var types: [UTType] = [.mp3, .mpeg4Audio, .wav]
        if let flacType = UTType(filenameExtension: "flac") {
            types.append(flacType)
        }
        return types
    }()

    /// Copies a security-scoped audio file to Documents/LocalAudio/<UUID>.<ext> and extracts ID3/MP4 tags.
    static func importAudioFile(from securityScopedURL: URL) async throws -> ImportedAudioMetadata {
        let accessed = securityScopedURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                securityScopedURL.stopAccessingSecurityScopedResource()
            }
        }

        let ext = securityScopedURL.pathExtension.lowercased()
        guard allowedExtensions.contains(ext) else {
            throw LocalImportError.unsupportedFormat(ext.isEmpty ? "unknown" : ext)
        }

        let fileName = "\(UUID().uuidString).\(ext)"
        let localDir = try await StreamCacheManager.shared.localAudioDirectoryURL()
        let destinationURL = localDir.appendingPathComponent(fileName, isDirectory: false)

        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.copyItem(at: securityScopedURL, to: destinationURL)
        } catch {
            if !accessed {
                throw LocalImportError.securityScopedAccessDenied(securityScopedURL.lastPathComponent)
            }
            throw LocalImportError.copyFailed(error.localizedDescription)
        }

        let fallbackTitle = securityScopedURL.deletingPathExtension().lastPathComponent
        let asset = AVURLAsset(url: destinationURL)

        var title = fallbackTitle.isEmpty ? "Untitled Track" : fallbackTitle
        var artist = "Unknown Artist"
        var album = ""
        var artworkData: Data?
        var durationSeconds: TimeInterval = 0

        do {
            let cmDuration = try await asset.load(.duration)
            let seconds = CMTimeGetSeconds(cmDuration)
            if seconds.isFinite && seconds > 0 {
                durationSeconds = seconds
            }
        } catch {
            logger.debug("Duration load failed for \(fileName, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }

        do {
            let metadataItems = try await asset.load(.commonMetadata)
            for item in metadataItems {
                guard let key = item.commonKey else { continue }
                switch key {
                case .commonKeyTitle:
                    if let loaded = try? await item.load(.stringValue),
                       !loaded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        title = loaded.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                case .commonKeyArtist:
                    if let loaded = try? await item.load(.stringValue),
                       !loaded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        artist = loaded.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                case .commonKeyAlbumName:
                    if let loaded = try? await item.load(.stringValue),
                       !loaded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        album = loaded.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                case .commonKeyArtwork:
                    if let rawData = try? await item.load(.dataValue) {
                        artworkData = downsampleArtworkToJPEG(rawData, maxDimension: 480, quality: 0.8)
                    }
                default:
                    break
                }
            }
        } catch {
            logger.debug("Metadata load failed for \(fileName, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }

        return ImportedAudioMetadata(
            title: title,
            artist: artist,
            album: album,
            duration: durationSeconds,
            artworkData: artworkData,
            relativePath: "LocalAudio/\(fileName)"
        )
    }

    /// Imports multiple local audio URLs and persists SwiftData Track records.
    @MainActor
    static func importFiles(from urls: [URL], into modelContext: ModelContext) async throws -> [Track] {
        var importedTracks: [Track] = []
        importedTracks.reserveCapacity(urls.count)

        for url in urls {
            let metadata = try await importAudioFile(from: url)
            let track = Track(
                title: metadata.title,
                artist: metadata.artist,
                album: metadata.album,
                duration: metadata.duration,
                source: .localFile(relativePath: metadata.relativePath),
                artworkURL: nil,
                cachedArtworkData: metadata.artworkData,
                isSavedOffline: true,
                offlineRelativePath: metadata.relativePath
            )
            modelContext.insert(track)
            importedTracks.append(track)
        }

        try modelContext.save()
        return importedTracks
    }

    // MARK: - Private Helpers

    private static func downsampleArtworkToJPEG(
        _ data: Data,
        maxDimension: CGFloat,
        quality: CGFloat
    ) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let originalSize = image.size
        guard originalSize.width > 0, originalSize.height > 0 else { return nil }

        let scale = min(1.0, min(maxDimension / originalSize.width, maxDimension / originalSize.height))
        let targetSize = CGSize(
            width: floor(originalSize.width * scale),
            height: floor(originalSize.height * scale)
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return resized.jpegData(compressionQuality: quality)
    }
}
