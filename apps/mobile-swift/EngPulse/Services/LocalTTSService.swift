import Foundation
import AVFoundation
import SwiftUI
import Combine

// MARK: - Local TTS Service (AVSpeechSynthesizer)
@MainActor
class LocalTTSService: NSObject, ObservableObject {
    private let synthesizer: AVSpeechSynthesizer
    private let voice: () -> AVSpeechSynthesisVoice?
    private var currentTextLength: Int = 0
    private let activateSession: () throws -> Void

    @Published var isPlaying: Bool = false
    @Published var progress: Double = 0.0

    /// Called when an utterance finishes naturally (not on stop/cancel), so
    /// callers can distinguish completion from interruption.
    var onSpeechFinished: (() -> Void)?

    init(synthesizer: AVSpeechSynthesizer = AVSpeechSynthesizer(),
         voice: @escaping () -> AVSpeechSynthesisVoice? = { AVSpeechSynthesisVoice(language: "en-US") },
         activateSession: @escaping () throws -> Void = AudioPlayerService.activatePlaybackSession) {
        self.synthesizer = synthesizer
        self.voice = voice
        self.activateSession = activateSession
        super.init()
        synthesizer.delegate = self
    }

    /// Runs on every start and resume, because a phone call can end the session.
    private func prepareSession() {
        do {
            try activateSession()
        } catch {
            print("Audio session configuration error: \(error)")
        }
    }

    // MARK: - Playback Control

    func speak(text: String, rate: Double) {
        synthesizer.stopSpeaking(at: .immediate)
        prepareSession()

        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = Float(rate)
        utterance.voice = voice()

        currentTextLength = text.count
        isPlaying = true
        progress = 0.0
        synthesizer.speak(utterance)
    }

    func pause() {
        guard isPlaying else { return }
        synthesizer.pauseSpeaking(at: .immediate)
        isPlaying = false
    }

    func resume() {
        prepareSession()
        synthesizer.continueSpeaking()
        isPlaying = true
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        isPlaying = false
        progress = 0.0
        currentTextLength = 0
    }
}

// MARK: - AVSpeechSynthesizerDelegate
extension LocalTTSService: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.currentTextLength > 0 else { return }
            self.progress = Double(characterRange.location + characterRange.length) / Double(self.currentTextLength)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            // Only process if synthesizer is not already speaking a new utterance
            guard !synthesizer.isSpeaking else { return }
            self.isPlaying = false
            self.progress = 1.0
            self.onSpeechFinished?()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            // Only process if synthesizer is not already speaking a new utterance
            guard !synthesizer.isSpeaking else { return }
            self.isPlaying = false
            self.progress = 0.0
        }
    }
}
