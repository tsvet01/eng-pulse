import SwiftUI

struct InsightBriefView: View {
    let brief: InsightBrief
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(BriefText.headline(brief, title: title))
                .briefHeadline()
                .padding(.bottom, 6)

            ForEach(Array(BriefText.paragraphs(brief).enumerated()), id: \.offset) { _, paragraph in
                Text(paragraph)
                    .font(.body)
                    .lineSpacing(5)
                    .foregroundStyle(Color.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            MarkdownContentView(content: brief.deepDive)
        }
    }
}

extension View {
    /// The first thing in the reader: the key idea, or the title when there is no key idea.
    func briefHeadline() -> some View {
        font(.system(.title2, design: .serif, weight: .semibold))
            .foregroundStyle(Color.onSurface)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}
