import Foundation

/// Loads one brief and reports when its text is on screen.
@MainActor
final class ReaderModel: ObservableObject {
    enum Phase: Equatable {
        case loading, shown, unreadable
        case failed(String)
    }

    @Published private(set) var phase: Phase = .loading
    private(set) var content: String?
    private(set) var brief: InsightBrief?
    private(set) var feedbackContext: PilotFeedbackContext?
    private let summary: Summary
    private let onShown: () -> Void
    private let fetch: (Summary) async throws -> PilotBriefContent

    init(summary: Summary, onShown: @escaping () -> Void = {},
         load: @escaping (Summary) async throws -> PilotBriefContent) {
        self.summary = summary
        self.onShown = onShown
        fetch = load
    }

    func load() async {
        guard phase != .shown else { return }
        phase = .loading
        do {
            let document = try await fetch(summary)
            guard !Task.isCancelled else { return }
            guard let decoded = InsightBrief.decode(from: document.content) else {
                phase = .unreadable
                return
            }
            content = document.content
            brief = decoded
            feedbackContext = document.feedbackContext(date: summary.date)
            phase = .shown
            onShown()
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(Self.message(for: error))
        }
    }

    private static func message(for error: Error) -> String {
        if let error = error as? URLError, error.code == .timedOut { return "Request timed out. Please try again." }
        if let error = error as? ArticleContentLoader.LoadError { return error.localizedDescription }
        return "Unable to load content. Check your connection."
    }
}
