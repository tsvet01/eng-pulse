import AVFoundation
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

    /// The real voice takes up to two minutes to start on a CI machine and slows down the tests after it.
    private final class SilentSynthesizer: AVSpeechSynthesizer {
        var calls: [String] = []
        override func speak(_ utterance: AVSpeechUtterance) { calls.append(utterance.speechString) }
        override func pauseSpeaking(at boundary: AVSpeechBoundary) -> Bool { calls.append("pause"); return true }
        override func continueSpeaking() -> Bool { calls.append("continue"); return true }
        override func stopSpeaking(at boundary: AVSpeechBoundary) -> Bool { true }
    }

    func testEveryStartAndResumeActivatesTheSession() {
        var activations = 0
        let synthesizer = SilentSynthesizer()
        let service = LocalTTSService(synthesizer: synthesizer, voice: { nil }, activateSession: { activations += 1 })
        service.speak(text: "One", rate: 0.5)
        XCTAssertEqual(activations, 1)
        service.pause()
        service.resume()
        XCTAssertEqual(activations, 2, "A phone call can end the session while the voice is paused")
        service.speak(text: "Two", rate: 0.5)
        XCTAssertEqual(activations, 3)
        service.stop()
        XCTAssertEqual(synthesizer.calls, ["One", "pause", "continue", "Two"])
    }

    func testStopResetsState() {
        let service = LocalTTSService()
        service.stop()
        XCTAssertFalse(service.isPlaying)
        XCTAssertEqual(service.progress, 0.0)
    }
}
