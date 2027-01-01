import XCTest
@testable import PilotCore

final class BriefComparisonTests: XCTestCase {
    private static let shadow = #"{"key_idea":"Shadow","why_it_matters":"W","deep_dive":"D"}"#
    private static func report(winner: String) -> String {
        #"{"scores":[{"summary_id":"v3-gpt","key_idea_clarity":5,"why_it_matters_relevance":5,"deep_dive_depth":4,"action_quality":5,"reasoning":"Good"},"#
            + #"{"summary_id":"v3-shadow","key_idea_clarity":5,"why_it_matters_relevance":5,"deep_dive_depth":5,"action_quality":5,"reasoning":"Better"}],"#
            + #""pairwise_winner":"\#(winner)"}"#
    }

    private func load(_ files: FileTransport, date: String = "2027-01-01") async throws -> BriefComparison {
        try await BriefComparison.load(date: date, transport: files)
    }

    func testReadsTheShadowVersionAndBothVerdicts() async throws {
        let files = FileTransport(shadow: (200, Self.shadow), report: (200, Self.report(winner: "v3-shadow")))
        let comparison = try await load(files)
        XCTAssertEqual(comparison.shadow, Self.shadow)
        XCTAssertEqual(comparison.published, .init(score: 4.75, reasoning: "Good"))
        XCTAssertEqual(comparison.shadowVerdict, .init(score: 5, reasoning: "Better"))
        XCTAssertEqual(comparison.title(for: .shadow), "Shadow version · 5.0 · judge’s pick")
        XCTAssertEqual(comparison.title(for: .published), "Published version · 4.8")
    }

    func testAsksOnlyForPublicFilesWithoutTheSignIn() async throws {
        let files = FileTransport(shadow: (200, Self.shadow), report: (200, Self.report(winner: "v3-gpt")))
        _ = try await load(files)
        let requests = await files.requests
        XCTAssertEqual(Set(requests.compactMap(\.url?.absoluteString)), [
            "https://storage.googleapis.com/tsvet01-agent-brain/summaries/v3-shadow/2027-01-01.json",
            "https://storage.googleapis.com/tsvet01-agent-brain/eval-v3/2027-01-01.json",
        ])
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
    }

    func testAnOddDateIsNeverAskedFor() async throws {
        let files = FileTransport(shadow: (200, Self.shadow), report: (200, "{}"))
        for date in ["", "../manifest", "2027-01-01/../x", "2027-1-1", "2027-01-01\n"] {
            do { _ = try await load(files, date: date); XCTFail(date) } catch {}
        }
        let requests = await files.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testADayWithoutAShadowKeepsTheJudgesNotes() async throws {
        let comparison = try await load(FileTransport(shadow: (404, ""), report: (200, Self.report(winner: "v3-gpt"))))
        XCTAssertNil(comparison.shadow)
        XCTAssertEqual(comparison.published?.reasoning, "Good")
    }

    func testTheShadowOpensWithoutTheJudgesNotes() async throws {
        for report in [(404, ""), (500, ""), (200, "not json"), (200, #"{"scores":[]}"#)] {
            let comparison = try await load(FileTransport(shadow: (200, Self.shadow), report: report))
            XCTAssertEqual(comparison.shadow, Self.shadow)
            XCTAssertNil(comparison.shadowVerdict)
            XCTAssertEqual(comparison.title(for: .shadow), "Shadow version")
        }
    }

    func testATieHasNoPick() async throws {
        let comparison = try await load(FileTransport(shadow: (200, Self.shadow), report: (200, Self.report(winner: "tie"))))
        XCTAssertEqual(comparison.title(for: .published), "Published version · 4.8 · tie")
        XCTAssertEqual(comparison.title(for: .shadow), "Shadow version · 5.0 · tie")
    }

    func testAFailedDownloadIsNotCalledAMissingShadow() async throws {
        do {
            _ = try await load(FileTransport(shadow: (500, ""), report: (200, "{}")))
            XCTFail("A failure must be reported")
        } catch { XCTAssertEqual(error as? PilotError, .unavailable) }
    }
}

private actor FileTransport: PilotTransport {
    private(set) var requests: [URLRequest] = []
    private let shadow: (Int, String)
    private let report: (Int, String)
    init(shadow: (Int, String), report: (Int, String)) { self.shadow = shadow; self.report = report }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        requests.append(request)
        let reply = request.url!.path.contains("v3-shadow") ? shadow : report
        return (Data(reply.1.utf8), reply.0)
    }
}
