import SwiftUI

struct PilotFeedbackView: View {
    @ObservedObject var model: PilotFeedbackModel
    let context: PilotFeedbackContext
    @State private var saveError: PilotFeedbackNotice?

    private var record: PilotFeedbackRecord { model.record(for: context) }
    private var isLocked: Bool { model.isSyncing || !model.isActive }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(.selection, title: "Good pick")
            row(.brief, title: "Good summary")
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

    private func row(_ aspect: PilotFeedbackAspect, title: String) -> some View {
        HStack(spacing: 0) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Color.onSurfaceVariant)
            Spacer(minLength: 8)
            thumb(aspect, value: 1, symbol: "hand.thumbsup", label: "\(title): yes")
            thumb(aspect, value: -1, symbol: "hand.thumbsdown", label: "\(title): no")
        }
        .disabled(isLocked)
    }

    private func thumb(_ aspect: PilotFeedbackAspect, value: Int, symbol: String, label: String) -> some View {
        let selected = record.displayed(aspect) == value
        let choice = record.choice(tapping: value, aspect)
        return Button {
            rate(choice, aspect: aspect)
        } label: {
            Image(systemName: symbol + (selected ? ".fill" : ""))
                .foregroundStyle(selected ? Color.accentColor : Color.onSurfaceVariant)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isLocked ? 0.5 : 1)
        .accessibilityLabel(label)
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
