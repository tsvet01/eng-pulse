import SwiftUI

// MARK: - HomeViewContent
struct HomeViewContent: View {
    @EnvironmentObject var summariesStore: AppState
    @EnvironmentObject private var ttsService: TTSService
    @State private var query = ""
    @State private var isSearching = false
    @FocusState private var isFieldFocused: Bool
    @Binding var navigationPath: NavigationPath

    var body: some View {
        Group {
            if !summariesStore.summaries.isEmpty {
                briefList
            } else if summariesStore.isLoading {
                DelayedProgress(text: "Loading…")
            } else if let error = summariesStore.errorMessage {
                MessageView(title: "Something went wrong", message: error) {
                    Task { await summariesStore.refreshSummaries() }
                }
            } else {
                MessageView(title: "No summaries yet", message: "Check back later for the latest engineering insights.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: Summary.self) { summary in
            DetailView(
                summary: summary,
                saved: summariesStore.savedContent(for: summary),
                cacheService: summariesStore.cacheService,
                feedback: summariesStore.pilotFeedback,
                onShown: { summariesStore.markRead(summary) }
            )
        }
        .navigationDestination(for: String.self) { value in
            if value == "settings" {
                SettingsView()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !summariesStore.summaries.isEmpty {
                    Button {
                        isSearching.toggle()
                        query = ""
                    } label: {
                        Image(systemName: isSearching ? "xmark" : "magnifyingglass")
                            .foregroundStyle(Color.onSurfaceVariant)
                            .barButtonArea()
                    }
                    .accessibilityLabel(isSearching ? "Close search" : "Search")
                }
                NavigationLink(value: "settings") {
                    Image(systemName: "gearshape")
                        .foregroundStyle(Color.onSurfaceVariant)
                        .barButtonArea()
                }
                .accessibilityLabel("Settings")
            }
        }
        .safeAreaInset(edge: .top) {
            if isSearching, !summariesStore.summaries.isEmpty { searchField }
        }
        // Otherwise the keyboard comes back over the list after reading a brief.
        .onChange(of: navigationPath.count) {
            isFieldFocused = false
            if query.isEmpty { isSearching = false }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                if let error = ttsService.errorMessage {
                    TTSErrorBanner(message: error, onDismiss: { ttsService.errorMessage = nil })
                }
                if let chrome = libraryChrome {
                    ActivePlaybackBar(
                        tts: ttsService,
                        chrome: chrome,
                        onToggle: { ttsService.togglePauseResume() },
                        onSecondary: openNowPlaying
                    )
                }
            }
        }
    }

    private var briefList: some View {
        let briefs = BriefList.matching(query, in: summariesStore.summaries)
        let unread = summariesStore.unreadDates
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let status {
                    Text(status)
                        .textStyle(.small)
                        .padding(.bottom, 16)
                }
                if briefs.isEmpty {
                    MessageView(title: "No results", message: "Nothing matches “\(query)”.")
                }
                ForEach(briefs) { brief in
                    BriefRow(summary: brief, isUnread: unread.contains(brief.date)) {
                        if navigationPath.isEmpty { $navigationPath.open(brief) } // A double tap opens it once.
                    }
                }
            }
            .padding(.horizontal, DesignTokens.pagePadding)
            .padding(.top, DesignTokens.pageTop - (status == nil && !briefs.isEmpty ? BriefRow.padding : 0))
            .padding(.bottom, 24)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.surface)
        .refreshable { await summariesStore.refreshSummaries() }
    }

    private var searchField: some View {
        TextField("Search", text: $query)
            .focused($isFieldFocused)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .onAppear { isFieldFocused = query.isEmpty }
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: DesignTokens.cornerRadius))
            .frame(maxWidth: 720 - 2 * DesignTokens.pagePadding)
            .padding(.horizontal, DesignTokens.pagePadding)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(Color.surface)
    }

    private var status: String? {
        if summariesStore.isOffline { return "Offline · Showing saved articles" }
        return summariesStore.didRefreshFail ? "Couldn’t refresh" : nil
    }

    private var playingSummary: Summary? {
        guard let url = ttsService.currentArticleUrl else { return nil }
        return summariesStore.summaries.first { $0.url == url }
    }

    private var libraryChrome: PlaybackChrome? {
        PlaybackChrome.forLibrary(
            playingURL: ttsService.currentArticleUrl,
            playingTitle: ttsService.currentArticleTitle,
            state: ttsService.state,
            canOpenArticle: playingSummary != nil,
            canRetry: ttsService.canRetry
        )
    }

    private func openNowPlaying() {
        guard let summary = playingSummary else { return }
        $navigationPath.open(summary)
    }
}

// MARK: - Row
struct BriefRow: View {
    static let padding: CGFloat = 12
    let summary: Summary
    let isUnread: Bool
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    /// Two lines keep the rows even. Larger text fits fewer words on a line, so it gets more lines.
    private var titleLines: Int? {
        if textSize.isAccessibilitySize { return nil }
        return textSize > .xLarge ? 3 : 2
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: summary.title)
                    .textStyle(.body)
                    .lineLimit(titleLines)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .overlay(alignment: .topLeading) { if isUnread { unreadDot } }
                Text(verbatim: BriefList.detail(summary))
                    .textStyle(.small)
            }
            .padding(.vertical, Self.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isUnread ? "Unread" : "")
    }

    /// Sits in the page margin beside the first line, so titles stay lined up. The hidden letter gives the line's height.
    private var unreadDot: some View {
        Text(verbatim: "X")
            .textStyle(.body)
            .hidden()
            .frame(width: 8)
            .overlay { Circle().fill(.blue).frame(width: 8, height: 8) }
            .offset(x: -16)
            .accessibilityHidden(true)
    }
}

extension Binding where Value == NavigationPath {
    /// Shows a brief at once. The standard slide takes half a second, much longer than getting the text.
    func open(_ summary: Summary) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { wrappedValue.append(summary) }
    }
}

#Preview {
    NavigationStack {
        HomeViewContent(navigationPath: .constant(NavigationPath()))
    }
    .environmentObject(AppState())
    .environmentObject(TTSService())
}
