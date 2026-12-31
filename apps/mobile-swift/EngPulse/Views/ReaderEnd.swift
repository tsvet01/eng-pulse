import SwiftUI

/// What follows a brief, on one quiet line: the ratings and a link to the original article.
struct ReaderEnd<Ratings: View>: View {
    let summary: Summary
    @ViewBuilder let ratings: () -> Ratings

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) { ratings() }
                .frame(maxWidth: .infinity, alignment: .leading)
            if let host = summary.originalHost, let url = summary.originalUrl.flatMap(URL.init(string:)) {
                Link(destination: url) {
                    Image(systemName: "arrow.up.right")
                        .font(.subheadline)
                        .foregroundStyle(Color.onSurfaceVariant)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Read the original on \(host)")
            }
        }
    }
}
