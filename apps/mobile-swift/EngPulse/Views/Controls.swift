import SwiftUI

/// One word in a row of choices. The hidden bold copy keeps the space, so choosing a word does not move the others.
struct ChoiceLabel: View {
    let word: String
    let isSelected: Bool

    var body: some View {
        Text(word).textStyle(.heading).hidden()
            .overlay(alignment: .leading) {
                Text(word)
                    .textStyle(isSelected ? .heading : .body, isSelected ? .accentColor : .onSurface)
                    .fixedSize()
            }
            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }
}

/// The one filled button, for a screen's main action.
struct MainButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textStyle(.heading, isEnabled ? .onAccent : .onSurfaceVariant)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(isEnabled ? Color.accentColor : .panel, in: RoundedRectangle(cornerRadius: DesignTokens.cornerRadius))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
