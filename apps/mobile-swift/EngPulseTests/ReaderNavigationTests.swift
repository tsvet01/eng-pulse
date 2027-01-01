import XCTest
@testable import EngPulse

final class ReaderNavigationTests: XCTestCase {
    private func summary(_ day: Int, original: String? = nil) -> Summary {
        Summary(date: "2026-12-\(day)", url: "brief-\(day)", title: "Title", originalUrl: original)
    }

    func testOriginalHostKeepsTheWholeSiteName() {
        XCTAssertEqual(summary(30, original: "https://www.openwall.com/lists/1").originalHost, "openwall.com")
        XCTAssertEqual(summary(30, original: "https://blog.cloudflare.com/post").originalHost, "blog.cloudflare.com")
        XCTAssertNil(summary(30).originalHost)
    }

    func testOriginalHostRemovesOnlyALeadingWWW() {
        XCTAssertEqual(summary(30, original: "https://awww.example.com/a").originalHost, "awww.example.com")
    }
}
