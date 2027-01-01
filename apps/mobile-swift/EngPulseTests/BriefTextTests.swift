import XCTest
@testable import EngPulse

final class BriefTextTests: XCTestCase {
    private func brief(key: String = "Key.", why: String = "W.", change: String? = nil, deep: String = "D.") -> InsightBrief {
        InsightBrief(keyIdea: key, whyItMatters: why, whatToChange: change, deepDive: deep, meta: nil)
    }

    private func headings(_ brief: InsightBrief) -> [String?] { BriefText.sections(brief, title: "Title").map(\.title) }

    /// Everything above the deep dive.
    private func summary(_ brief: InsightBrief, title: String = "Title") -> [AttributedString] {
        BriefText.sections(brief, title: title).compactMap {
            switch $0.content {
            case .lead(let text), .text(let text): text
            case .markdown: nil
            }
        }
    }

    private func text(_ value: AttributedString) -> String { String(value.characters) }

    private func parts(_ value: AttributedString, with intent: InlinePresentationIntent) -> [String] {
        value.runs.filter { $0.inlinePresentationIntent?.contains(intent) == true }.map { text(AttributedString(value[$0.range])) }
    }

    func testSectionsHaveTheirOwnHeadings() {
        XCTAssertEqual(headings(brief(why: "Servers crash.", change: "Upgrade.")), ["Key idea", "Why it matters", "What to change", "Deep dive"])
    }

    func testEmptySectionsAreSkipped() {
        XCTAssertEqual(headings(brief(why: "", change: nil)), ["Key idea", "Deep dive"])
        XCTAssertEqual(headings(brief(why: "W.", change: "  \n", deep: " ")), ["Key idea", "Why it matters"])
    }

    func testWhatToChangeShowsCodeInTheSameFontWithoutBackticks() throws {
        let change = try XCTUnwrap(summary(brief(change: " Upgrade to `7.4`.\n")).last)
        XCTAssertEqual(text(change), "Upgrade to 7.4.")
        XCTAssertEqual(parts(change, with: .code), [])
    }

    func testBoldStaysWhenCodeInsideItLosesItsOwnFont() {
        let value = BriefText.inline("**Use `idiv` here.** Then `*a*`.")
        XCTAssertEqual(text(value), "Use idiv here. Then *a*.")
        XCTAssertEqual(parts(value, with: .code), [])
        XCTAssertEqual(parts(value, with: .stronglyEmphasized).joined(), "Use idiv here.")
    }

    func testEmptyKeyIdeaFallsBackToTheExactTitleWithoutAHeading() {
        let title = "Why __init__ and a * b"
        let empty = brief(key: " \n")
        XCTAssertEqual(summary(empty, title: title).map(text), [title, "W."])
        XCTAssertEqual(headings(empty), [nil, "Why it matters", "Deep dive"])
    }

    func testKeyIdeaIsUsedWhenPresent() {
        XCTAssertEqual(summary(brief(key: "Use `mmap`.")).map(text), ["Use mmap.", "W."])
    }

    // Brief text is generated from other people's articles, so its links are not trusted.

    func testKeyIdeaAndSectionsNeverContainLinks() {
        let link = "Read [this](https://evil.example/login)."
        let all = summary(brief(key: link, why: link, change: link))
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
