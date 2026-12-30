import SwiftUI

/// Loading text that waits 300 ms, so quick loads never flash it.
struct DelayedProgress: View {
    let text: String
    @State private var isVisible = false

    var body: some View {
        VStack(spacing: 12) {
            if isVisible {
                ProgressView()
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(Color.onSurfaceVariant)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .accessibilityElement(children: .combine)
        .task {
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            isVisible = true
        }
    }
}
