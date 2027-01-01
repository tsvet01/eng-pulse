import XCTest
@testable import EngPulse

@MainActor
final class ComparisonModelTests: XCTestCase {
    private var loads = 0

    private struct Files: PilotTransport {
        let shadow: (String, Int)
        func send(_ request: URLRequest) async throws -> (Data, Int) {
            guard request.url!.path.contains("v3-shadow") else {
                return (Data(#"{"scores":[{"summary_id":"v3-shadow","key_idea_clarity":5,"why_it_matters_relevance":5,"deep_dive_depth":5,"action_quality":5,"reasoning":"Better"}],"pairwise_winner":"v3-shadow"}"#.utf8), 200)
            }
            return (Data(shadow.0.utf8), shadow.1)
        }
    }

    /// Answers each load with the next shadow file.
    private func model(_ shadows: [(String, Int)]) -> ComparisonModel {
        ComparisonModel(date: "2027-01-01") {
            self.loads += 1
            return try await BriefComparison.load(date: "2027-01-01", transport: Files(shadow: shadows[self.loads - 1]))
        }
    }
    private let good = (#"{"key_idea":"Shadow.","deep_dive":"Deep."}"#, 200)

    func testNothingIsLoadedOrShownUntilAsked() async {
        let model = model([good])
        XCTAssertEqual(model.version, .published)
        XCTAssertEqual(loads, 0)
        await model.load()
        XCTAssertNil(model.title, "Opening Info must not add a line to the brief")
    }

    func testSwitchingShowsTheShadowAndLoadsOnce() async {
        let model = model([good])
        model.show(.shadow)
        await model.load()
        await model.load()
        XCTAssertEqual(loads, 1)
        XCTAssertEqual(model.shadowBrief?.keyIdea, "Shadow.")
        XCTAssertEqual(model.title, "Shadow version · 5.0 · judge’s pick")
        model.show(.published)
        XCTAssertEqual(model.title, "Published version")
    }

    func testAFailedLoadCanBeTriedAgain() async {
        let model = model([("", 500), good])
        model.show(.shadow)
        await model.load()
        XCTAssertEqual(model.phase, .failed)
        await model.load()
        XCTAssertNotNil(model.shadowBrief)
    }

    func testAMissingOrUnreadableShadowHasNoBrief() async {
        for file in [("", 404), ("not json", 200)] {
            loads = 0
            let model = model([file])
            await model.load()
            XCTAssertNotNil(model.comparison)
            XCTAssertNil(model.shadowBrief)
        }
    }
}
