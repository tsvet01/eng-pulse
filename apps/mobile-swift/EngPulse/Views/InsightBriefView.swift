import SwiftUI

struct InsightBriefView: View {
    let brief: InsightBrief
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.sectionSpacing) {
            Text(BriefText.headline(brief, title: title))
                .briefHeadline()

            ForEach(BriefText.sections(brief), id: \.title) { section in
                if section.isAction {
                    BriefSectionView(section: section)
                        .padding(16)
                        .background(Color.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else {
                    BriefSectionView(section: section)
                }
            }
        }
    }
}

private struct BriefSectionView: View {
    let section: BriefSection

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(section.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.onSurfaceVariant)
                .accessibilityAddTraits(.isHeader)

            switch section.content {
            case .text(let text):
                Text(text)
                    .font(.body)
                    .lineSpacing(5)
                    .foregroundStyle(Color.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            case .markdown(let markdown):
                MarkdownContentView(content: markdown)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
