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
                    .textStyle(.small)
                    .accessibilityAddTraits(.isHeader)
            }

            switch section.content {
            case .lead(let text):
                Text(text).briefHeadline(isHeader: section.title == nil)
            case .text(let text):
                Text(text)
                    .textStyle(.body)
                    .lineSpacing(DesignTokens.lineSpacing)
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
        textStyle(.title)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(isHeader ? .isHeader : [])
    }
}
