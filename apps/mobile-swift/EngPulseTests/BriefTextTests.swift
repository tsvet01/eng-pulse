import XCTest
@testable import EngPulse

final class BriefTextTests: XCTestCase {
    private func brief(key: String = "Key.", why: String = "W.", change: String? = nil, deep: String = "D.") -> InsightBrief {
        InsightBrief(keyIdea: key, whyItMatters: why, whatToChange: change, deepDive: deep, meta: nil)
    }

    /// The short sections, without the deep dive.
    private func summary(_ brief: InsightBrief) -> [AttributedString] {
        BriefText.sections(brief).compactMap { if case .text(let text) = $0.content { text } else { nil } }
    }

    private func text(_ value: AttributedString) -> String { String(value.characters) }

    private func parts(_ value: AttributedString, with intent: InlinePresentationIntent) -> [String] {
        value.runs.filter { $0.inlinePresentationIntent?.contains(intent) == true }.map { text(AttributedString(value[$0.range])) }
    }

    func testSectionsHaveTheirOwnHeadings() {
        let sections = BriefText.sections(brief(why: "Servers crash.", change: "Upgrade."))
        XCTAssertEqual(sections.map(\.title), ["Why it matters", "What to change", "Deep dive"])
        XCTAssertEqual(sections.map(\.isAction), [false, true, false])
    }

    func testEmptySectionsAreSkipped() {
        XCTAssertEqual(BriefText.sections(brief(why: "", change: nil)).map(\.title), ["Deep dive"])
        XCTAssertEqual(BriefText.sections(brief(why: "W.", change: "  \n", deep: " ")).map(\.title), ["Why it matters"])
    }

    func testWhatToChangeShowsCodeWithoutBackticks() throws {
        let change = try XCTUnwrap(summary(brief(change: " Upgrade to `7.4`.\n")).last)
        XCTAssertEqual(text(change), "Upgrade to 7.4.")
        XCTAssertEqual(parts(change, with: .code), ["7.4"])
    }

    func testEmptyKeyIdeaFallsBackToTheExactTitle() {
        let title = "Why __init__ and a * b"
        XCTAssertEqual(text(BriefText.headline(brief(key: " \n"), title: title)), title)
    }

    func testKeyIdeaIsUsedWhenPresent() {
        XCTAssertEqual(text(BriefText.headline(brief(key: "Use `mmap`."), title: "Title")), "Use mmap.")
    }

    // Brief text is generated from other people's articles, so its links are not trusted.

    func testKeyIdeaAndSectionsNeverContainLinks() {
        let link = "Read [this](https://evil.example/login)."
        let brief = brief(key: link, why: link, change: link)
        let all = [BriefText.headline(brief, title: "Title")] + summary(brief)
        XCTAssertEqual(all.count, 3)
        for part in all {
            XCTAssertTrue(text(part).hasSuffix("Read this."))
            XCTAssertTrue(part.runs.allSatisfy { $0.link == nil })
        }
    }

    func testOtherTextKeepsOnlySecureWebLinks() {
        XCTAssertEqual(BriefText.inline("[a](https://example.com/x)").runs.compactMap(\.link), [URL(string: "https://example.com/x")])
        for target in ["tel:123", "http://example.com", "shortcuts://run", "javascript:alert(1)", "/relative"] {
            let result = BriefText.inline("[a](\(target))")
            XCTAssertEqual(text(result), "a")
            XCTAssertTrue(result.runs.allSatisfy { $0.link == nil }, target)
        }
    }
}
