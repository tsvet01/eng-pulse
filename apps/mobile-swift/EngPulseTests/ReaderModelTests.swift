import XCTest
@testable import EngPulse

@MainActor
final class ReaderModelTests: XCTestCase {
    private let summary = Summary(date: "2026-12-30", url: "brief", title: "Title", format: "insight-brief-v3")
    private let good = PilotBriefContent(content: #"{"key_idea":"Key.","deep_dive":"Deep."}"#)
    private var shown = 0
    private var loads = 0

    /// Answers each load with the next result.
    private func model(_ results: [Result<PilotBriefContent, Error>]) -> ReaderModel {
        ReaderModel(summary: summary, onShown: { self.shown += 1 }) { _ in
            self.loads += 1
            return try results[self.loads - 1].get()
        }
    }

    func testShownBriefIsReportedOnce() async {
        let model = model([.success(good)])
        await model.load()
        await model.load()
        XCTAssertEqual(model.phase, .shown)
        XCTAssertEqual(model.brief?.keyIdea, "Key.")
        XCTAssertEqual(model.content, good.content)
        XCTAssertEqual(model.feedbackContext?.date, "2026-12-30")
        XCTAssertEqual(shown, 1)
        XCTAssertEqual(loads, 1, "Coming back to a shown brief must not load it again")
    }

    func testSavedBriefIsThereFromTheStart() async {
        let model = ReaderModel(summary: summary, saved: good, onShown: { self.shown += 1 }) { _ in
            self.loads += 1
            return self.good
        }
        XCTAssertEqual(model.phase, .shown)
        XCTAssertEqual(model.brief?.keyIdea, "Key.")
        XCTAssertEqual(model.feedbackContext?.date, "2026-12-30")
        XCTAssertEqual(shown, 0, "Nothing is on screen yet")
        await model.load()
        await model.load()
        XCTAssertEqual(shown, 1)
        XCTAssertEqual(loads, 0)
    }

    func testDamagedSavedBriefIsLoadedAgain() async {
        let model = ReaderModel(summary: summary, saved: PilotBriefContent(content: "{"), onShown: { self.shown += 1 }) { _ in self.good }
        XCTAssertEqual(model.phase, .loading)
        await model.load()
        XCTAssertEqual(model.phase, .shown)
        XCTAssertEqual(shown, 1)
    }

    func testFailedLoadIsNotReportedAndCanBeRetried() async {
        let model = model([.failure(URLError(.timedOut)), .success(good)])
        await model.load()
        XCTAssertEqual(model.phase, .failed("Request timed out. Please try again."))
        XCTAssertEqual(shown, 0)
        await model.load()
        XCTAssertEqual(model.phase, .shown)
        XCTAssertEqual(shown, 1)
    }

    func testOtherFailuresUseTheConnectionMessage() async {
        let model = model([.failure(URLError(.notConnectedToInternet))])
        await model.load()
        XCTAssertEqual(model.phase, .failed("Unable to load content. Check your connection."))
    }

    func testLoaderErrorsKeepTheirOwnMessage() async {
        let model = model([.failure(ArticleContentLoader.LoadError.httpError(statusCode: 404))])
        await model.load()
        XCTAssertEqual(model.phase, .failed("Could not load article (HTTP 404)"))
    }

    func testDamagedBriefIsUnreadableAndNotReported() async {
        let model = model([.success(PilotBriefContent(content: "{"))])
        await model.load()
        XCTAssertEqual(model.phase, .unreadable)
        XCTAssertEqual(shown, 0)
    }

    func testLeavingDuringALoadShowsNoError() async {
        let started = expectation(description: "The load has started")
        let model = ReaderModel(summary: summary, onShown: { self.shown += 1 }) { _ in
            started.fulfill()
            try await Task.sleep(for: .seconds(30))
            return self.good
        }
        let load = Task { await model.load() }
        await fulfillment(of: [started], timeout: 2)
        load.cancel()
        await load.value
        XCTAssertEqual(model.phase, .loading)
        XCTAssertEqual(shown, 0)
    }
}
