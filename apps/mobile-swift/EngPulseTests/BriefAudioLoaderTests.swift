import CryptoKit
import XCTest
@testable import EngPulse

extension BriefAudio {
    /// A record that matches these bytes.
    static func fixture(_ data: Data, date: String = "2026-11-01", speed: Double = 1.2) -> BriefAudio {
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let id = "\(date)-\(hash.prefix(16))"
        return BriefAudio(id: id, url: "https://storage.googleapis.com/tsvet01-agent-brain/audio/v3/\(id).flac",
                          sha256: hash, bytes: data.count, durationSeconds: 30, voice: "en-US-Neural2-J", speed: speed)
    }
}

final class BriefAudioLoaderTests: XCTestCase {
    private let file = Data("audio file".utf8)
    private var transport: PlaybackTransport!

    override func setUp() { transport = PlaybackTransport() }
    override func tearDown() { transport.close() }

    private func load(_ audio: BriefAudio, status: Int = 200, body: Data) async throws -> Data {
        transport.onRequest = { [transport] in transport?.request(0).respond(status: status, body: body) }
        return try await BriefAudioLoader(session: transport.session).data(for: audio)
    }

    func testReturnsTheExactFile() async throws {
        let audio = BriefAudio.fixture(file)
        let data = try await load(audio, body: file)
        XCTAssertEqual(data, file)
        XCTAssertEqual(transport.request(0).request.url?.absoluteString, audio.url)
    }

    func testRejectsErrorsLoginPagesAndChangedFiles() async {
        let sameSize = Data("audio fil3".utf8)
        for (status, body) in [(404, file), (503, file), (206, file), (200, Data("<html>Sign in</html>".utf8)), (200, sameSize), (200, Data())] {
            transport.close()
            transport = PlaybackTransport()
            do {
                _ = try await load(.fixture(file), status: status, body: body)
                XCTFail("Accepted HTTP \(status) with \(body.count) bytes")
            } catch {}
        }
    }

    func testUntrustedFilesAreNeverRequested() async {
        let good = BriefAudio.fixture(file)
        let other = BriefAudio(id: good.id, url: "https://example.com/\(good.id).flac", sha256: good.sha256,
                               bytes: good.bytes, durationSeconds: 1, voice: "v", speed: 1)
        do {
            _ = try await BriefAudioLoader(session: transport.session).data(for: other)
            XCTFail("Loaded a file from another host")
        } catch {}
        XCTAssertEqual(transport.count, 0)
    }

    func testOnlyDownloadsAheadAvoidMobileDataAndLowDataMode() async throws {
        let audio = BriefAudio.fixture(file)
        for ahead in [false, true] {
            transport.onRequest = { [transport, file] in transport?.request(ahead ? 1 : 0).respond(status: 200, body: file) }
            _ = try await BriefAudioLoader(session: transport.session).data(for: audio, ahead: ahead)
            let request = transport.request(ahead ? 1 : 0).request
            XCTAssertEqual(request.allowsExpensiveNetworkAccess, !ahead)
            XCTAssertEqual(request.allowsConstrainedNetworkAccess, !ahead)
        }
    }

    func testGivesUpAfterEightSecondsWithoutDataAndStoresNothing() {
        let settings = BriefAudioLoader.session.configuration
        XCTAssertEqual(settings.timeoutIntervalForRequest, 8)
        XCTAssertNil(settings.urlCache)
        XCTAssertFalse(settings.waitsForConnectivity)
    }
}
