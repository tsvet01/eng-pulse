import SwiftUI

/// Starts, pauses or resumes audio for the brief on screen.
struct ListenButton: View {
    let summary: Summary
    let content: String?
    @EnvironmentObject private var tts: TTSService

    private var isThisBrief: Bool { tts.currentArticleUrl == summary.url }
    private var isPreparing: Bool { isThisBrief && tts.state == .loading }

    var body: some View {
        Button {
            if let content { tts.toggle(summary, content: content) }
        } label: {
            Image(systemName: "headphones")
                .barButtonArea()
        }
        .disabled(content == nil || isPreparing)
        .accessibilityLabel(label)
    }

    private var label: String {
        guard isThisBrief else { return tts.state == .stopped ? "Listen to summary" : "Play this article" }
        switch tts.state {
        case .loading: return "Loading audio"
        case .playing: return "Pause audio"
        case .paused: return "Resume audio"
        case .stopped: return "Listen to summary"
        }
    }
}

extension TTSService {
    /// The speech text is an autoclosure, so it is built only when playback starts.
    func toggle(_ summary: Summary, content: String) {
        togglePlayPause(
            SpeechTextBuilder.speechText(for: summary, content: content),
            audio: summary.audio,
            articleUrl: summary.url,
            articleTitle: summary.title
        )
    }
}

extension View {
    /// Full touch size before iOS 26, where the bar adds no space around its buttons.
    @ViewBuilder
    func barButtonArea() -> some View {
        if #available(iOS 26, *) { self } else { frame(minWidth: 44, minHeight: 44) }
    }

    /// For pages with text in the header. Keeps it readable while the page scrolls underneath, as older systems already do.
    @ViewBuilder
    func readableHeader() -> some View {
        if #available(iOS 26, *) { scrollEdgeEffectStyle(.hard, for: .top) } else { self }
    }
}
