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
        }
        return result
    }

    /// The key idea, or the article title exactly as written when there is none.
    static func headline(_ brief: InsightBrief, title: String) -> AttributedString {
        let idea = brief.keyIdea.trimmingCharacters(in: .whitespacesAndNewlines)
        return idea.isEmpty ? AttributedString(title) : styled(idea) { _ in false }
    }

    static func sections(_ brief: InsightBrief) -> [BriefSection] {
        func short(_ title: String, _ body: String?, isAction: Bool = false) -> BriefSection? {
            let body = (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            return BriefSection(title: title, content: .text(styled(body) { _ in false }), isAction: isAction)
        }
        let hasDetail = !brief.deepDive.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return [
            short("Why it matters", brief.whyItMatters),
            short("What to change", brief.whatToChange, isAction: true),
            hasDetail ? BriefSection(title: "Deep dive", content: .markdown(brief.deepDive)) : nil,
        ].compactMap { $0 }
    }
}

struct BriefSection {
    enum Content {
        case text(AttributedString)
        case markdown(String)
    }

    let title: String
    let content: Content
    /// The one thing to act on, so the reader sets it apart.
    var isAction = false
}
