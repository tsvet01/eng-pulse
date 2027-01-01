import SwiftUI
import XCTest
@testable import EngPulse

final class BriefListTests: XCTestCase {
    private func brief(_ date: String, title: String = "Title", snippet: String? = nil, url: String? = nil) -> Summary {
        Summary(date: date, url: "brief/\(date)", title: title, summarySnippet: snippet, originalUrl: url)
    }

    func testDateIsShortAndFollowsTheRegion() {
        XCTAssertEqual(BriefList.day("2026-12-30", locale: Locale(identifier: "en_GB")), "30 Dec")
        XCTAssertEqual(BriefList.day("2026-12-01", locale: Locale(identifier: "en_US")), "Dec 1")
    }

    func testAnotherPhoneCalendarDoesNotShiftTheDate() {
        XCTAssertEqual(BriefList.day("2026-12-30", locale: Locale(identifier: "en_GB@calendar=islamic")), "30 Dec")
    }

    func testTimeZoneDoesNotShiftTheDate() {
        let zone = NSTimeZone.default
        defer { NSTimeZone.default = zone }
        for name in ["Pacific/Kiritimati", "Pacific/Pago_Pago"] {
            NSTimeZone.default = TimeZone(identifier: name)!
            XCTAssertEqual(BriefList.day("2026-12-30", locale: Locale(identifier: "en_GB")), "30 Dec", name)
        }
    }

    func testUnreadableDateIsShownAsItIs() {
        XCTAssertEqual(BriefList.day("2026-13-45"), "2026-13-45")
        XCTAssertEqual(BriefList.day("soon"), "soon")
    }

    func testDetailShowsTheSiteAndTheDate() {
        let locale = Locale(identifier: "en_GB")
        XCTAssertEqual(BriefList.detail(brief("2026-12-30", url: "https://www.openwall.com/x"), locale: locale), "openwall.com · 30 Dec")
        XCTAssertEqual(BriefList.detail(brief("2026-12-28", url: "https://www.media.mit.edu/x"), locale: locale), "media.mit.edu · 28 Dec")
        XCTAssertEqual(BriefList.detail(brief("2026-12-30"), locale: locale), "30 Dec", "Without a site there is no separator")
    }

    func testOnlyTheNewestSevenBriefsCanBeUnread() {
        let all = (0..<9).map { brief("2026-12-\(30 - $0)") }
        let unread = BriefList.unreadDates(in: all) { ["2026-12-29", "2026-12-22"].contains($0.date) }
        XCTAssertEqual(unread.sorted(), ["2026-12-24", "2026-12-25", "2026-12-26", "2026-12-27", "2026-12-28", "2026-12-30"])
        XCTAssertEqual(BriefList.unreadDates(in: []) { _ in false }, [])
    }

    @MainActor
    private func rowHeight(_ title: String, _ size: DynamicTypeSize) -> CGFloat {
        let row = BriefRow(summary: brief("2026-12-30", title: title, url: "https://example.com/a"), isUnread: true) {}
            .environment(\.dynamicTypeSize, size)
        return UIHostingController(rootView: row).sizeThatFits(in: CGSize(width: 345, height: 10_000)).height
    }

    @MainActor
    func testALongTitleTakesTwoLinesInTheList() {
        let long = String(repeating: "word ", count: 40)
        XCTAssertEqual(rowHeight(long, .large), rowHeight("One\nTwo", .large))
        XCTAssertLessThan(rowHeight("One", .large), rowHeight("One\nTwo", .large), "A short title leaves no gap")
    }

    @MainActor
    func testLargerTextGetsMoreLinesForTheTitle() {
        let long = String(repeating: "word ", count: 40)
        XCTAssertEqual(rowHeight(long, .xxLarge), rowHeight("One\nTwo\nThree", .xxLarge))
        XCTAssertGreaterThan(rowHeight(long, .accessibility1), rowHeight("One\nTwo\nThree\nFour", .accessibility1), "The largest sizes cut nothing")
    }

    func testSearchIgnoresSurroundingSpacesAndCase() {
        let all = [brief("2026-12-30", title: "Rust ownership explained"), brief("2026-12-29", title: "Notes on burnout")]
        XCTAssertEqual(BriefList.matching("rust ", in: all).map(\.date), ["2026-12-30"])
        XCTAssertEqual(BriefList.matching("  ", in: all), all)
        XCTAssertEqual(BriefList.matching("zig", in: all), [])
    }

    func testSearchStillMatchesPreviewAndSource() {
        let all = [brief("2026-12-30", snippet: "Kernel memory"), brief("2026-12-29", url: "https://www.openwall.com/x")]
        XCTAssertEqual(BriefList.matching("kernel", in: all).map(\.date), ["2026-12-30"])
        XCTAssertEqual(BriefList.matching("openwall", in: all).map(\.date), ["2026-12-29"])
    }

    func testSearchFindsPublishersBehindASubdomain() {
        let all = [brief("2026-12-30", url: "https://blog.cloudflare.com/x"), brief("2026-12-29")]
        XCTAssertEqual(BriefList.matching("cloudflare", in: all).map(\.date), ["2026-12-30"])
        XCTAssertEqual(BriefList.matching("com", in: all), [], "Every address ends in something like this")
        XCTAssertEqual(BriefList.matching("unknown", in: all), [])
    }
}
