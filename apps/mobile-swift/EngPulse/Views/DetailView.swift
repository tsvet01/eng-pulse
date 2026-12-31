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
                .font(.headline)
                .foregroundStyle(Color.onSurface)
                .padding(.bottom, 4)
            feedbackRow(label: "Article Pick", current: selectionFeedback) { type in rate(aspect: "selection", type: type) }
            feedbackRow(label: "Summary Quality", current: summaryFeedback) { type in rate(aspect: "summary", type: type) }
        }
        .padding(DesignTokens.cardPadding)
        .background(Color.container)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.cardRadius))
    }

    @ViewBuilder
    private func feedbackRow(label: String, current: String, onRate: @escaping (String) -> Void) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout())
        layout {
            Text(label)
                .font(.subheadline)
                .fontWeight(.medium)
                .foregroundColor(.onSurface)
            if !dynamicTypeSize.isAccessibilitySize { Spacer() }
            HStack(spacing: 12) {
                Button { onRate("up") } label: {
                    Image(systemName: current == "up" ? "hand.thumbsup.fill" : "hand.thumbsup")
                        .font(.title3)
                        .foregroundColor(current == "up" ? .accentColor : .onSurfaceVariant)
                        .frame(minWidth: 44, minHeight: 44)
                        .background(current == "up" ? Color.accentColor.opacity(0.1) : Color.clear, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Helpful \(label)")
                .accessibilityAddTraits(current == "up" ? [.isSelected] : [])
                Button { onRate("down") } label: {
                    Image(systemName: current == "down" ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                        .font(.title3)
                        .foregroundColor(current == "down" ? .accentColor : .onSurfaceVariant)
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
    let allSummaries: [Summary]
    let cacheService: CacheService?
    let feedback: PilotFeedbackModel?

    @EnvironmentObject private var ttsService: TTSService
    @Environment(\.openURL) private var openURL
    @StateObject private var reader: ReaderModel
    @State private var showInfo = false
    @State private var loadTask: Task<Void, Never>?

    init(summary: Summary, allSummaries: [Summary] = [], cacheService: CacheService? = nil, feedback: PilotFeedbackModel? = nil,
         onShown: @escaping () -> Void = {}) {
        self.summary = summary
        self.allSummaries = allSummaries
        self.cacheService = cacheService
        self.feedback = feedback
        _reader = StateObject(wrappedValue: ReaderModel(summary: summary, onShown: onShown) {
            try await ArticleContentLoader.loadDocument($0, cacheService: cacheService ?? CacheService())
        })
    }

    private var fullContent: String? { reader.content }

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
                switch reader.phase {
                case .loading:
                    DelayedProgress(text: "Loading…")
                case .shown:
                    if let brief = reader.brief { InsightBriefView(brief: brief, title: summary.title) }
                case .unreadable:
                    Text(verbatim: summary.title).briefHeadline()
                    unreadableSection
                case .failed(let message):
                    Text(verbatim: summary.title).briefHeadline()
                    errorSection(message)
                }

                if reader.phase != .loading {
                    ReaderEnd(summary: summary, older: summary.olderBrief(in: allSummaries)) {
                        if let feedback, let context = reader.feedbackContext {
                            PilotFeedbackView(model: feedback, context: context)
                        }
                        if PilotBuild.allowsLegacyServices, fullContent != nil {
                            FeedbackWidget(summaryUrl: summary.url, promptVersion: summary.promptVersion)
                        }
                    }
                }
            }
            .padding(.horizontal, DesignTokens.pagePadding)
            .padding(.top, 16)
            .padding(.bottom, 24)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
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
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
        }
    }

    // MARK: - Sections

    private var unreadableSection: some View {
        Label("Unable to parse this brief", systemImage: "doc.text.magnifyingglass")
            .font(.subheadline)
            .foregroundStyle(Color.onSurfaceVariant)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
    }

    private var infoSheet: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Source", value: summary.source)
                    LabeledContent("Date", value: summary.date)
                    LabeledContent("Summarized by", value: summary.modelDisplayName)
                    LabeledContent("Format", value: "Insight Brief")
                    if let selectedBy = summary.selectedBy {
                        LabeledContent("Selected by", value: selectedBy)
                    }
                    if let score = summary.evalScore {
                        let displayScore = max(score * 5, 1.0)
                        Label(
                            String(format: "%.1f/5", displayScore),
                            systemImage: "star.fill"
                        )
                        .font(.caption)
                        .foregroundColor(.onSurfaceVariant)
                    }
                }

                if let originalUrl = summary.originalUrl, let url = URL(string: originalUrl) {
                    Section {
                        Button {
                            openURL(url)
                        } label: {
                            Label("See Original", systemImage: "arrow.up.right.square")
                        }
                    }
                }
            }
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

    private func errorSection(_ error: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundColor(.orange)
                .accessibilityHidden(true)
            Text("Unable to load summary")
                .font(.subheadline)
                .fontWeight(.medium)
            Text(error)
                .font(.caption)
                .foregroundColor(.onSurfaceVariant)
                .multilineTextAlignment(.center)
            Button {
                loadTask?.cancel()
                loadTask = Task { await reader.load() }
            } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Text("\(summary.source) · \(summary.displayDate.formatted(.dateTime.day().month(.abbreviated)))")
                .font(.footnote)
                .foregroundStyle(Color.onSurfaceVariant)
                .lineLimit(1)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            ListenButton(summary: summary, content: fullContent)
            Menu {
                Button("Info", systemImage: "info.circle") { showInfo = true }
                if let url = summary.originalUrl.flatMap(URL.init(string:)) {
                    ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                    Button("Open original", systemImage: "arrow.up.right") { openURL(url) }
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
        DetailView(summary: .preview, allSummaries: Summary.previewList)
    }
    .environmentObject(TTSService())
}
