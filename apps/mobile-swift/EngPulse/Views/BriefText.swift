import Foundation

/// Brief sections as styled text.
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
            // Names of code stay in the font of the sentence. Only code blocks are fixed-width.
            if let intent = run.inlinePresentationIntent, intent.contains(.code) {
                result[run.range].inlinePresentationIntent = intent.subtracting(.code)
            }
        }
        return result
    }

    /// Starts with the key idea, or with the article title exactly as written when there is none.
    static func sections(_ brief: InsightBrief, title: String) -> [BriefSection] {
        let idea = brief.keyIdea.trimmingCharacters(in: .whitespacesAndNewlines)
        func short(_ title: String, _ body: String?) -> BriefSection? {
            let body = (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            return BriefSection(title: title, content: .text(styled(body) { _ in false }))
        }
        let hasDetail = !brief.deepDive.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return [
            idea.isEmpty
                ? BriefSection(title: nil, content: .lead(AttributedString(title)))
                : BriefSection(title: "Key idea", content: .lead(styled(idea) { _ in false })),
            short("Why it matters", brief.whyItMatters),
            short("What to change", brief.whatToChange),
            hasDetail ? BriefSection(title: "Deep dive", content: .markdown(brief.deepDive)) : nil,
        ].compactMap { $0 }
    }
}

struct BriefSection {
    enum Content {
        case lead(AttributedString)
        case text(AttributedString)
        case markdown(String)
    }

    let title: String?
    let content: Content
}
