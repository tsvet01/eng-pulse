import XCTest
@testable import EngPulse

@MainActor
final class LocalTTSServiceTests: XCTestCase {

    func testInitialStateIsNotPlaying() {
        let service = LocalTTSService()
        XCTAssertFalse(service.isPlaying)
    }

    func testInitialProgressIsZero() {
        let service = LocalTTSService()
        XCTAssertEqual(service.progress, 0.0)
    }

    func testEveryStartAndResumeActivatesTheSession() {
        var activations = 0
        let service = LocalTTSService { activations += 1 }
        service.speak(text: "One", rate: 0.5)
        XCTAssertEqual(activations, 1)
        service.pause()
        service.resume()
        XCTAssertEqual(activations, 2, "A phone call can end the session while the voice is paused")
        service.speak(text: "Two", rate: 0.5)
        XCTAssertEqual(activations, 3)
        service.stop()
    }

    func testStopResetsState() {
        let service = LocalTTSService()
        service.stop()
        XCTAssertFalse(service.isPlaying)
        XCTAssertEqual(service.progress, 0.0)
    }
}
