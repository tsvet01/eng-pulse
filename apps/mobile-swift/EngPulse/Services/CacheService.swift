import Foundation

/// How many of the newest briefs have their audio saved ahead. Off saves only what was played.
enum OfflineAudio: Int, CaseIterable {
    case off = 0, week = 7, month = 30

    static let key = "offlineAudioBriefs"
    static var current: Self { (UserDefaults.standard.object(forKey: key) as? Int).flatMap(Self.init) ?? .week }
    /// How many files stay on the phone.
    var kept: Int { self == .off ? 20 : rawValue }
}

// MARK: - Cache Service
actor CacheService {
    private let fileManager = FileManager.default
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    // Compute directory URLs using nonisolated static helper
    private nonisolated static var baseCacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EngPulse", isDirectory: true)
    }

    private let cacheDirectory: URL
    private let contentLoader: (@Sendable (Summary) async throws -> PilotBriefContent)?

    private var summariesFile: URL {
        cacheDirectory.appendingPathComponent("summaries.json")
    }

    private var directoryCreated = false

    init(directory: URL? = nil, contentLoader: (@Sendable (Summary) async throws -> PilotBriefContent)? = nil) {
        cacheDirectory = directory ?? Self.baseCacheDirectory
        self.contentLoader = contentLoader
    }

    func loadScopedContent(_ summary: Summary) async throws -> PilotBriefContent? {
        try await contentLoader?(summary)
    }

    /// Ensure the cache directory exists
    private func ensureDirectoryExists() {
        guard !directoryCreated || !fileManager.fileExists(atPath: cacheDirectory.path) else { return }
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        directoryCreated = true
    }

    // MARK: - Summaries Cache

    /// Cache summaries to disk
    func cacheSummaries(_ summaries: [Summary]) async throws {
        ensureDirectoryExists()
        let data = try encoder.encode(summaries)
        try data.write(to: summariesFile)
    }

    /// Get cached summaries from disk
    func getCachedSummaries() async throws -> [Summary] {
        guard fileManager.fileExists(atPath: summariesFile.path) else {
            return []
        }

        let data = try Data(contentsOf: summariesFile)
        return try decoder.decode([Summary].self, from: data)
    }

    // MARK: - Content Cache

    /// Cache markdown content for a summary
    func cacheContent(_ content: String, for summaryId: String) async throws {
        ensureDirectoryExists()
        let safeFilename = sanitizeFilename(summaryId)
        let contentFile = cacheDirectory.appendingPathComponent("content_\(safeFilename).txt")
        try content.write(to: contentFile, atomically: true, encoding: .utf8)
    }

    /// Get cached content for a summary
    func getCachedContent(for summaryId: String) async -> String? {
        let safeFilename = sanitizeFilename(summaryId)
        let contentFile = cacheDirectory.appendingPathComponent("content_\(safeFilename).txt")
        return try? String(contentsOf: contentFile, encoding: .utf8)
    }

    /// Sanitize a string for use as a filename
    private func sanitizeFilename(_ input: String) -> String {
        // Use hashValue for a simple, safe filename
        // Replace unsafe characters and truncate to reasonable length
        let safe = input
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "?", with: "_")
            .replacingOccurrences(of: "&", with: "_")
            .replacingOccurrences(of: "=", with: "_")
            .replacingOccurrences(of: "%", with: "_")
        // Use last 50 chars to keep uniqueness while limiting length
        let suffix = String(safe.suffix(50))
        return suffix.isEmpty ? "default" : suffix
    }

    // MARK: - Audio Cache

    /// The saved file, if this audio was downloaded before.
    func audioURL(for audio: BriefAudio) -> URL? {
        guard let file = audioFile(for: audio), fileManager.fileExists(atPath: file.path) else { return nil }
        return file
    }

    func saveAudio(_ data: Data, for audio: BriefAudio) throws -> URL {
        guard let file = audioFile(for: audio) else { throw CocoaError(.fileWriteInvalidFileName) }
        ensureDirectoryExists()
        try data.write(to: file, options: .atomic)
        return file
    }

    func removeAudio(for audio: BriefAudio) {
        guard let file = audioFile(for: audio) else { return }
        try? fileManager.removeItem(at: file)
    }

    private func audioFile(for audio: BriefAudio) -> URL? {
        guard audio.isTrusted else { return nil }
        return cacheDirectory.appendingPathComponent("audio_\(audio.id).flac")
    }

    /// Keeps the audio of the wanted briefs, then the files saved last, and none of the formats older builds saved.
    func cleanupOldAudio(keeping wanted: [BriefAudio] = [], count: Int = OfflineAudio.off.kept) async {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let saved = contents.filter { $0.lastPathComponent.hasPrefix("audio_") }
        for file in saved where file.pathExtension != "flac" { try? fileManager.removeItem(at: file) }
        let audioFiles = saved.filter { $0.pathExtension == "flac" }

        guard audioFiles.count > count else { return }

        let wantedNames = Set(wanted.map { "audio_\($0.id).flac" })
        let sortedFiles = audioFiles.sorted { file1, file2 in
            let isWanted1 = wantedNames.contains(file1.lastPathComponent)
            if isWanted1 != wantedNames.contains(file2.lastPathComponent) { return isWanted1 }
            let date1 = (try? file1.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date.distantPast
            let date2 = (try? file2.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date.distantPast
            return date1 > date2
        }

        for file in sortedFiles.dropFirst(count) {
            try? fileManager.removeItem(at: file)
        }
    }

    // MARK: - Cache Management

    /// Clear all cached data
    func clearAll() async {
        try? fileManager.removeItem(at: cacheDirectory)
        directoryCreated = false
        ensureDirectoryExists()
    }

    /// Get cache size in bytes
    func getCacheSize() async -> Int64 {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var totalSize: Int64 = 0
        for fileURL in contents {
            if let fileSize = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                totalSize += Int64(fileSize)
            }
        }

        return totalSize
    }

    /// Format cache size for display
    func formattedCacheSize() async -> String {
        let size = await getCacheSize()
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }
}
