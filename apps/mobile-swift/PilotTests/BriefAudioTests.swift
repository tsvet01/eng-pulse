import XCTest
@testable import PilotCore

final class BriefAudioTests: XCTestCase {
    private func contract() throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appendingPathComponent("docs/contracts/brief.json")
        let brief = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        return try XCTUnwrap(brief?["audio"] as? [String: Any])
    }

    private func audio(_ changes: [String: Any] = [:]) throws -> BriefAudio {
        let fields = try contract().merging(changes) { $1 }
        return try JSONDecoder().decode(BriefAudio.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private func row(audio: Any?) throws -> PilotBriefSummary {
        var row: [String: Any] = ["date": "2026-09-01", "article_title": "T", "article_url": "https://e.com", "snippet": "s"]
        row["audio"] = audio
        return try JSONDecoder().decode(PilotBriefSummary.self, from: JSONSerialization.data(withJSONObject: row))
    }

    func testContractAudioDecodesAndIsTrusted() throws {
        let audio = try audio()
        XCTAssertEqual(audio.id, "2026-09-01-0123456789abcdef")
        XCTAssertEqual(audio.durationSeconds, 152.5)
        XCTAssertEqual(audio.speed, 1.2)
        XCTAssertTrue(audio.isTrusted)
        XCTAssertEqual(try row(audio: contract()).audio, audio)
    }

    func testBadOrMissingAudioDoesNotHideTheBrief() throws {
        for bad: Any? in [nil, NSNull(), 5, "x", [Any](), [String: Any](), ["id": "a"], try contract().merging(["bytes": "many"]) { $1 }] {
            let row = try row(audio: bad)
            XCTAssertNil(row.audio)
            XCTAssertEqual(row.title, "T")
        }
    }

    func testOnlyOurOwnFilesAreTrusted() throws {
        let good = try audio()
        let bad: [[String: Any]] = [
            ["url": good.url.replacingOccurrences(of: "https", with: "http")],
            ["url": good.url.replacingOccurrences(of: "tsvet01-agent-brain", with: "other")],
            ["url": good.url.replacingOccurrences(of: "storage.googleapis.com", with: "storage.googleapis.com.e.com")],
            ["url": good.url + "?x=1"],
            ["id": "../../x", "url": "https://storage.googleapis.com/tsvet01-agent-brain/audio/v3/../../x.flac"],
            ["id": good.id + "\n", "url": good.url],
            ["bytes": 0], ["bytes": BriefAudio.maxBytes + 1], ["speed": 0]
        ]
        for changes in bad { XCTAssertFalse(try audio(changes).isTrusted, "\(changes)") }
    }

    func testReplacedBriefDropsItsSavedText() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PilotFeedStore(root: root, identity: UUID(), user: UUID())
        func row(_ title: String = "T", url: String = "https://e.com", snippet: String = "s", audio: BriefAudio?) -> PilotBriefSummary {
            PilotBriefSummary(date: "2026-09-01", title: title, articleURL: url, snippet: snippet, model: nil, evalScore: nil, audio: audio)
        }
        let first = try audio(), second = try audio(["id": "2026-09-01-fedcba9876543210"])
        let cases: [(String, PilotBriefSummary, PilotBriefSummary, Bool)] = [
            ("unchanged", row(audio: first), row(audio: first), true),
            ("audio added later", row(audio: nil), row(audio: first), true),
            ("audio gone", row(audio: first), row(audio: nil), true),
            ("other title", row(audio: first), row("U", audio: first), false),
            ("other article", row(audio: first), row(url: "https://f.com", audio: first), false),
            ("other snippet", row(audio: first), row(snippet: "t", audio: first), false),
            ("other audio", row(audio: first), row(audio: second), false)
        ]
        for (name, old, new, kept) in cases {
            try await store.save([old])
            try await store.save("old text", date: old.date)
            try await store.save("other day", date: "2026-08-31")
            try await store.save([new])
            let text = try await store.content(date: old.date)
            XCTAssertEqual(text, kept ? "old text" : nil, name)
            let other = try await store.content(date: "2026-08-31")
            XCTAssertEqual(other, "other day", name)
        }
    }

    func testSavedListKeepsAudio() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PilotFeedStore(root: root, identity: UUID(), user: UUID())
        let rows = [try row(audio: contract()), try row(audio: nil)]
        try await store.save(rows)
        let saved = try await store.summaries()
        XCTAssertEqual(saved, rows)
    }
}
