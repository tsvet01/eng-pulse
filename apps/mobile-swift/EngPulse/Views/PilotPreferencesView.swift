import SwiftUI

struct PilotPreferencesSettingsLink: View {
    @ObservedObject var model: PilotPreferencesModel
    @State private var isOpen = false

    var body: some View {
        Button {
            withoutSlide { isOpen = true }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your interests")
                        .textStyle(.body)
                    Text(summary)
                        .textStyle(.small)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .textStyle(.small)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("preferences.open")
        .navigationDestination(isPresented: $isOpen) { PilotPreferencesView(model: model).quickPage() }
    }

    private var summary: String {
        if model.needsReload { return "Review saved interests" }
        if model.hasChanges { return "Unsaved changes" }
        guard let saved = model.saved else { return "Choose topics and technical depth" }
        let names = saved.topics.filter { saved.preferences.interests.contains($0.id) }.map(\.name)
        if !names.isEmpty { return names.joined(separator: " · ") }
        if !saved.preferences.excludedTopics.isEmpty { return "\(saved.preferences.excludedTopics.count) topics to avoid" }
        return "No preferred topics yet"
    }
}

struct PilotPreferencesView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject var model: PilotPreferencesModel
    @State private var showsAvoidedTopics = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.sectionSpacing) {
                Text("Everyone gets the same brief for now. Choose topics and a technical level, and we’ll use them when personal picks launch.")
                    .textStyle(.small)

                if let saved = model.saved {
                    VStack(alignment: .leading, spacing: 0) {
                        sectionHeading("More of this", detail: "\(model.draft.interests.count) selected")
                        ForEach(saved.topics) { topic in topicRow(topic) }
                    }
                    avoidedTopics(saved.topics)
                } else if model.errorMessage == nil {
                    ProgressView("Loading interests")
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .padding(.horizontal, DesignTokens.pagePadding)
            .padding(.top, DesignTokens.pageTop)
            .padding(.bottom, 24)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .readableHeader()
        .background(Color.surface)
        .navigationTitle("Your interests")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) { saveBar }
        .task { await model.load() }
    }

    private var editingDisabled: Bool { model.isBusy || model.needsReload }

    private func sectionHeading(_ title: String, style: TextStyle = .small, detail: String) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout())
        return layout {
            Text(title).textStyle(style).accessibilityAddTraits(.isHeader)
            if !dynamicTypeSize.isAccessibilitySize { Spacer() }
            Text(detail).textStyle(.small)
        }
    }

    private func topicRow(_ topic: PilotTopic) -> some View {
        let selected = model.choice(for: topic.id) == .interested
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                model.setChoice(selected ? .neutral : .interested, topic: topic.id)
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(topic.name).textStyle(.body)
                        Text(topic.description).textStyle(.small)
                        if model.choice(for: topic.id) == .excluded {
                            Text("In Topics to avoid").textStyle(.small, .tertiaryAccent)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    selectionMark(selected)
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(editingDisabled)
            .accessibilityLabel("\(topic.name). \(topic.description)")
            .accessibilityValue(selected ? "Selected" : model.choice(for: topic.id) == .excluded ? "Avoided" : "Not selected")
            .accessibilityHint(selected ? "Remove from your interests" : "Add to your interests")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("preferences.\(topic.id)")

            if selected {
                depthChoices(for: topic).padding(.bottom, 12)
            }
        }
    }

    private func depthChoices(for topic: PilotTopic) -> some View {
        let current = model.draft.depthByTopic[topic.id]
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .leading), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
        return VStack(alignment: .leading, spacing: 0) {
            Text("Technical depth").textStyle(.small)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
                depthButton(nil, topic: topic.id, selected: current == nil)
                ForEach(PilotTechnicalDepth.allCases, id: \.self) { depth in
                    depthButton(depth, topic: topic.id, selected: current == depth)
                }
            }
            Text(current?.explanation ?? "A mix of accessible and detailed articles.")
                .textStyle(.small)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(editingDisabled)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(topic.name) technical depth")
    }

    private func depthButton(_ depth: PilotTechnicalDepth?, topic: String, selected: Bool) -> some View {
        Button {
            model.setDepth(depth, topic: topic)
        } label: {
            ChoiceLabel(word: depth?.rawValue.capitalized ?? "Any depth", isSelected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("preferences.\(topic).depth.\(depth?.rawValue ?? "any")")
    }

    private func avoidedTopics(_ topics: [PilotTopic]) -> some View {
        DisclosureGroup(isExpanded: $showsAvoidedTopics) {
            VStack(spacing: 0) {
                ForEach(topics) { topic in
                    let selected = model.choice(for: topic.id) == .excluded
                    Button {
                        model.setChoice(selected ? .neutral : .excluded, topic: topic.id)
                    } label: {
                        HStack(spacing: 12) {
                            Text(topic.name)
                                .textStyle(.body)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            selectionMark(selected)
                        }
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(editingDisabled)
                    .accessibilityValue(selected ? "Avoided" : "Not avoided")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("preferences.avoid.\(topic.id)")
                }
            }
        } label: {
            sectionHeading("Topics to avoid", style: .body, detail: model.draft.excludedTopics.isEmpty ? "Optional" : "\(model.draft.excludedTopics.count)")
                .frame(minHeight: 44)
        }
        .tint(.onSurfaceVariant)
    }

    private func selectionMark(_ selected: Bool) -> some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .textStyle(.title, selected ? .accentColor : .outlineVariant)
            .accessibilityHidden(true)
    }

    private var saveBar: some View {
        VStack(spacing: 10) {
            if let error = model.errorMessage {
                Text(error).textStyle(.small, .tertiaryAccent)
                    .accessibilityIdentifier("preferences.error")
                Button(model.needsReload ? "Reload saved interests" : "Try again") {
                    Task { await model.load(discardDraft: true) }
                }
                .frame(minHeight: 44)
                .disabled(model.isBusy)
                .accessibilityIdentifier("preferences.reload")
            } else {
                Text(model.savedMessage ?? (model.hasChanges ? "Unsaved changes" : "Personal daily picks are coming soon."))
                    .textStyle(.small)
                    .accessibilityIdentifier("preferences.status")
            }
            Button {
                Task { await model.save() }
            } label: {
                HStack(spacing: 8) {
                    if model.isBusy { ProgressView().tint(Color.onSurfaceVariant) }
                    Text(model.isBusy ? "Updating interests…" : "Save interests")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .buttonStyle(MainButtonStyle())
            .disabled(!canSave)
            .accessibilityIdentifier("preferences.save")
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, DesignTokens.pagePadding)
        .padding(.vertical, 12)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .background(Color.surface)
    }

    private var canSave: Bool { model.hasChanges && !editingDisabled }
}

private extension PilotTechnicalDepth {
    var explanation: String {
        switch self {
        case .introductory: return "Foundations, context and clear explanations."
        case .intermediate: return "Working knowledge, with more technical detail."
        case .advanced: return "Deep technical detail and specialist knowledge."
        }
    }
}
