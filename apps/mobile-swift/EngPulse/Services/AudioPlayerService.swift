import Foundation
import AVFoundation
import Combine

// MARK: - Audio Player Service
@MainActor
class AudioPlayerService: NSObject, ObservableObject {
    enum PlaybackError: LocalizedError {
        case unavailable(code: Int? = nil)

        var errorDescription: String? {
            guard case .unavailable(let code?) = self else {
                return "Audio could not start. Check your audio output and try again."
            }
            return "Audio could not start. Check your audio output and try again. (Code \(code))"
        }
    }
    private var audioPlayer: AVAudioPlayer?
    private var progressTimer: Timer?
    private let activateSession: () throws -> Void

    @Published var isPlaying: Bool = false
    @Published var progress: Double = 0.0
    @Published var duration: TimeInterval = 0.0

    /// Called when a track plays through to its natural end (not on stop/pause
    /// or decode errors), so callers can distinguish completion from
    /// interruption without inferring it from `isPlaying` flips.
    var onPlaybackFinished: (() -> Void)?
    var onPlaybackFailed: (() -> Void)?

    init(activateSession: @escaping () throws -> Void = AudioPlayerService.activatePlaybackSession) {
        self.activateSession = activateSession
        super.init()
    }

    static func activatePlaybackSession() throws {
        let session = AVAudioSession.sharedInstance()
        // Bluetooth output is always on for playback; its option is for recording.
        try session.setCategory(.playback, mode: .default)
        // Interruptions can deactivate an already configured session.
        try session.setActive(true)
    }

    /// Returns the error code if setup fails. Only the player knows whether
    /// sound can start, so a setup error alone does not stop playback.
    private func prepareSession() -> Int? {
        do {
            try activateSession()
            return nil
        } catch {
            print("Audio session error: \(error)")
            return (error as NSError).code
        }
    }

    // MARK: - Playback Control

    func play(from url: URL, rate: Double = 1) throws {
        stop()
        let sessionError = prepareSession()
        // Keep file/decoder errors distinct from unavailable audio output so a
        // playlist can skip an invalid article instead of stopping every item.
        let player = try AVAudioPlayer(contentsOf: url)
        player.delegate = self
        if rate != 1 {
            player.enableRate = true
            player.rate = Float(rate)
        }
        // With a working session, only a bad file fails to prepare.
        guard player.prepareToPlay() || sessionError != nil else { throw CocoaError(.fileReadCorruptFile) }
        guard player.play() else {
            throw PlaybackError.unavailable(code: sessionError)
        }
        audioPlayer = player
        duration = player.duration
        isPlaying = true
        startProgressTimer()
    }

    func pause() {
        audioPlayer?.pause()
        isPlaying = false
        stopProgressTimer()
    }

    func resume() throws {
        let sessionError = prepareSession()
        guard let audioPlayer, audioPlayer.play() else {
            stop()
            throw PlaybackError.unavailable(code: sessionError)
        }
        isPlaying = true
        startProgressTimer()
    }

    func stop() {
        stopProgressTimer()
        audioPlayer?.stop()
        audioPlayer = nil
        isPlaying = false
        progress = 0.0
        duration = 0.0
    }

    var rate: Double { Double(audioPlayer?.rate ?? 1) }

    var currentTime: TimeInterval {
        audioPlayer?.currentTime ?? 0
    }

    func seek(to time: TimeInterval) {
        guard let player = audioPlayer else { return }
        player.currentTime = max(0, min(time, player.duration))
    }

    func seek(by seconds: TimeInterval) {
        guard let player = audioPlayer else { return }
        seek(to: player.currentTime + seconds)
    }

    // MARK: - Progress Tracking

    private func startProgressTimer() {
        progressTimer?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self,
                  let player = self.audioPlayer,
                  player.duration > 0 else { return }

            self.progress = player.currentTime / player.duration
        }
        RunLoop.main.add(timer, forMode: .common)
        progressTimer = timer
    }

    private func stopProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    deinit {
        progressTimer?.invalidate()
    }
}

// MARK: - AVAudioPlayerDelegate
extension AudioPlayerService: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard self.audioPlayer === player else { return }
            guard flag else {
                self.stop()
                self.onPlaybackFailed?()
                return
            }
            self.isPlaying = false
            self.progress = 1.0  // Show complete
            self.stopProgressTimer()
            self.onPlaybackFinished?()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in
            guard self.audioPlayer === player else { return }
            print("Audio player decode error: \(error?.localizedDescription ?? "unknown")")
            self.stop()
            self.onPlaybackFailed?()
        }
    }
}
