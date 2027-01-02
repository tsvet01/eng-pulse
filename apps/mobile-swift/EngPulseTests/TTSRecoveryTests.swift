import XCTest
import Combine
@testable import EngPulse

/// Faults are injected below the real downloader, never into the fallback logic.
@MainActor
final class TTSRecoveryTests: XCTestCase {
    private var service: TTSService!
    private var cache: CacheService!
    private var player: PlaybackSpy!
    private var speech: SpeechSpy!
    private var transport: PlaybackTransport!
    private var directory: URL!
    private var observations = Set<AnyCancellable>()
    private let audio = BriefAudio.fixture(PlaybackTransport.file)

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        cache = CacheService(directory: directory)
        player = PlaybackSpy()
        speech = SpeechSpy()
        transport = PlaybackTransport()
        makeService()
    }

    private func makeService(player: AudioPlayerService? = nil, cache: CacheService? = nil,
                             startupTimeout: Duration = .seconds(45), audioTimeout: Duration = .seconds(20)) {
        service?.stop()
        service = TTSService(cacheService: cache ?? self.cache, audioLoader: BriefAudioLoader(session: transport.session),
                             audioPlayer: player ?? self.player, localTTS: speech,
                             startupTimeout: startupTimeout, audioTimeout: audioTimeout)
    }

    override func tearDown() async throws {
        service.stop()
        observations.removeAll()
        transport.close()
        service = nil
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - The voice shown to testers

    func testTheVoiceInUseSaysWhereTheSoundComesFrom() async {
        XCTAssertNil(service.voiceInUse)
        var playing = expectPlaying()
        service.startSpeaking("Article A", articleUrl: "fixture:A")
        XCTAssertNil(service.voiceInUse, "Nothing can be heard yet")
        await fulfillment(of: [playing], timeout: 2)
        XCTAssertEqual(service.voiceInUse, .phoneWithoutFile)

        var request = expectRequest()
        service.startSpeaking("Article B", audio: audio, articleUrl: "fixture:B")
        await fulfillment(of: [request], timeout: 2)
        playing = expectPlaying()
        transport.request(0).fail(URLError(.notConnectedToInternet))
        await fulfillment(of: [playing], timeout: 2)
        XCTAssertEqual(service.voiceInUse, .phoneAfterFailure)

        request = expectRequest()
        service.startSpeaking("Article C", audio: audio, articleUrl: "fixture:C")
        await fulfillment(of: [request], timeout: 2)
        playing = expectPlaying()
        transport.request(1).succeed()
        await fulfillment(of: [playing], timeout: 2)
        XCTAssertEqual(service.voiceInUse, .sharedFile)
        service.pause()
        XCTAssertEqual(service.voiceInUse, .sharedFile)
        service.stop()
        XCTAssertNil(service.voiceInUse)
    }

    // MARK: - On-device fallback

    func testBriefWithoutAudioUsesTheOnDeviceVoice() async {
        let playing = expectPlaying()
        service.startSpeaking("Article **A**", articleUrl: "fixture:A")
        await fulfillment(of: [playing], timeout: 2)
        XCTAssertEqual(speech.spoken, ["Article A"])
        XCTAssertTrue(service.isUsingOnDeviceVoice)
        XCTAssertEqual(service.currentTimeFormatted, "")
        XCTAssertNil(service.errorMessage)
        XCTAssertEqual(transport.count, 0)
    }

    func testEveryDownloadFailureUsesTheOnDeviceVoice() async {
        let faults: [(String, @Sendable (PlaybackURLProtocol) -> Void)] = [
            ("offline", { $0.fail(URLError(.notConnectedToInternet)) }),
            ("slow", { $0.fail(URLError(.timedOut)) }),
            ("missing", { $0.respond(status: 404, body: PlaybackTransport.file) }),
            ("outage", { $0.respond(status: 503, body: Data()) }),
            ("login page", { $0.respond(status: 200, body: Data("<html>Sign in</html>".utf8)) })
        ]
        for (index, (name, fault)) in faults.enumerated() {
            let request = expectRequest()
            service.startSpeaking("Article \(name)", audio: audio, articleUrl: "fixture:\(name)")
            await fulfillment(of: [request], timeout: 2)
            XCTAssertFalse(service.isUsingOnDeviceVoice)
            let playing = expectPlaying()
            fault(transport.request(index))
            await fulfillment(of: [playing], timeout: 2)
            XCTAssertEqual(speech.spoken.last, "Article \(name)")
            XCTAssertTrue(service.isUsingOnDeviceVoice)
            XCTAssertNil(service.errorMessage)
            let cached = await cache.audioURL(for: audio)
            XCTAssertNil(cached, name)
        }
        XCTAssertEqual(player.playCount, 0)
    }

    func testSlowDownloadUsesTheOnDeviceVoiceAtTheLimit() async {
        makeService(audioTimeout: .seconds(1))
        let request = expectRequest()
        let playing = expectPlaying()
        service.startSpeaking("Article A", audio: audio, articleUrl: "fixture:A")
        await fulfillment(of: [request], timeout: 2)
        let cancelled = expectation(description: "Slow download cancelled")
        transport.request(0).onStop = { cancelled.fulfill() }
        await fulfillment(of: [playing, cancelled], timeout: 5)
        XCTAssertEqual(speech.spoken, ["Article A"])
        transport.request(0).succeed()
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(player.playCount, 0, "A late file must not talk over the on-device voice")
        XCTAssertEqual(speech.spoken.count, 1)
    }

    func testUnplayableFileIsRemovedAndUsesTheOnDeviceVoice() async throws {
        for (name, file) in [("not audio", PlaybackTransport.file), ("refused", try AudioPlayerRecoveryTests.refusedFile())] {
            speech = SpeechSpy()
            makeService(player: AudioPlayerService())
            let audio = BriefAudio.fixture(file)
            _ = try await cache.saveAudio(file, for: audio)
            let playing = expectPlaying()
            service.startSpeaking("Article A", audio: audio, articleUrl: "fixture:A")
            await fulfillment(of: [playing], timeout: 2)
            XCTAssertEqual(speech.spoken, ["Article A"], name)
            XCTAssertNil(service.errorMessage, name)
            let cached = await cache.audioURL(for: audio)
            XCTAssertNil(cached, "The next attempt must download a new copy (\(name))")
        }
    }

    func testRetryAfterTheOnDeviceVoiceTriesTheFileAgain() async {
        await startAndFail("Article A")
        speech.finish()
        XCTAssertEqual(service.state, .stopped)
        let retry = expectRequest()
        service.resume() // The same entry point used by lock-screen Play.
        await fulfillment(of: [retry], timeout: 2)
        let playing = expectPlaying()
        transport.request(1).succeed()
        await fulfillment(of: [playing], timeout: 2)
        XCTAssertFalse(service.isUsingOnDeviceVoice)
        XCTAssertEqual(player.playCount, 1)
        XCTAssertEqual(service.currentArticleUrl, "fixture:A")
    }

    func testPauseAndResumeControlTheOnDeviceVoice() async {
        await startAndFail("Article A")
        service.togglePauseResume()
        XCTAssertEqual(service.state, .paused)
        XCTAssertFalse(speech.isPlaying)
        service.togglePauseResume()
        XCTAssertEqual(service.state, .playing)
        XCTAssertTrue(speech.isPlaying)
        XCTAssertEqual(transport.count, 1)
    }

    func testOnlyTheActivePlayerChangesTheState() async {
        await startAndFail("Article A")
        player.isPlaying = true
        player.isPlaying = false
        player.onPlaybackFinished?()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(service.state, .playing)

        let request = expectRequest()
        service.startSpeaking("Article B", audio: audio, articleUrl: "fixture:B")
        await fulfillment(of: [request], timeout: 2)
        let playing = expectPlaying()
        transport.request(1).succeed()
        await fulfillment(of: [playing], timeout: 2)
        speech.isPlaying = true
        speech.isPlaying = false
        speech.onSpeechFinished?()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(service.state, .playing)
        XCTAssertFalse(service.isUsingOnDeviceVoice)
    }

    // MARK: - Audio output

    func testUnavailableOutputShowsTheErrorAndCanBeRetried() async {
        player.failure = AudioPlayerService.PlaybackError.unavailable(code: 560557684)
        let request = expectRequest()
        service.startSpeaking("Article A", audio: audio, articleUrl: "fixture:A")
        await fulfillment(of: [request], timeout: 2)
        let failed = expectError()
        transport.request(0).succeed()
        await fulfillment(of: [failed], timeout: 2)
        XCTAssertEqual(service.state, .stopped)
        XCTAssertEqual(speech.spoken, [], "Another voice cannot fix the output")

        player.failure = nil
        let playing = expectPlaying()
        service.togglePauseResume()
        XCTAssertEqual(service.state, .loading, "The shared player button must retry a stopped item")
        await fulfillment(of: [playing], timeout: 2)
        XCTAssertNil(service.errorMessage)
        XCTAssertEqual(transport.count, 1, "The file is already saved")
    }

    func testPlaybackRateKeepsTheChosenSpeed() async throws {
        XCTAssertEqual(TTSService.playbackRate(setting: 0.55, audioSpeed: 1.2), 1)
        XCTAssertEqual(TTSService.playbackRate(setting: 0.25, audioSpeed: 1.2), 0.625)
        XCTAssertEqual(TTSService.playbackRate(setting: 0.75, audioSpeed: 1.2), 1.25)
        XCTAssertEqual(TTSService.playbackRate(setting: 0.75, audioSpeed: 0.1), 2)

        let saved = UserDefaults.standard.object(forKey: "ttsSpeechRate")
        defer { UserDefaults.standard.set(saved, forKey: "ttsSpeechRate") }
        UserDefaults.standard.set(0.75, forKey: "ttsSpeechRate")
        _ = try await cache.saveAudio(PlaybackTransport.file, for: audio)
        let playing = expectPlaying()
        service.startSpeaking("Article A", audio: audio, articleUrl: "fixture:A")
        await fulfillment(of: [playing], timeout: 2)
        XCTAssertEqual(player.rates, [1.25])
    }

    // MARK: - Switching and stopping

    func testOldSameArticleFailureCannotAffectNewAttempt() async {
        let first = expectRequest()
        service.startSpeaking("Article A", audio: audio, articleUrl: "fixture:A")
        await fulfillment(of: [first], timeout: 2)
        // Queue the transport failure BEFORE replacement cancels the old request.
        // The main actor cannot consume it until this test yields below.
        transport.request(0).fail(URLError(.networkConnectionLost))
        let second = expectRequest()
        service.startSpeaking("Article A", audio: audio, articleUrl: "fixture:A")
        await fulfillment(of: [second], timeout: 2)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(speech.spoken, [])
        let playing = expectPlaying()
        transport.request(1).succeed()
        await fulfillment(of: [playing], timeout: 2)
        XCTAssertEqual(player.playCount, 1)
        XCTAssertFalse(service.isUsingOnDeviceVoice)
    }

    func testSwitchingArticlesCancelsOldDownloadAndPlaysNewArticle() async {
        let first = expectRequest()
        service.startSpeaking("Article A", audio: audio, articleUrl: "fixture:A")
        await fulfillment(of: [first], timeout: 2)
        let cancelled = expectation(description: "Old network request cancelled")
        transport.request(0).onStop = { cancelled.fulfill() }
        let second = expectRequest()
        service.togglePlayPause("Article B", audio: audio, articleUrl: "fixture:B")
        await fulfillment(of: [second, cancelled], timeout: 2)
        let playing = expectPlaying()
        transport.request(1).succeed()
        await fulfillment(of: [playing], timeout: 2)
        XCTAssertEqual(service.currentArticleUrl, "fixture:B")
        XCTAssertEqual(player.playCount, 1)
        XCTAssertEqual(speech.spoken, [])
    }

    func testStopCancelsDownloadAndStartsNothing() async {
        let first = expectRequest()
        service.startSpeaking("Article without URL", audio: audio)
        await fulfillment(of: [first], timeout: 2)
        let cancelled = expectation(description: "Stop cancels network request")
        transport.request(0).onStop = { cancelled.fulfill() }
        service.stop()
        await fulfillment(of: [cancelled], timeout: 2)
        transport.request(0).fail(URLError(.timedOut))
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(service.state, .stopped)
        XCTAssertNil(service.errorMessage)
        XCTAssertEqual(player.playCount, 0)
        XCTAssertEqual(speech.spoken, [])
    }

    func testStopBeforeTheOnDeviceVoiceStartsKeepsItSilent() async {
        service.startSpeaking("Article A", articleUrl: "fixture:A")
        service.stop()
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(speech.spoken, [])
        XCTAssertEqual(service.state, .stopped)
    }

    func testDeferredOldPlayerEventsCannotCancelNewStartup() async {
        // A native player update is queued for delivery on the main queue just
        // before the user switches articles. Its source is stopped synchronously.
        player.isPlaying = true
        let request = expectRequest()
        service.startSpeaking("New article", audio: audio, articleUrl: "fixture:new")
        await fulfillment(of: [request], timeout: 2)
        XCTAssertEqual(service.state, .loading)
        let playing = expectPlaying()
        transport.request(0).succeed()
        await fulfillment(of: [playing], timeout: 2)
        XCTAssertNil(service.errorMessage)
    }

    func testStopCannotBeUndoneByQueuedPlayingEvent() async {
        player.isPlaying = true
        service.stop()
        let resurrected = expectation(description: "Stop cannot be undone by an old player event")
        resurrected.isInverted = true
        service.$state.filter { $0 == .playing }.sink { _ in resurrected.fulfill() }.store(in: &observations)
        await fulfillment(of: [resurrected], timeout: 0.2)
        XCTAssertEqual(service.state, .stopped)
    }

    // MARK: - Saved audio and playlists

    func testSavedAudioPlaysWithoutAnotherNetworkRequest() async {
        let request = expectRequest()
        service.startSpeaking("Saved article", audio: audio, articleUrl: "fixture:saved")
        await fulfillment(of: [request], timeout: 2)
        let playing = expectPlaying()
        transport.request(0).succeed()
        await fulfillment(of: [playing], timeout: 2)
        service.stop()
        let again = expectPlaying()
        service.startSpeaking("Saved article", audio: audio, articleUrl: "fixture:saved")
        await fulfillment(of: [again], timeout: 2)
        XCTAssertEqual(transport.count, 1)
        XCTAssertEqual(player.playCount, 2)
        XCTAssertEqual(player.rates, [1, 1])
        XCTAssertEqual(speech.spoken, [])
    }

    func testPlaylistContinuesOnTheOnDeviceVoice() async throws {
        let items = ["A", "B"].map { Summary(date: "2026-11-01", url: "fixture:\($0)", title: $0, audio: audio) }
        for item in items { try await cache.cacheContent("Article \(item.title)", for: item.url) }
        let first = expectRequest()
        service.playQueue(items)
        await fulfillment(of: [first], timeout: 2)
        let speaking = expectPlaying()
        transport.request(0).respond(status: 503, body: Data())
        await fulfillment(of: [speaking], timeout: 2)
        XCTAssertEqual(service.queueIndex, 0, "An outage must not skip an article")
        XCTAssertEqual(speech.spoken, ["Article A"])

        let second = expectRequest()
        speech.finish()
        await fulfillment(of: [second], timeout: 2)
        XCTAssertEqual(service.queueIndex, 1)
        let playing = expectPlaying()
        transport.request(1).succeed()
        await fulfillment(of: [playing], timeout: 2)
        XCTAssertEqual(service.currentArticleUrl, "fixture:B")
        XCTAssertFalse(service.isUsingOnDeviceVoice)
    }

    func testArticleThatNeverLoadsTimesOut() async {
        let hung = CacheService(directory: directory) { _ in
            try await Task.sleep(for: .seconds(60))
            throw URLError(.timedOut)
        }
        makeService(cache: hung, startupTimeout: .milliseconds(150))
        let failed = expectError()
        service.playQueue([Summary(date: "2026-11-01", url: "fixture:hung", title: "Hung", audio: audio)])
        await fulfillment(of: [failed], timeout: 2)
        XCTAssertEqual(service.state, .stopped)
        XCTAssertTrue(service.canRetry)
        XCTAssertEqual(speech.spoken, [])
    }

    // MARK: - Helpers

    private func startAndFail(_ text: String) async {
        let request = expectRequest()
        service.startSpeaking(text, audio: audio, articleUrl: "fixture:A")
        await fulfillment(of: [request], timeout: 2)
        let playing = expectPlaying()
        transport.request(0).fail(URLError(.notConnectedToInternet))
        await fulfillment(of: [playing], timeout: 2)
        XCTAssertTrue(service.isUsingOnDeviceVoice)
    }

    private func expectRequest() -> XCTestExpectation {
        let result = expectation(description: "HTTP request starts")
        transport.onRequest = { result.fulfill() }
        return result
    }

    private func expectError() -> XCTestExpectation {
        let result = expectation(description: "Recoverable error")
        service.$errorMessage.compactMap { $0 }.prefix(1).sink { _ in result.fulfill() }.store(in: &observations)
        return result
    }

    /// Skips the current value, so an earlier playback cannot fulfill it.
    private func expectPlaying() -> XCTestExpectation {
        let result = expectation(description: "Playback starts")
        service.$state.dropFirst().filter { $0 == .playing }.prefix(1).sink { _ in result.fulfill() }.store(in: &observations)
        return result
    }
}

@MainActor
private final class PlaybackSpy: AudioPlayerService {
    private(set) var rates: [Double] = []
    var playCount: Int { rates.count }
    var failure: Error?
    override func play(from url: URL, rate: Double = 1) throws {
        if let failure { throw failure }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        rates.append(rate)
        duration = 30
        isPlaying = true
    }
}

/// Keeps test runs silent.
@MainActor
private final class SpeechSpy: LocalTTSService {
    private(set) var spoken: [String] = []
    override func speak(text: String, rate: Double) {
        spoken.append(text)
        isPlaying = true
    }
    override func pause() { isPlaying = false }
    override func resume() { isPlaying = true }
    override func stop() { isPlaying = false }
    func finish() {
        isPlaying = false
        onSpeechFinished?()
    }
}

/// Each session has its own registry entry; unmatched requests never reach the network.
final class PlaybackTransport: @unchecked Sendable {
    /// Served by `succeed()`; not playable by the real player.
    static let file = Data("audio".utf8)
    private let id = UUID().uuidString
    private let lock = NSLock()
    private var requests: [PlaybackURLProtocol] = []
    private var callback: (@Sendable () -> Void)?
    lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PlaybackURLProtocol.self]
        config.httpAdditionalHeaders = ["X-Playback-Test": id]
        return URLSession(configuration: config)
    }()

    init() { PlaybackURLProtocol.register(self, id: id) }
    var onRequest: (@Sendable () -> Void)? {
        get { lock.withLock { callback } }
        set { lock.withLock { callback = newValue } }
    }
    var count: Int { lock.withLock { requests.count } }
    func request(_ index: Int) -> PlaybackURLProtocol { lock.withLock { requests[index] } }
    func receive(_ request: PlaybackURLProtocol) {
        let action = lock.withLock {
            requests.append(request)
            let action = callback
            callback = nil
            return action
        }
        action?()
    }
    /// Answers every later request with `reply`; nil means there is no connection.
    func serve(_ reply: @escaping @Sendable (URL) -> Data?) {
        onRequest = { [weak self] in
            guard let self else { return }
            let last = request(count - 1)
            serve(reply)
            guard let url = last.request.url, let body = reply(url) else { last.fail(URLError(.notConnectedToInternet)); return }
            last.respond(status: 200, body: body)
        }
    }
    func close() {
        session.invalidateAndCancel()
        PlaybackURLProtocol.unregister(id: id)
    }
}

final class PlaybackURLProtocol: URLProtocol, @unchecked Sendable {
    private static let registryLock = NSLock()
    private static var transports: [String: PlaybackTransport] = [:]
    private let lock = NSRecursiveLock()
    private var stopped = false
    private var stopCallback: (@Sendable () -> Void)?
    var onStop: (@Sendable () -> Void)? {
        get { lock.withLock { stopCallback } }
        set { lock.withLock { stopCallback = newValue } }
    }
    static func register(_ transport: PlaybackTransport, id: String) {
        registryLock.withLock { transports[id] = transport }
    }
    static func unregister(id: String) { _ = registryLock.withLock { transports.removeValue(forKey: id) } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let transport = Self.registryLock.withLock { Self.transports[request.value(forHTTPHeaderField: "X-Playback-Test") ?? ""] }
        guard let transport else { fail(URLError(.unsupportedURL)); return }
        transport.receive(self)
    }
    override func stopLoading() {
        lock.withLock {
            stopped = true
            stopCallback?()
            stopCallback = nil
        }
    }
    func fail(_ error: Error) {
        lock.withLock {
            guard !stopped else { return }
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    func succeed() {
        respond(status: 200, body: PlaybackTransport.file)
    }
    func respond(status: Int, body: Data) {
        lock.withLock {
            guard !stopped else { return }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": "audio/flac"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
