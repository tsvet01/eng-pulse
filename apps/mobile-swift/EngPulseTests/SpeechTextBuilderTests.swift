import XCTest
@testable import EngPulse

final class SpeechTextBuilderTests: XCTestCase {

    private func summary(format: String? = nil) -> Summary {
        Summary(
            date: "2026-07-15",
            url: "https://example.com/article.md",
            title: "Test Article",
            format: format
        )
    }

    func testPlainMarkdownPassesThrough() {
        let content = "# Heading\n\nSome **markdown** body."
        XCTAssertEqual(SpeechTextBuilder.speechText(for: summary(), content: content), content)
    }

    func testInsightBriefComposesFields() {
        let json = """
        {
            "key_idea": "Idea.",
            "why_it_matters": "It matters.",
            "what_to_change": "Change this.",
            "deep_dive": "Deep dive text."
        }
        """
        let result = SpeechTextBuilder.speechText(for: summary(format: "insight-brief-v3"), content: json)
        XCTAssertEqual(result, "Idea.\n\nIt matters.\n\nChange this.\n\nDeep dive text.")
    }

    func testInsightBriefSkipsMissingWhatToChange() {
        let json = """
        {
            "key_idea": "Idea.",
            "why_it_matters": "It matters.",
            "deep_dive": "Deep dive text."
        }
        """
        let result = SpeechTextBuilder.speechText(for: summary(format: "insight-brief-v3"), content: json)
        XCTAssertEqual(result, "Idea.\n\nIt matters.\n\nDeep dive text.")
    }

    func testInsightBriefWithInvalidJSONFallsBackToRawContent() {
        let content = "not valid json"
        let result = SpeechTextBuilder.speechText(for: summary(format: "insight-brief-v3"), content: content)
        XCTAssertEqual(result, content)
    }

    func testNonBriefFormatIgnoresJSONContent() {
        let json = """
        {"key_idea": "Idea.", "why_it_matters": "M.", "deep_dive": "D."}
        """
        XCTAssertEqual(SpeechTextBuilder.speechText(for: summary(), content: json), json)
    }

    /// The daily job speaks the same words as the on-device voice.
    func testSpeechTextMatchesTheContract() throws {
        struct Case: Decodable { let text: String }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("docs/contracts/speech_text.json"))
        let cases = try JSONDecoder().decode([Case].self, from: data)
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertFalse(rows.isEmpty)
        for (row, expected) in zip(rows, cases) {
            let payload = try JSONSerialization.data(withJSONObject: XCTUnwrap(row["payload"]))
            let text = SpeechTextBuilder.speechText(for: summary(format: "insight-brief-v3"), content: String(decoding: payload, as: UTF8.self))
            XCTAssertEqual(TextCleaner.cleanForSpeech(text), expected.text)
        }
    }
}
