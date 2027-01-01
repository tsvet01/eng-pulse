import SwiftUI

// MARK: - Feedback Keys (centralized)

enum FeedbackKeys {
    static func selection(_ url: String) -> String { "feedback_selection_\(url)" }
    static func summary(_ url: String) -> String { "feedback_summary_\(url)" }
}

// MARK: - FeedbackWidget

struct FeedbackWidget: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let summaryUrl: String
    let promptVersion: String?
    @State private var selectionFeedback: String
    @State private var summaryFeedback: String

    init(summaryUrl: String, promptVersion: String?) {
        self.summaryUrl = summaryUrl
        self.promptVersion = promptVersion
        _selectionFeedback = State(initialValue: UserDefaults.standard.string(forKey: FeedbackKeys.selection(summaryUrl)) ?? "")
        _summaryFeedback = State(initialValue: UserDefaults.standard.string(forKey: FeedbackKeys.summary(summaryUrl)) ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Was this useful?")
                .textStyle(.heading)
                .padding(.bottom, 4)
            feedbackRow(label: "Article Pick", current: selectionFeedback) { type in rate(aspect: "selection", type: type) }
            feedbackRow(label: "Summary Quality", current: summaryFeedback) { type in rate(aspect: "summary", type: type) }
        }
    }

    @ViewBuilder
    private func feedbackRow(label: String, current: String, onRate: @escaping (String) -> Void) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout())
        layout {
            Text(label)
                .textStyle(.body)
            if !dynamicTypeSize.isAccessibilitySize { Spacer() }
            HStack(spacing: 12) {
                Button { onRate("up") } label: {
                    Image(systemName: current == "up" ? "hand.thumbsup.fill" : "hand.thumbsup")
                        .textStyle(.title, current == "up" ? .accentColor : .onSurfaceVariant)
                        .frame(minWidth: 44, minHeight: 44)
                        .background(current == "up" ? Color.accentColor.opacity(0.1) : Color.clear, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Helpful \(label)")
                .accessibilityAddTraits(current == "up" ? [.isSelected] : [])
                Button { onRate("down") } label: {
                    Image(systemName: current == "down" ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                        .textStyle(.title, current == "down" ? .accentColor : .onSurfaceVariant)
                        .frame(minWidth: 44, minHeight: 44)
                        .background(current == "down" ? Color.accentColor.opacity(0.1) : Color.clear, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Unhelpful \(label)")
                .accessibilityAddTraits(current == "down" ? [.isSelected] : [])
            }
        }
    }

    private func rate(aspect: String, type: String) {
        let current = aspect == "selection" ? selectionFeedback : summaryFeedback
        let newValue = current == type ? "" : type
        if aspect == "selection" { selectionFeedback = newValue }
        else { summaryFeedback = newValue }
        let key = aspect == "selection" ? FeedbackKeys.selection(summaryUrl) : FeedbackKeys.summary(summaryUrl)
        UserDefaults.standard.set(newValue, forKey: key)
        let val: String? = newValue.isEmpty ? nil : newValue
        Task {
            await FeedbackService.shared.submitFeedback(
                summaryURL: summaryUrl,
                selectionFeedback: aspect == "selection" ? val : nil,
                summaryFeedback: aspect == "summary" ? val : nil,
                promptVersion: promptVersion
            )
        }
    }
}

// MARK: - DetailView

struct DetailView: View {
    let summary: Summary
    let cacheService: CacheService?
    let feedback: PilotFeedbackModel?
    let isAdmin: Bool

    @EnvironmentObject private var ttsService: TTSService
    @Environment(\.openURL) private var openURL
    @StateObject private var reader: ReaderModel
    @StateObject private var versions: ComparisonModel
    @State private var showInfo = false
    @State private var loadTask: Task<Void, Never>?

    init(summary: Summary, saved: PilotBriefContent? = nil, cacheService: CacheService? = nil, feedback: PilotFeedbackModel? = nil,
         isAdmin: Bool = false, versions: ComparisonModel? = nil, onShown: @escaping () -> Void = {}) {
        self.summary = summary
        self.cacheService = cacheService
        self.feedback = feedback
        self.isAdmin = isAdmin
        _versions = StateObject(wrappedValue: versions ?? ComparisonModel(date: summary.date))
        _reader = StateObject(wrappedValue: ReaderModel(summary: summary, saved: saved, onShown: onShown) {
            try await ArticleContentLoader.loadDocument($0, cacheService: cacheService ?? CacheService())
        })
    }

    private var showsShadow: Bool { versions.version == .shadow }
    /// Audio and ratings belong to the published version.
    private var fullContent: String? { showsShadow ? nil : reader.content }

    private var playbackChrome: PlaybackChrome? {
        PlaybackChrome.forArticle(
            onScreenURL: summary.url,
            onScreenTitle: summary.title,
            playingURL: ttsService.currentArticleUrl,
            playingTitle: ttsService.currentArticleTitle,
            state: ttsService.state,
            canStartOnScreenArticle: fullContent != nil
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.sectionSpacing) {
                if let title = versions.title { Text(title).textStyle(.small) }
                if showsShadow { shadowVersion } else { publishedVersion }
            }
            .padding(.horizontal, DesignTokens.pagePadding)
            .padding(.top, DesignTokens.pageTop)
            .padding(.bottom, 24)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .id(versions.version) // Each version starts at the top.
        .readableHeader()
        .background(Color.surface)
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                if let error = ttsService.errorMessage {
                    TTSErrorBanner(
                        message: error,
                        onDismiss: { ttsService.errorMessage = nil }
                    )
                }
                if let chrome = playbackChrome {
                    ActivePlaybackBar(
                        tts: ttsService,
                        chrome: chrome,
                        onToggle: {
                            ttsService.togglePauseResume()
                        },
                        onSecondary: { if let content = fullContent { ttsService.toggle(summary, content: content) } }
                    )
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .sheet(isPresented: $showInfo) { infoSheet }
        .task {
            loadTask = Task { await reader.load() }
            await loadTask?.value
        }
        .onChange(of: versions.version) { Task { await versions.load() } }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var publishedVersion: some View {
        switch reader.phase {
        case .loading:
            DelayedProgress(text: "Loading…")
        case .shown:
            if let brief = reader.brief { InsightBriefView(brief: brief, title: summary.title) }
        case .unreadable:
            Text(verbatim: summary.title).briefHeadline()
            MessageView(title: "Unable to parse this brief")
        case .failed(let message):
            Text(verbatim: summary.title).briefHeadline()
            MessageView(title: "Unable to load summary", message: message) {
                loadTask?.cancel()
                loadTask = Task { await reader.load() }
            }
        }

        if reader.phase != .loading {
            if let feedback, let context = reader.feedbackContext {
                PilotFeedbackView(model: feedback, context: context)
            }
            if PilotBuild.allowsLegacyServices, fullContent != nil {
                FeedbackWidget(summaryUrl: summary.url, promptVersion: summary.promptVersion)
            }
        }
    }

    @ViewBuilder
    private var shadowVersion: some View {
        switch versions.phase {
        case .idle, .loading:
            DelayedProgress(text: "Loading…")
        case .loaded(let comparison):
            if let brief = versions.shadowBrief {
                InsightBriefView(brief: brief, title: summary.title)
            } else {
                MessageView(title: comparison.shadow == nil ? "No shadow version for this day" : "Unable to parse this brief")
            }
        case .failed:
            MessageView(title: "Unable to load the shadow version", message: "Check your connection.") {
                Task { await versions.load() }
            }
        }
    }

    private var judgeNotes: some View {
        Section("Judge") {
            if let comparison = versions.comparison {
                let notes = [BriefComparison.Version.published, .shadow].filter { comparison.verdict(for: $0) != nil }
                if notes.isEmpty { Text("No notes for this day") }
                ForEach(notes, id: \.self) { version in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(comparison.title(for: version)).textStyle(.small)
                        Text(verbatim: comparison.verdict(for: version)?.reasoning ?? "").textStyle(.body)
                    }
                }
            } else if versions.phase == .failed {
                Text("Couldn’t load the judge’s notes")
            } else {
                ProgressView()
            }
        }
    }

    private var infoSheet: some View {
        NavigationStack {
            List {
                Section {
                    Text(verbatim: summary.title)
                    if let site = summary.originalHost { LabeledContent("Source", value: site) }
                    LabeledContent("Date", value: summary.date)
                    LabeledContent("Summarized by", value: summary.modelDisplayName)
                    LabeledContent("Format", value: "Insight Brief")
                    if let selectedBy = summary.selectedBy {
                        LabeledContent("Selected by", value: selectedBy)
                    }
                    if let score = summary.evalScore {
                        LabeledContent("Score", value: String(format: "%.1f/5", max(score * 5, 1.0)))
                    }
                }

                if let originalUrl = summary.originalUrl, let url = URL(string: originalUrl) {
                    Section {
                        Button {
                            openURL(url)
                        } label: {
                            Label("Open original", systemImage: "arrow.up.right")
                        }
                    }
                }
                if isAdmin { judgeNotes }
            }
            .task { if isAdmin { await versions.load() } }
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showInfo = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Text(verbatim: BriefList.detail(summary))
                .textStyle(.small)
                .lineLimit(1)
                .truncationMode(.head)
                .frame(idealWidth: 1000, maxWidth: .infinity) // Fills the header, so the text keeps one middle.
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            ListenButton(summary: summary, content: fullContent)
            Menu {
                Button("Info", systemImage: "info.circle") { showInfo = true }
                if let url = summary.originalUrl.flatMap(URL.init(string:)) {
                    ShareLink(item: url) { Label("Share original", systemImage: "square.and.arrow.up") }
                    Button("Open original", systemImage: "arrow.up.right") { openURL(url) }
                }
                if isAdmin {
                    Picker("Version", selection: Binding(get: { versions.version }, set: { versions.show($0) })) {
                        Text("Published version").tag(BriefComparison.Version.published)
                        Text("Shadow version").tag(BriefComparison.Version.shadow)
                    }
                    .pickerStyle(.inline)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .barButtonArea()
            }
            .accessibilityLabel("More")
        }
    }
}

#Preview {
    NavigationStack {
        DetailView(summary: .preview)
    }
    .environmentObject(TTSService())
}
