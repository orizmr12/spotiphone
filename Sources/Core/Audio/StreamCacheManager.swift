import Foundation
import OSLog

/// Typed error surface for audio stream caching and offline promotion.
enum CacheError: LocalizedError, Sendable {
    case directoryUnavailable(String)
    case sourceFileNotFound(URL)
    case invalidFileName(String)
    case writeFailed(String)
    case evictionFailed(String)

    var errorDescription: String? {
        switch self {
        case .directoryUnavailable(let name):
            return "Unable to locate \(name) directory."
        case .sourceFileNotFound(let url):
            return "Cached audio file missing at \(url.lastPathComponent)."
        case .invalidFileName(let name):
            return "Invalid cache filename: \(name)."
        case .writeFailed(let message):
            return "Failed to write audio cache: \(message)"
        case .evictionFailed(let message):
            return "Failed to evict old cache items: \(message)"
        }
    }
}

/// Manages the 500 MB LRU stream cache (Library/Caches/StreamCache) and permanent offline/local audio directories.
actor StreamCacheManager {
    static let shared = StreamCacheManager()

    /// 500 MB upper budget before LRU eviction runs.
    static let maxCacheBytes: Int64 = 524_288_000
    /// 85% watermark (~425 MB) evicted down to whenever maxCacheBytes is exceeded.
    static let evictionWatermarkBytes: Int64 = 445_644_800

    private let fileManager = FileManager.default
    private let logger = Logger(subsystem: "com.local.oledplayer", category: "StreamCache")

    private init() {}

    /// Returns a cached file URL if present, updating its modification date for LRU recency.
    func cachedFileURL(forKey key: String) -> URL? {
        guard let cacheDir = try? streamCacheDirectoryURL() else {
            return nil
        }
        let safeName = sanitizedFileName(key)
        guard !safeName.isEmpty else { return nil }

        let targetURL = cacheDir.appendingPathComponent(safeName, isDirectory: false)
        guard fileManager.fileExists(atPath: targetURL.path) else {
            return nil
        }

        touchModificationDate(at: targetURL)
        return targetURL
    }

    /// Moves or copies a downloaded temporary file into Library/Caches/StreamCache and enforces the 500 MB LRU budget.
    @discardableResult
    func storeFile(from tempURL: URL, forKey key: String) throws -> URL {
        guard fileManager.fileExists(atPath: tempURL.path) else {
            throw CacheError.sourceFileNotFound(tempURL)
        }
        let safeName = sanitizedFileName(key)
        guard !safeName.isEmpty else {
            throw CacheError.invalidFileName(key)
        }

        let cacheDir = try streamCacheDirectoryURL()
        let destinationURL = cacheDir.appendingPathComponent(safeName, isDirectory: false)

        do {
            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.removeItem(at: destinationURL)
            }
            try fileManager.copyItem(at: tempURL, to: destinationURL)
        } catch {
            throw CacheError.writeFailed(error.localizedDescription)
        }

        touchModificationDate(at: destinationURL)
        try evictIfNeeded(in: cacheDir)
        return destinationURL
    }

    /// Writes raw audio bytes into Library/Caches/StreamCache and enforces the 500 MB LRU budget.
    @discardableResult
    func storeData(_ data: Data, forKey key: String) throws -> URL {
        let safeName = sanitizedFileName(key)
        guard !safeName.isEmpty else {
            throw CacheError.invalidFileName(key)
        }

        let cacheDir = try streamCacheDirectoryURL()
        let destinationURL = cacheDir.appendingPathComponent(safeName, isDirectory: false)

        do {
            try data.write(to: destinationURL, options: .atomic)
        } catch {
            throw CacheError.writeFailed(error.localizedDescription)
        }

        touchModificationDate(at: destinationURL)
        try evictIfNeeded(in: cacheDir)
        return destinationURL
    }

    /// Copies a cached file into permanent Documents/OfflineAudio and returns its Documents-relative path.
    func promoteToOffline(cachedURL: URL, fileName: String) throws -> String {
        guard fileManager.fileExists(atPath: cachedURL.path) else {
            throw CacheError.sourceFileNotFound(cachedURL)
        }
        let safeName = sanitizedFileName(fileName)
        guard !safeName.isEmpty else {
            throw CacheError.invalidFileName(fileName)
        }

        let offlineDir = try offlineAudioDirectoryURL()
        let destinationURL = offlineDir.appendingPathComponent(safeName, isDirectory: false)

        do {
            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.removeItem(at: destinationURL)
            }
            try fileManager.copyItem(at: cachedURL, to: destinationURL)
        } catch {
            throw CacheError.writeFailed(error.localizedDescription)
        }

        return "OfflineAudio/\(safeName)"
    }

    /// Resolves a Documents-relative path (such as OfflineAudio/... or LocalAudio/...) if the file exists.
    func resolveLocalURL(relativePath: String) -> URL? {
        guard let docsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let trimmed = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return nil }

        let resolved = docsURL.appendingPathComponent(trimmed, isDirectory: false)
        return fileManager.fileExists(atPath: resolved.path) ? resolved : nil
    }

    /// Returns the Documents/LocalAudio directory URL, creating it if needed.
    func localAudioDirectoryURL() throws -> URL {
        let docsURL = try documentsDirectoryURL()
        let localDir = docsURL.appendingPathComponent("LocalAudio", isDirectory: true)
        try ensureDirectoryExists(at: localDir)
        return localDir
    }

    /// Returns the Documents/OfflineAudio directory URL, creating it if needed.
    func offlineAudioDirectoryURL() throws -> URL {
        let docsURL = try documentsDirectoryURL()
        let offlineDir = docsURL.appendingPathComponent("OfflineAudio", isDirectory: true)
        try ensureDirectoryExists(at: offlineDir)
        return offlineDir
    }

    /// Computes the total byte size of all files currently in Library/Caches/StreamCache.
    func currentCacheSizeBytes() -> Int64 {
        guard let cacheDir = try? streamCacheDirectoryURL() else {
            return 0
        }
        return directorySizeBytes(at: cacheDir)
    }

    /// Removes all cached stream files from Library/Caches/StreamCache.
    func purgeAllCache() throws {
        let cacheDir = try streamCacheDirectoryURL()
        let contents: [URL]
        do {
            contents = try fileManager.contentsOfDirectory(
                at: cacheDir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw CacheError.evictionFailed(error.localizedDescription)
        }

        for fileURL in contents {
            do {
                try fileManager.removeItem(at: fileURL)
            } catch {
                throw CacheError.evictionFailed(error.localizedDescription)
            }
        }
    }

    // MARK: - Private Helpers

    private func streamCacheDirectoryURL() throws -> URL {
        guard let cachesRoot = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            throw CacheError.directoryUnavailable("Caches")
        }
        let streamCacheDir = cachesRoot.appendingPathComponent("StreamCache", isDirectory: true)
        try ensureDirectoryExists(at: streamCacheDir)
        return streamCacheDir
    }

    private func documentsDirectoryURL() throws -> URL {
        guard let docsRoot = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw CacheError.directoryUnavailable("Documents")
        }
        return docsRoot
    }

    private func ensureDirectoryExists(at url: URL) throws {
        if !fileManager.fileExists(atPath: url.path) {
            do {
                try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
            } catch {
                throw CacheError.directoryUnavailable(url.lastPathComponent)
            }
        }
    }

    private func touchModificationDate(at url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.contentModificationDate = Date()
        do {
            try mutableURL.setResourceValues(values)
        } catch {
            logger.debug("Unable to update LRU timestamp for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func directorySizeBytes(at directory: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let files = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var total: Int64 = 0
        for fileURL in files {
            if let values = try? fileURL.resourceValues(forKeys: Set(keys)),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private func evictIfNeeded(in cacheDir: URL) throws {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let files: [URL]
        do {
            files = try fileManager.contentsOfDirectory(
                at: cacheDir,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw CacheError.evictionFailed(error.localizedDescription)
        }

        struct CacheEntry {
            let url: URL
            let size: Int64
            let modifiedAt: Date
        }

        var entries: [CacheEntry] = []
        var totalSize: Int64 = 0

        for fileURL in files {
            guard let values = try? fileURL.resourceValues(forKeys: keys),
                  values.isRegularFile == true else {
                continue
            }
            let size = Int64(values.fileSize ?? 0)
            let modified = values.contentModificationDate ?? .distantPast
            totalSize += size
            entries.append(CacheEntry(url: fileURL, size: size, modifiedAt: modified))
        }

        guard totalSize > Self.maxCacheBytes else {
            return
        }

        entries.sort { $0.modifiedAt < $1.modifiedAt }

        for entry in entries {
            guard totalSize > Self.evictionWatermarkBytes else { break }
            do {
                try fileManager.removeItem(at: entry.url)
                totalSize = max(0, totalSize - entry.size)
            } catch {
                throw CacheError.evictionFailed(error.localizedDescription)
            }
        }

        logger.info("LRU cache eviction complete; current cache size is \(totalSize, privacy: .public) bytes.")
    }

    private func sanitizedFileName(_ raw: String) -> String {
        let base = (raw as NSString).lastPathComponent
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let cleanedScalars = base.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return String(cleanedScalars)
    }
}
