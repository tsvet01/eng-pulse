import XCTest
@testable import PilotCore

final class PilotReadStoreTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func store(_ user: UUID = userA) -> PilotReadStore { PilotReadStore(root: root, identity: userA, user: user) }

    func testReadDatesSurviveARestart() throws {
        XCTAssertEqual(store().load(), [])
        try store().save(["2026-12-29", "2026-12-30"])
        XCTAssertEqual(store().load(), ["2026-12-29", "2026-12-30"])
    }

    func testDamagedFileMeansNothingRead() throws {
        try store().save(["2026-12-30"])
        try Data("not json".utf8).write(to: store().file)
        XCTAssertEqual(store().load(), [])
        try store().save(["2026-12-29"])
        XCTAssertEqual(store().load(), ["2026-12-29"])
    }

    func testAccountsDoNotShareReadMarks() throws {
        try store(userA).save(["2026-12-30"])
        XCTAssertEqual(store(userB).load(), [])
    }
}
