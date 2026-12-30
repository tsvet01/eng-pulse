import XCTest
@testable import EngPulse

final class BriefTextTests: XCTestCase {
    private func brief(key: String = "Key.", why: String = "W.", change: String? = nil) -> InsightBrief {
        InsightBrief(keyIdea: key, whyItMatters: why, whatToChange: change, deepDive: "D.", meta: nil)
    }

    private func text(_ value: AttributedString) -> String { String(value.characters) }

    private func parts(_ value: AttributedString, with intent: InlinePresentationIntent) -> [String] {
        value.runs.filter { $0.inlinePresentationIntent?.contains(intent) == true }.map { text(AttributedString(value[$0.range])) }
    }

    func testWhatToChangeShowsCodeWithoutBackticks() throws {
        let last = try XCTUnwrap(BriefText.paragraphs(brief(change: "Upgrade to `7.4`.")).last)
        XCTAssertEqual(text(last), "What to change. Upgrade to 7.4.")
        XCTAssertEqual(parts(last, with: .code), ["7.4"])
    }

    func testOnlyTheLeadInIsBold() throws {
        let first = try XCTUnwrap(BriefText.paragraphs(brief(why: "Servers crash.")).first)
        XCTAssertEqual(text(first), "Why it matters. Servers crash.")
        XCTAssertEqual(parts(first, with: .stronglyEmphasized), ["Why it matters."])
    }

    func testEmptySectionsAreSkipped() {
        XCTAssertEqual(BriefText.paragraphs(brief(why: "", change: nil)).count, 0)
        XCTAssertEqual(BriefText.paragraphs(brief(why: "W.", change: "  \n")).map(text), ["Why it matters. W."])
    }

    func testEmptyKeyIdeaFallsBackToTheExactTitle() {
        let title = "Why __init__ and a * b"
        XCTAssertEqual(text(BriefText.headline(brief(key: " \n"), title: title)), title)
    }

    func testKeyIdeaIsUsedWhenPresent() {
        XCTAssertEqual(text(BriefText.headline(brief(key: "Use `mmap`."), title: "Title")), "Use mmap.")
    }
}
