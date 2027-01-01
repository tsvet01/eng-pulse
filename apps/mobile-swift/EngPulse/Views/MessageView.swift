import SwiftUI

/// A short message in place of content, with an optional way to try again.
struct MessageView: View {
    let title: String
    var message: String?
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .textStyle(.heading)
                .accessibilityAddTraits(.isHeader)
            if let message {
                Text(message).textStyle(.body, .onSurfaceVariant)
            }
            if let retry {
                Button("Try again", action: retry).frame(minHeight: 44)
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}
