import Foundation

/// Brief sections as styled text, so sections read as paragraphs, not cards.
enum BriefText {
    /// Brief text comes from other people's articles, so only secure web links stay tappable.
    static func inline(_ markdown: String) -> AttributedString {
        styled(markdown) { $0.scheme?.lowercased() == "https" }
    }

    private static func styled(_ markdown: String, keepsLink: (URL) -> Bool) -> AttributedString {
        let parsed = (try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
        var result = parsed
        for run in parsed.runs {
            if let link = run.link, !keepsLink(link) { result[run.range].link = nil }
        }
        return result
    }

    /// The key idea, or the article title exactly as written when there is none.
    static func headline(_ brief: InsightBrief, title: String) -> AttributedString {
        let idea = brief.keyIdea.trimmingCharacters(in: .whitespacesAndNewlines)
        return idea.isEmpty ? AttributedString(title) : styled(idea) { _ in false }
    }

    static func paragraphs(_ brief: InsightBrief) -> [AttributedString] {
        [("Why it matters.", brief.whyItMatters), ("What to change.", brief.whatToChange ?? "")].compactMap { lead, body in
            let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            var result = AttributedString(lead)
            result.inlinePresentationIntent = .stronglyEmphasized
            return result + AttributedString(" ") + styled(body) { _ in false }
        }
    }
}
