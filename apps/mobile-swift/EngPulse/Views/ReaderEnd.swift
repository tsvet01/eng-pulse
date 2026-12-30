import SwiftUI

/// What follows a brief: the original article, the ratings and the next older brief.
struct ReaderEnd<Ratings: View>: View {
    let summary: Summary
    let older: Summary?
    @ViewBuilder let ratings: () -> Ratings

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let host = summary.originalHost, let url = summary.originalUrl.flatMap(URL.init(string:)) {
                Link(destination: url) {
                    row("\(summary.title)\nRead the original on \(host)", symbol: "arrow.up.right")
                }
            } else {
                row(summary.title)
            }
            ratings()
            if let older {
                NavigationLink(value: older) {
                    row(older.title, symbol: "chevron.right")
                }
                .accessibilityHint("Opens the previous brief")
            }
        }
        .buttonStyle(.plain)
    }

    private func row(_ text: String, symbol: String? = nil) -> some View {
        HStack(spacing: 16) {
            Text(verbatim: text)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let symbol {
                Image(systemName: symbol)
                    .accessibilityHidden(true)
            }
        }
        .font(.subheadline)
        .foregroundStyle(Color.onSurfaceVariant)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}
