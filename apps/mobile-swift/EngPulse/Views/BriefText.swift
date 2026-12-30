import Foundation

/// Brief sections as styled text, so sections read as paragraphs, not cards.
enum BriefText {
    static func inline(_ markdown: String) -> AttributedString {
        (try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
    }

    /// The key idea, or the article title exactly as written when there is none.
    static func headline(_ brief: InsightBrief, title: String) -> AttributedString {
        let idea = brief.keyIdea.trimmingCharacters(in: .whitespacesAndNewlines)
        return idea.isEmpty ? AttributedString(title) : inline(idea)
    }

    static func paragraphs(_ brief: InsightBrief) -> [AttributedString] {
        [("Why it matters.", brief.whyItMatters), ("What to change.", brief.whatToChange ?? "")].compactMap { lead, body in
            let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            var result = AttributedString(lead)
            result.inlinePresentationIntent = .stronglyEmphasized
            return result + AttributedString(" ") + inline(body)
        }
    }
}
