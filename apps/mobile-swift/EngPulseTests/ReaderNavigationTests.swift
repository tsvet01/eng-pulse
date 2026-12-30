import XCTest
@testable import EngPulse

final class ReaderNavigationTests: XCTestCase {
    private func summary(_ day: Int, title: String = "Title", original: String? = nil, score: Double? = nil) -> Summary {
        Summary(date: "2026-12-\(day)", url: "brief-\(day)", title: title, originalUrl: original, evalScore: score)
    }

    func testOriginalHostKeepsTheWholeSiteName() {
        XCTAssertEqual(summary(30, original: "https://www.openwall.com/lists/1").originalHost, "openwall.com")
        XCTAssertEqual(summary(30, original: "https://blog.cloudflare.com/post").originalHost, "blog.cloudflare.com")
        XCTAssertNil(summary(30).originalHost)
    }

    func testOriginalHostRemovesOnlyALeadingWWW() {
        XCTAssertEqual(summary(30, original: "https://awww.example.com/a").originalHost, "awww.example.com")
    }

    func testOlderBriefSkipsAMissingDay() {
        let all = [summary(30), summary(28), summary(27)]
        XCTAssertEqual(all[0].olderBrief(in: all)?.date, "2026-12-28")
        XCTAssertNil(all[2].olderBrief(in: all))
    }

    func testOlderBriefSurvivesAListUpdate() {
        let opened = summary(30)
        let updated = [summary(30, title: "New title", score: 0.9), summary(28)]
        XCTAssertEqual(opened.olderBrief(in: updated)?.date, "2026-12-28")
    }
}
