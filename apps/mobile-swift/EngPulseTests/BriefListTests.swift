import XCTest
@testable import EngPulse

final class BriefListTests: XCTestCase {
    private let london = TimeZone(identifier: "Europe/London")!

    private func brief(_ date: String, title: String = "Title", snippet: String? = nil, url: String? = nil) -> Summary {
        Summary(date: date, url: "brief/\(date)", title: title, summarySnippet: snippet, originalUrl: url)
    }

    private func at(_ time: String, _ zone: TimeZone) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: time)!
    }

    /// One short line per item, so a test reads like the screen.
    private func screen(_ dates: [String], searching: Bool = false, now: String = "2026-12-30 09:00",
                        zone: TimeZone? = nil, locale: String = "en_GB") -> [String] {
        let zone = zone ?? london
        return BriefListItem.items(for: dates.map { brief($0) }, searching: searching, now: at(now, zone),
                                   timeZone: zone, locale: Locale(identifier: locale)).map { item in
            switch item {
            case .large(_, let label): "LARGE \(label)"
            case .month(let name, let id): "MONTH \(name) \(id)"
            case .row(_, let day, let spoken): "row \(day) (\(spoken))"
            }
        }
    }

    func testTodayAndYesterdayAreLargeAndTheRestAreRows() {
        XCTAssertEqual(screen(["2026-12-30", "2026-12-29", "2026-12-28"]),
                       ["LARGE Today", "LARGE Yesterday", "row 28 (28 December)"])
    }

    func testMissingDayShowsItsDate() {
        XCTAssertEqual(screen(["2026-12-30", "2026-12-28", "2026-12-27"]),
                       ["LARGE Today", "LARGE 28 December", "row 27 (27 December)"])
    }

    func testBeforeTodaysBriefArrives() {
        XCTAssertEqual(screen(["2026-12-29", "2026-12-28"]), ["LARGE Yesterday", "LARGE 28 December"])
    }

    func testLabelsChangeAtMidnight() {
        XCTAssertEqual(screen(["2026-12-30"], now: "2026-12-30 23:59"), ["LARGE Today"])
        XCTAssertEqual(screen(["2026-12-30"], now: "2026-12-31 00:01"), ["LARGE Yesterday"])
    }

    func testTomorrowsBriefShowsItsDate() {
        XCTAssertEqual(screen(["2026-12-30", "2026-12-29"], now: "2026-12-29 22:30", zone: TimeZone(identifier: "America/Los_Angeles")),
                       ["LARGE 30 December", "LARGE Today"])
    }

    func testMonthNameAppearsOnceWhenTheMonthChanges() {
        XCTAssertEqual(screen(["2026-12-02", "2026-12-01", "2026-11-30", "2026-11-29"], now: "2026-12-02 09:00"),
                       ["LARGE Today", "LARGE Yesterday", "MONTH November month-2026-11", "row 30 (30 November)", "row 29 (29 November)"])
    }

    func testNoMonthNameWhenTheSecondLargeBriefIsAlreadyInThatMonth() {
        XCTAssertEqual(screen(["2027-01-01", "2026-12-31", "2026-12-30"], now: "2027-01-01 09:00"),
                       ["LARGE Today", "LARGE Yesterday", "row 30 (30 December)"])
    }

    func testSearchResultsAreRowsUnderAMonth() {
        XCTAssertEqual(screen(["2026-12-30", "2026-11-02"], searching: true),
                       ["MONTH December month-2026-12", "row 30 (30 December)", "MONTH November month-2026-11", "row 2 (2 November)"])
    }

    func testAnotherPhoneCalendarDoesNotShiftDates() {
        XCTAssertEqual(screen(["2026-12-30", "2026-12-28"], locale: "en_GB@calendar=buddhist"), ["LARGE Today", "LARGE 28 December"])
    }

    func testUnreadableDateIsShownAsItIs() {
        XCTAssertEqual(screen(["2026-13-45"]), ["LARGE 2026-13-45"])
        XCTAssertEqual(screen(["soon"], searching: true), ["row soon (soon)"])
    }

    func testNoneAndOneBrief() {
        XCTAssertEqual(screen([]), [])
        XCTAssertEqual(screen(["2026-12-30"]), ["LARGE Today"])
    }

    func testItemsHaveUniqueIDs() {
        let items = BriefListItem.items(for: ["2026-12-30", "2026-12-29", "2026-11-28", "2026-10-27"].map { brief($0) },
                                        searching: false, now: at("2026-12-30 09:00", london))
        XCTAssertEqual(items.count, 6)
        XCTAssertEqual(Set(items.map(\.id)).count, items.count)
    }

    func testSearchIgnoresSurroundingSpacesAndCase() {
        let all = [brief("2026-12-30", title: "Rust ownership explained"), brief("2026-12-29", title: "Notes on burnout")]
        XCTAssertEqual(BriefListItem.matching("rust ", in: all).map(\.date), ["2026-12-30"])
        XCTAssertEqual(BriefListItem.matching("  ", in: all), all)
        XCTAssertEqual(BriefListItem.matching("zig", in: all), [])
    }

    func testSearchStillMatchesPreviewAndSource() {
        let all = [brief("2026-12-30", snippet: "Kernel memory"), brief("2026-12-29", url: "https://www.openwall.com/x")]
        XCTAssertEqual(BriefListItem.matching("kernel", in: all).map(\.date), ["2026-12-30"])
        XCTAssertEqual(BriefListItem.matching("openwall", in: all).map(\.date), ["2026-12-29"])
    }

    func testSearchFindsPublishersBehindASubdomain() {
        let all = [brief("2026-12-30", url: "https://blog.cloudflare.com/x"), brief("2026-12-29")]
        XCTAssertEqual(BriefListItem.matching("cloudflare", in: all).map(\.date), ["2026-12-30"])
        XCTAssertEqual(BriefListItem.matching("com", in: all), [], "Every address ends in something like this")
        XCTAssertEqual(BriefListItem.matching("unknown", in: all), [])
    }
}
