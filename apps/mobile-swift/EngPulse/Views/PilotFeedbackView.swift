import SwiftUI

extension PilotFeedbackAspect {
    var title: String { self == .selection ? "Article" : "Summary" }
    var choices: [(value: Int, word: String)] {
        self == .selection ? [(1, "Useful"), (-1, "Not useful")] : [(1, "Good"), (-1, "Poor")]
    }
}

/// Two ratings in plain words, lined up as a small table.
struct PilotFeedbackView: View {
    @ObservedObject var model: PilotFeedbackModel
    let context: PilotFeedbackContext
    @State private var saveError: PilotFeedbackNotice?

    private var record: PilotFeedbackRecord { model.record(for: context) }
    private var isLocked: Bool { model.isSyncing || !model.isActive }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Large text gets a line for each word.
            ViewThatFits(in: .horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 0) {
                    ForEach(PilotFeedbackAspect.allCases, id: \.self) { aspect in
                        GridRow { rating(aspect) }
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(PilotFeedbackAspect.allCases, id: \.self) { rating($0) }
                }
            }
            .font(.subheadline)
            .disabled(isLocked)
            if let notice = saveError ?? model.notice(for: context) {
                HStack(alignment: .firstTextBaseline) {
                    Text(notice.message)
                        .accessibilityIdentifier("feedback.status")
                    Spacer(minLength: 8)
                    if notice.canRetry {
                        Button {
                            saveError = nil
                            Task { await model.refresh(context: context) }
                        } label: {
                            Text("Retry")
                                .foregroundStyle(Color.accentColor)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .disabled(isLocked)
                        .accessibilityIdentifier("feedback.retry")
                    }
                }
                .font(.footnote)
                .foregroundStyle(Color.onSurfaceVariant)
            }
        }
        .task(id: context) {
            await model.refresh(context: context)
            while !Task.isCancelled && model.isActive {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                if !record.pending.isEmpty { await model.synchronize() }
            }
        }
    }

    @ViewBuilder
    private func rating(_ aspect: PilotFeedbackAspect) -> some View {
        Text(aspect.title)
            .foregroundStyle(Color.onSurfaceVariant)
            .accessibilityHidden(true)
        ForEach(aspect.choices, id: \.value) { choice in
            choiceButton(aspect, value: choice.value, word: choice.word)
        }
    }

    private func choiceButton(_ aspect: PilotFeedbackAspect, value: Int, word: String) -> some View {
        let selected = record.displayed(aspect) == value
        let choice = record.choice(tapping: value, aspect)
        return Button {
            rate(choice, aspect: aspect)
        } label: {
            // The hidden bold copy keeps the space, so choosing a word does not move the others.
            Text(word).fontWeight(.semibold).hidden()
                .overlay(alignment: .leading) {
                    Text(word)
                        .fontWeight(selected ? .semibold : .regular)
                        .foregroundStyle(selected ? Color.accentColor : Color.onSurface)
                        .fixedSize()
                }
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(aspect.title): \(word)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(choice == nil ? "Clears your rating" : "")
        .accessibilityIdentifier("feedback.\(aspect.rawValue).\(value == 1 ? "up" : "down")")
    }

    private func rate(_ value: Int?, aspect: PilotFeedbackAspect) {
        do {
            try model.set(value: value, aspect: aspect, context: context)
            saveError = nil
            Task { await model.synchronize() }
        } catch {
            saveError = (error as? PilotError) == .mappingUnavailable
                ? PilotFeedbackNotice(message: "This older summary could not be matched. Retry feedback when available.", canRetry: true)
                : PilotFeedbackNotice(message: "Couldn’t save this rating on your device. Please try your choice again.", canRetry: false)
        }
    }
}
