import XCTest
@testable import EngPulse

final class AudioCacheTests: XCTestCase {
    func testSavedAudioIsFoundAgainUntilRemoved() async throws {
        let directory = try temporaryDirectory()
        let file = Data("one".utf8)
        let audio = BriefAudio.fixture(file)
        let missing = await CacheService(directory: directory).audioURL(for: audio)
        XCTAssertNil(missing)
        let saved = try await CacheService(directory: directory).saveAudio(file, for: audio)
        XCTAssertEqual(saved.lastPathComponent, "audio_\(audio.id).flac")

        let cache = CacheService(directory: directory)
        let found = await cache.audioURL(for: audio)
        XCTAssertEqual(found, saved)
        XCTAssertEqual(try Data(contentsOf: saved), file)
        await cache.removeAudio(for: audio)
        let removed = await cache.audioURL(for: audio)
        XCTAssertNil(removed)
    }

    func testUntrustedNamesNeverReachTheDisk() async throws {
        let directory = try temporaryDirectory()
        let cache = CacheService(directory: directory)
        let bad = BriefAudio(id: "../escape", url: "https://storage.googleapis.com/tsvet01-agent-brain/audio/v3/../escape.flac",
                             sha256: "", bytes: 1, durationSeconds: 1, voice: "v", speed: 1)
        do {
            _ = try await cache.saveAudio(Data([1]), for: bad)
            XCTFail("Saved under an untrusted name")
        } catch {}
        let found = await cache.audioURL(for: bad)
        XCTAssertNil(found)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testCleanupKeepsTheNewestFilesAndRemovesAudioFromOlderBuilds() async throws {
        let directory = try temporaryDirectory()
        let cache = CacheService(directory: directory)
        for old in ["audio_a.mp3", "audio_b.wav"] { try Data([1]).write(to: directory.appendingPathComponent(old)) }
        try Data("text".utf8).write(to: directory.appendingPathComponent("content_a.txt"))
        var files: [URL] = []
        for day in 1...22 {
            let data = Data("\(day)".utf8)
            let file = try await cache.saveAudio(data, for: .fixture(data))
            try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: Double(day))], ofItemAtPath: file.path)
            files.append(file)
        }
        await cache.cleanupOldAudio()
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        XCTAssertEqual(left, Set(files.dropFirst(2).map(\.lastPathComponent) + ["content_a.txt"]))
    }

    func testCleanupKeepsTheWantedBriefsBeforeTheLastSavedFiles() async throws {
        let directory = try temporaryDirectory()
        let cache = CacheService(directory: directory)
        var saved: [(audio: BriefAudio, file: URL)] = []
        for day in 1...5 {
            let data = Data("\(day)".utf8)
            let audio = BriefAudio.fixture(data)
            let file = try await cache.saveAudio(data, for: audio)
            try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: Double(day))], ofItemAtPath: file.path)
            saved.append((audio, file))
        }
        await cache.cleanupOldAudio(keeping: [saved[0].audio, saved[1].audio], count: 3)
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        XCTAssertEqual(left, Set([0, 1, 4].map { saved[$0].file.lastPathComponent }))
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }
}
