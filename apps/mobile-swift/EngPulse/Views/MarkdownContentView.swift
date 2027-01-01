import SwiftUI

// MARK: - Pre-parsed block model
enum MarkdownBlock {
    case heading(level: Int, text: String)
    case paragraph(text: String)
    case unorderedList(text: String)
    case numberedList(text: String)
    case blockquote(text: String)
    case table(text: String)
    case codeBlock(text: String)
    case divider

    static func parse(_ content: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var prose: [String] = []
        var code: [String] = []
        var fenceLength: Int?

        func flushProse() {
            blocks.append(contentsOf: parseProse(prose.joined(separator: "\n")))
            prose.removeAll(keepingCapacity: true)
        }

        // Fence contents bypass paragraph splitting and Markdown normalization.
        for line in content.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let backticks = trimmed.prefix { $0 == "`" }.count
            if let openingLength = fenceLength {
                if backticks >= openingLength && backticks == trimmed.count {
                    blocks.append(.codeBlock(text: code.joined(separator: "\n")))
                    code.removeAll(keepingCapacity: true)
                    fenceLength = nil
                } else {
                    code.append(line)
                }
            } else if backticks >= 3 {
                flushProse()
                fenceLength = backticks
            } else {
                prose.append(line)
            }
        }
        if fenceLength != nil {
            blocks.append(.codeBlock(text: code.joined(separator: "\n")))
        }
        flushProse()
        return blocks
    }

    private static func parseProse(_ content: String) -> [MarkdownBlock] {
        let cleaned = content
            .replacingOccurrences(of: "(?m)([^\n])\n(#+ )", with: "$1\n\n$2", options: .regularExpression)
            .replacingOccurrences(of: "(?m)^(#+ [^\n]+)\n([^\n])", with: "$1\n\n$2", options: .regularExpression)

        return cleaned.components(separatedBy: "\n\n").compactMap { paragraph in
            let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }

            if trimmed.hasPrefix("##### ") {
                return .heading(level: 5, text: String(trimmed.dropFirst(6)))
            } else if trimmed.hasPrefix("#### ") {
                return .heading(level: 4, text: String(trimmed.dropFirst(5)))
            } else if trimmed.hasPrefix("### ") {
                return .heading(level: 3, text: String(trimmed.dropFirst(4)))
            } else if trimmed.hasPrefix("## ") {
                return .heading(level: 2, text: String(trimmed.dropFirst(3)))
            } else if trimmed.hasPrefix("# ") {
                return .heading(level: 1, text: String(trimmed.dropFirst(2)))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                return .unorderedList(text: trimmed)
            } else if trimmed.first?.isNumber == true && trimmed.contains(". ") {
                return .numberedList(text: trimmed)
            } else if trimmed.hasPrefix(">") {
                return .blockquote(text: trimmed)
            } else if isTable(trimmed) {
                return .table(text: trimmed)
            } else if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                return .divider
            } else {
                return .paragraph(text: trimmed)
            }
        }
    }

    private static func isTable(_ text: String) -> Bool {
        let lines = text.components(separatedBy: "\n")
        guard lines.count >= 2, lines[0].contains("|") else { return false }
        let separator = lines[1].trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "|"))
        let cells = separator.components(separatedBy: "|")
        return cells.allSatisfy {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
                .range(of: "^:?-+:?$", options: .regularExpression) != nil
        }
    }
}

struct MarkdownContentView: View {
    private enum Layout {
        static let blockquoteBarWidth: CGFloat = 4
    }

    let blocks: [MarkdownBlock]

    init(content: String) {
        self.blocks = MarkdownBlock.parse(content)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
                    .textSelection(.enabled)
            }
        }
        .textStyle(.body)
        .lineSpacing(DesignTokens.lineSpacing)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(_, let text):
            headingView(text)
        case .paragraph(let text):
            inlineMarkdown(text)
                .fixedSize(horizontal: false, vertical: true)
        case .unorderedList(let text):
            unorderedListView(text)
        case .numberedList(let text):
            numberedListView(text)
        case .blockquote(let text):
            blockquoteView(text)
        case .table(let text):
            tableView(text)
        case .codeBlock(let text):
            codeBlockView(text)
        case .divider:
            Divider().padding(.vertical, 8)
        }
    }

    private func headingView(_ text: String) -> some View {
        inlineMarkdown(text)
            .textStyle(.heading)
            .padding(.top, 8)
    }

    // MARK: - Block Elements

    private func unorderedListView(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                let cleanLine = line.trimmingCharacters(in: .whitespaces)
                if cleanLine.hasPrefix("- ") || cleanLine.hasPrefix("* ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•")
                            .foregroundStyle(Color.onSurfaceVariant)
                            .accessibilityHidden(true)
                        inlineMarkdown(String(cleanLine.dropFirst(2)))
                    }
                } else if !cleanLine.isEmpty {
                    inlineMarkdown(cleanLine)
                        .padding(.leading, 16)
                }
            }
        }
    }

    private func numberedListView(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                let cleanLine = line.trimmingCharacters(in: .whitespaces)
                if let dotIndex = cleanLine.firstIndex(of: "."),
                   cleanLine[cleanLine.startIndex..<dotIndex].allSatisfy({ $0.isNumber }) {
                    let textStart = cleanLine.index(after: dotIndex)
                    let itemText = String(cleanLine[textStart...]).trimmingCharacters(in: .whitespaces)
                    let number = String(cleanLine[..<dotIndex])
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(number).")
                            .monospacedDigit()
                            .foregroundStyle(Color.onSurfaceVariant)
                        inlineMarkdown(itemText)
                    }
                } else if !cleanLine.isEmpty {
                    inlineMarkdown(cleanLine)
                        .padding(.leading, 28)
                }
            }
        }
    }

    private func blockquoteView(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Capsule()
                .fill(Color.outlineVariant)
                .frame(width: Layout.blockquoteBarWidth)
            inlineMarkdown(text.replacingOccurrences(of: "^>\\s*", with: "", options: .regularExpression))
                .foregroundStyle(Color.onSurfaceVariant)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
    }

    func tableView(_ content: String) -> some View {
        let rows = content.components(separatedBy: "\n").filter { !$0.isEmpty }
        let dataRows = rows.filter { row in
            !row.contains("---") && !row.contains(":-")
        }

        return VStack(spacing: 0) {
            ForEach(Array(dataRows.enumerated()), id: \.offset) { rowIndex, row in
                tableRowView(row: row, isHeader: rowIndex == 0)
                if rowIndex < dataRows.count - 1 { Divider() }
            }
        }
    }

    private func tableRowView(row: String, isHeader: Bool) -> some View {
        let cells = row.components(separatedBy: "|")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                inlineMarkdown(cell)
                    .textStyle(.small, isHeader ? .onSurfaceVariant : .onSurface)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .lineSpacing(0)
        .padding(.vertical, 8)
    }

    private func codeBlockView(_ text: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(text)
                .textStyle(.code)
                .lineSpacing(0)
                .padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.panel)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.cornerRadius))
    }

    // MARK: - Inline Markdown

    func inlineMarkdown(_ text: String) -> Text {
        Text(BriefText.inline(text))
    }
}
