import SwiftUI

struct InsightBriefView: View {
    let brief: InsightBrief
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.sectionSpacing) {
            ForEach(BriefText.sections(brief, title: title), id: \.title) { section in
                BriefSectionView(section: section)
            }
        }
    }
}

private struct BriefSectionView: View {
    let section: BriefSection

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title = section.title {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.onSurfaceVariant)
                    .accessibilityAddTraits(.isHeader)
            }

            switch section.content {
            case .lead(let text):
                Text(text).briefHeadline(isHeader: section.title == nil)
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
    /// The large text at the top of the reader. It is a heading only when nothing above it names it.
    func briefHeadline(isHeader: Bool = true) -> some View {
        font(.system(.title2, design: .serif, weight: .semibold))
            .foregroundStyle(Color.onSurface)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(isHeader ? .isHeader : [])
    }
}
