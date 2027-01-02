import Foundation
import AVFoundation
import SwiftUI
import Combine
import MediaPlayer

// MARK: - TTS State
enum TTSState {
    case stopped
    case loading    // Getting the article or its audio
    case playing
    case paused
}

/// Where the sound comes from, shown to testers.
enum VoiceInUse: String {
    case sharedFile = "Shared audio file"
    case phoneWithoutFile = "iOS voice: this brief has no audio file"
    case phoneAfterFailure = "iOS voice: the audio file did not load"
}

// MARK: - TTS Service
@MainActor
class TTSService: ObservableObject {
    private let cacheService: CacheService
    private let audioLoader: BriefAudioLoader
    private let audioPlayer: AudioPlayerService
    /// Made on first use, because most briefs never need it.
    private lazy var localTTS: LocalTTSService = observed(injectedLocalTTS ?? LocalTTSService())
    private let injectedLocalTTS: LocalTTSService?
    /// The phone reads this brief itself, because its audio is missing or did not load.
    @Published private(set) var isUsingOnDeviceVoice = false

    /// Nil while nothing plays.
    var voiceInUse: VoiceInUse? {
        guard state == .playing || state == .paused else { return nil }
        guard isUsingOnDeviceVoice else { return .sharedFile }
        return retryAudio == nil ? .phoneWithoutFile : .phoneAfterFailure
    }

    @Published var state: TTSState = .stopped {
        didSet {
            if state != .loading {
                startupTask?.cancel()
                startupTask = nil
            }
        }
    }
    @Published var progress: Double = 0.0
    @Published var currentArticleUrl: String?
    @Published var currentArticleTitle: String?
    @Published var errorMessage: String?

    // Playlist queue (used by CarPlay and "Play All")
    @Published private(set) var queue: [Summary] = []
    @Published private(set) var queueIndex: Int = 0
    private var queueLoadTask: Task<Void, Never>?

    // Settings
    @AppStorage("ttsSpeechRate") var speechRate: Double = 0.55

    private var retryText: String?
    private var retryAudio: BriefAudio?
    private var speechTask: Task<Void, Never>?
    private var playbackID = UUID()
    private let startupTimeout: Duration
    private let audioTimeout: Duration
    private var startupTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var isActive = true

    init(cacheService: CacheService = CacheService(), audioLoader: BriefAudioLoader = BriefAudioLoader(),
         audioPlayer: AudioPlayerService? = nil, localTTS: LocalTTSService? = nil,
         startupTimeout: Duration = .seconds(45), audioTimeout: Duration = .seconds(20)) {
        self.startupTimeout = startupTimeout
        self.audioTimeout = audioTimeout
        self.cacheService = cacheService
        self.audioLoader = audioLoader
        self.audioPlayer = audioPlayer ?? AudioPlayerService()
        self.injectedLocalTTS = localTTS

        setupAudioPlayerObservers()

        NowPlayingService.shared.configure(
            onPlay: { [weak self] in self?.resume() },
            onPause: { [weak self] in self?.pause() },
            onSkipForward: { [weak self] in self?.skipForward() },
            onSkipBackward: { [weak self] in self?.skipBackward() },
            onNextTrack: { [weak self] in self?.playNext() },
            onPreviousTrack: { [weak self] in self?.playPrevious() }
        )
    }

    private func handlePlaybackStateChange(_ isPlaying: Bool) {
        guard isActive else { return }
        if isPlaying {
            state = .playing
            if isUsingOnDeviceVoice { NowPlayingService.shared.updateProgress(currentTime: 0, isPlaying: true) }
        } else if state == .playing {
            // Abnormal stop (decode error, external interruption). Natural
            // finishes arrive via the players' finish callbacks, which always
            // move state off .playing before this deferred sink fires; pause
            // and stop set their state synchronously first.
            state = .stopped
            progress = 0
            if queue.isEmpty {
                NowPlayingService.shared.clearNowPlaying()
            } else {
                // Keep the track visible so play can retry the queue item
                NowPlayingService.shared.updateProgress(currentTime: 0, isPlaying: false)
            }
        }
    }

    /// Explicit natural-finish signal from the players — the only path that
    /// clears resume positions and advances the playlist.
    private func handleTrackFinished(clearPosition: Bool) {
        guard isActive else { return }
        guard state == .playing else { return }
        if clearPosition, let url = currentArticleUrl { clearSavedPosition(for: url) }
        // Discard the finished player so its end position can't be re-saved
        // by the stop that precedes the next queue item.
        audioPlayer.stop()
        if hasNextInQueue {
            playNext()
        } else {
            state = .stopped
            progress = 0
            clearQueue()
            NowPlayingService.shared.clearNowPlaying()
        }
    }

    private func setupAudioPlayerObservers() {
        audioPlayer.onPlaybackFinished = { [weak self] in
            guard let self, !self.isUsingOnDeviceVoice else { return }
            self.handleTrackFinished(clearPosition: true)
        }
        audioPlayer.onPlaybackFailed = { [weak self] in
            guard let self, !self.isUsingOnDeviceVoice else { return }
            self.handleQueueItemFailure(AudioPlayerService.PlaybackError.unavailable())
        }

        audioPlayer.$isPlaying
            .removeDuplicates()
            .map { [weak self] in (self?.playbackID, $0) }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                guard let self, !self.isUsingOnDeviceVoice, event.0 == self.playbackID,
                      event.1 == self.audioPlayer.isPlaying else { return }
                self.handlePlaybackStateChange(event.1)
            }
            .store(in: &cancellables)

        audioPlayer.$progress
            .receive(on: RunLoop.main)
            .sink { [weak self] newProgress in
                guard let self = self, self.isActive, !self.isUsingOnDeviceVoice else { return }
                guard abs(self.progress - newProgress) > 0.001 else { return }
                self.progress = newProgress
                if self.state == .playing {
                    NowPlayingService.shared.updateProgress(
                        currentTime: self.audioPlayer.currentTime,
                        isPlaying: true
                    )
                }
            }
            .store(in: &cancellables)
    }

    private func observed(_ localTTS: LocalTTSService) -> LocalTTSService {
        localTTS.onSpeechFinished = { [weak self] in
            guard let self, self.isUsingOnDeviceVoice else { return }
            self.handleTrackFinished(clearPosition: false)
        }

        localTTS.$isPlaying
            .removeDuplicates()
            .map { [weak self] in (self?.playbackID, $0) }
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak localTTS] event in
                guard let self, self.isUsingOnDeviceVoice, event.0 == self.playbackID,
                      event.1 == localTTS?.isPlaying else { return }
                self.handlePlaybackStateChange(event.1)
            }
            .store(in: &cancellables)

        localTTS.$progress
            .receive(on: RunLoop.main)
            .sink { [weak self] newProgress in
                guard let self = self, self.isActive, self.isUsingOnDeviceVoice,
                      abs(self.progress - newProgress) > 0.001 else { return }
                self.progress = newProgress
            }
            .store(in: &cancellables)
        return localTTS
    }

    // MARK: - Public Methods

    /// Play a brief's audio, or read its text on the phone, stopping any current playback first
    func startSpeaking(_ text: String, audio: BriefAudio? = nil, articleUrl: String? = nil, articleTitle: String? = nil) {
        guard isActive else { return }
        // Stop while currentArticleUrl still points at the previous article, so its
        // resume position is saved under its own URL — not the new article's.
        stopPlayback()
        currentArticleUrl = articleUrl
        currentArticleTitle = articleTitle
        let attempt = playbackID

        errorMessage = nil
        NowPlayingService.shared.setTrack(title: articleTitle ?? "Eng Pulse", duration: 0)
        state = .loading
        beginSpeaking(text, audio: audio, attempt: attempt)
    }

    private func beginSpeaking(_ text: String, audio: BriefAudio?, attempt: UUID) {
        retryText = text
        retryAudio = audio
        guard let audio else {
            speakOnDevice(text, attempt: attempt)
            return
        }
        startDeadline(audioTimeout, attempt: attempt) { $0.speakOnDevice(text, attempt: attempt) }
        speechTask = Task {
            do {
                try await play(audio, attempt: attempt)
            } catch {
                guard isCurrentStartup(attempt) else { return }
                if error is AudioPlayerService.PlaybackError {
                    // No output for this voice means none for the other.
                    handleQueueItemFailure(error)
                } else {
                    print("Brief audio unavailable: \(error)")
                    speakOnDevice(text, attempt: attempt)
                }
            }
        }
    }

    private func play(_ audio: BriefAudio, attempt: UUID) async throws {
        let file: URL
        if let saved = await cacheService.audioURL(for: audio) {
            file = saved
        } else {
            let data = try await audioLoader.data(for: audio)
            guard isCurrentStartup(attempt) else { return }
            file = try await cacheService.saveAudio(data, for: audio)
            // The next refresh goes down to the chosen number. Until then there is room for older briefs.
            let count = OfflineAudio.current.rawValue + OfflineAudio.off.kept
            Task.detached(priority: .background) { [cacheService] in await cacheService.cleanupOldAudio(count: count) }
        }
        guard isCurrentStartup(attempt) else { return }
        do {
            try audioPlayer.play(from: file, rate: Self.playbackRate(setting: speechRate, audioSpeed: audio.speed))
        } catch {
            if !(error is AudioPlayerService.PlaybackError) { await cacheService.removeAudio(for: audio) }
            throw error
        }
        restoreSavedPosition(for: currentArticleUrl)
        state = .playing
        publishNowPlayingTrack()
    }

    private func speakOnDevice(_ text: String, attempt: UUID) {
        startupTask?.cancel()
        startupTask = nil
        speechTask?.cancel()
        isUsingOnDeviceVoice = true
        speechTask = Task {
            let cleanedText = await Task.detached(priority: .userInitiated) {
                TextCleaner.cleanForSpeech(text)
            }.value
            // A newer article may have started while this text was cleaning
            guard isCurrentStartup(attempt) else { return }
            localTTS.speak(text: cleanedText, rate: speechRate)
            // state = .playing is set by the localTTS.$isPlaying observer
        }
    }

    /// The speed setting as a multiple of the speed the audio was made at.
    static func playbackRate(setting: Double, audioSpeed: Double) -> Double {
        let rate = (0.75 + (setting - 0.25) * 1.5) / audioSpeed
        return min(max((rate * 1000).rounded() / 1000, 0.5), 2)
    }

    private func isCurrentStartup(_ attempt: UUID) -> Bool {
        playbackID == attempt && state == .loading && !Task.isCancelled
    }

    private func startDeadline(_ limit: Duration, attempt: UUID, onTimeout: @escaping @MainActor (TTSService) -> Void) {
        startupTask?.cancel()
        startupTask = Task { [weak self] in
            do {
                try await Task.sleep(for: limit)
            } catch { return }
            guard let self, self.isCurrentStartup(attempt) else { return }
            onTimeout(self)
        }
    }

    private func cancelPendingStartup() {
        playbackID = UUID()
        speechTask?.cancel()
        speechTask = nil
        queueLoadTask?.cancel()
        queueLoadTask = nil
        startupTask?.cancel()
        startupTask = nil
    }

    /// Shared failure policy for the article text and the audio output: skip past one bad article, but stop on errors that would
    /// hit every remaining item too.
    private func handleQueueItemFailure(_ error: Error) {
        cancelPendingStartup()
        if hasNextInQueue && !Self.isSystemicPlaybackError(error) {
            // Skip unplayable articles instead of stalling the playlist
            playNext()
        } else {
            errorMessage = error.localizedDescription
            state = .stopped
            // Keep the queue and track info so play can retry from the car
            NowPlayingService.shared.updateProgress(currentTime: 0, isPlaying: false)
        }
    }

    /// Errors that will affect every queue item alike (offline, server
    /// outage), where skipping ahead would just cascade failures.
    private static func isSystemicPlaybackError(_ error: Error) -> Bool {
        if error is AudioPlayerService.PlaybackError { return true }
        if let urlError = error as? URLError {
            return [.notConnectedToInternet, .networkConnectionLost, .dnsLookupFailed,
                    .cannotFindHost, .cannotConnectToHost, .timedOut,
                    .dataNotAllowed, .internationalRoamingOff].contains(urlError.code)
        }
        if case ArticleContentLoader.LoadError.httpError(let statusCode) = error {
            return statusCode >= 500 || [401, 403, 408, 429].contains(statusCode)
        }
        return false
    }

    /// Seek to a previously saved resume position, if one exists and is sane.
    /// A position at or past the end of the audio would make playback finish
    /// instantly, so it is discarded instead of applied.
    private func restoreSavedPosition(for articleUrl: String?) {
        guard let articleUrl, let savedPosition = getSavedPosition(for: articleUrl) else { return }
        clearSavedPosition(for: articleUrl)
        if savedPosition < audioPlayer.duration - 1 {
            audioPlayer.seek(to: savedPosition)
        }
    }


    func pause() {
        guard state == .playing else { return }
        savePlaybackPosition()
        if isUsingOnDeviceVoice {
            localTTS.pause()
        } else {
            audioPlayer.pause()
        }
        state = .paused
        NowPlayingService.shared.updateProgress(currentTime: audioPlayer.currentTime, isPlaying: false)
    }

    var canRetry: Bool {
        state == .stopped && (!queue.isEmpty || retryText != nil)
    }

    func resume() {
        guard isActive else { return }
        if state == .paused {
            if isUsingOnDeviceVoice {
                localTTS.resume()
            } else {
                do {
                    try audioPlayer.resume()
                } catch {
                    handleQueueItemFailure(error)
                    return
                }
            }
            state = .playing
        } else if state == .stopped {
            if !queue.isEmpty {
                playCurrentQueueItem()
            } else if let text = retryText {
                startSpeaking(text, audio: retryAudio, articleUrl: currentArticleUrl, articleTitle: currentArticleTitle)
            }
        }
    }

    /// Stop playback without clearing article identity (used by startSpeaking to avoid bar flash)
    private func stopPlayback() {
        // URL identity is insufficient for retries and A → B → A transitions.
        cancelPendingStartup()
        savePlaybackPosition()
        if isUsingOnDeviceVoice {
            localTTS.stop()
        } else {
            audioPlayer.stop()
        }
        state = .stopped
        progress = 0.0
        isUsingOnDeviceVoice = false
        retryText = nil
        retryAudio = nil
        errorMessage = nil
        NowPlayingService.shared.clearNowPlaying()
    }

    /// Permanently closes playback for an account that has left this context.
    func invalidate() {
        guard isActive else { return }
        stop()
        isActive = false
        cancellables.removeAll()
    }

    func stop() {
        guard isActive else { return }
        if let url = currentArticleUrl { clearSavedPosition(for: url) }
        stopPlayback()
        currentArticleUrl = nil
        currentArticleTitle = nil
        clearQueue()
    }

    /// Text is an autoclosure so pause/resume taps don't pay for building the
    /// speech text (insight briefs decode JSON to produce it).
    func togglePlayPause(_ text: @autoclosure () -> String, audio: BriefAudio? = nil,
                         articleUrl: String? = nil, articleTitle: String? = nil) {
        if currentArticleUrl == articleUrl, state == .playing || state == .paused {
            togglePauseResume()
        } else {
            // Playing a single article directly abandons any playlist
            clearQueue()
            startSpeaking(text(), audio: audio, articleUrl: articleUrl, articleTitle: articleTitle)
        }
    }

    // MARK: - Playlist Queue

    var hasNextInQueue: Bool { queueIndex + 1 < queue.count }
    var hasPreviousInQueue: Bool { !queue.isEmpty && queueIndex > 0 }

    /// Play a list of articles as a playlist. Content is fetched per article
    /// (cache first) and playback auto-advances when an article finishes.
    func playQueue(_ summaries: [Summary]) {
        guard isActive else { return }
        guard !summaries.isEmpty else { return }
        queue = summaries
        queueIndex = 0
        playCurrentQueueItem()
    }

    func playNext() {
        guard hasNextInQueue else { return }
        queueIndex += 1
        playCurrentQueueItem()
    }

    func playPrevious() {
        guard hasPreviousInQueue else { return }
        queueIndex -= 1
        playCurrentQueueItem()
    }

    private func clearQueue() {
        queueLoadTask?.cancel()
        queueLoadTask = nil
        queue = []
        queueIndex = 0
        updateQueueCommands()
    }

    private func updateQueueCommands() {
        NowPlayingService.shared.updateQueueNavigation(
            hasNext: hasNextInQueue,
            hasPrevious: hasPreviousInQueue
        )
    }

    private func playCurrentQueueItem() {
        guard isActive else { return }
        let summary = queue[queueIndex]
        updateQueueCommands()
        queueLoadTask?.cancel()

        // Stop first (saving the previous article's position), then take on
        // the new article's identity so UIs show it as loading.
        stopPlayback()
        currentArticleUrl = summary.url
        currentArticleTitle = summary.title
        state = .loading
        let attempt = playbackID
        startDeadline(startupTimeout, attempt: attempt) { $0.handleQueueItemFailure(URLError(.timedOut)) }
        NowPlayingService.shared.setTrack(title: summary.title, duration: 0)
        NowPlayingService.shared.updateProgress(currentTime: 0, isPlaying: false)

        queueLoadTask = Task { [weak self] in
            guard let self = self else { return }
            do {
                let content = try await ArticleContentLoader.load(summary, cacheService: self.cacheService)
                guard self.isCurrentStartup(attempt) else { return }
                let text = SpeechTextBuilder.speechText(for: summary, content: content)
                self.beginSpeaking(text, audio: summary.audio, attempt: attempt)
            } catch {
                guard self.isCurrentStartup(attempt) else { return }
                self.handleQueueItemFailure(error)
            }
        }
    }

    /// Pause or resume whatever is currently playing, regardless of article.
    func togglePauseResume() {
        switch state {
        case .playing: pause()
        case .paused, .stopped: resume()
        case .loading: break
        }
    }

    func isPlayingArticle(_ url: String) -> Bool {
        (state == .playing || state == .loading) && currentArticleUrl == url
    }

    /// Push the real title/duration to the now-playing info once audio is loaded,
    /// so lock screen and CarPlay show an accurate progress bar.
    private func publishNowPlayingTrack() {
        NowPlayingService.shared.setTrack(
            title: currentArticleTitle ?? "Eng Pulse",
            duration: audioPlayer.duration,
            rate: audioPlayer.rate
        )
        NowPlayingService.shared.updateProgress(
            currentTime: audioPlayer.currentTime,
            isPlaying: true
        )
    }

    func skipForward(seconds: TimeInterval = 15) {
        guard state == .playing || state == .paused else { return }
        guard !isUsingOnDeviceVoice else { return }
        audioPlayer.seek(by: seconds)
    }

    func skipBackward(seconds: TimeInterval = 15) {
        guard state == .playing || state == .paused else { return }
        guard !isUsingOnDeviceVoice else { return }
        audioPlayer.seek(by: -seconds)
    }

    var currentTimeFormatted: String {
        guard !isUsingOnDeviceVoice else { return "" }
        return formatTime(audioPlayer.currentTime)
    }

    var durationFormatted: String {
        guard !isUsingOnDeviceVoice else { return "" }
        return formatTime(audioPlayer.duration)
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        seconds.mmss
    }

    // MARK: - Resume Position

    private func savePlaybackPosition() {
        // Only an active session may write a resume position: after a natural
        // finish (state == .stopped) the player can still report a stale
        // currentTime for the article that just ended.
        guard state == .playing || state == .paused, let url = currentArticleUrl else { return }
        let position = audioPlayer.currentTime
        if position > 0 {
            UserDefaults.standard.set(position, forKey: "tts_position_\(url)")
        }
    }

    func getSavedPosition(for articleUrl: String) -> TimeInterval? {
        let pos = UserDefaults.standard.double(forKey: "tts_position_\(articleUrl)")
        return pos > 0 ? pos : nil
    }

    func clearSavedPosition(for articleUrl: String) {
        UserDefaults.standard.removeObject(forKey: "tts_position_\(articleUrl)")
    }
}
