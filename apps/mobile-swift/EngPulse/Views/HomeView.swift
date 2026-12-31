import SwiftUI

// MARK: - HomeViewContent
struct HomeViewContent: View {
    @EnvironmentObject var summariesStore: AppState
    @EnvironmentObject private var ttsService: TTSService
    @State private var query = ""
    @State private var isSearching = false
    @FocusState private var isFieldFocused: Bool
    @State private var now = Date()
    @Binding var navigationPath: NavigationPath

    var body: some View {
        Group {
            if !summariesStore.summaries.isEmpty {
                briefList
            } else if summariesStore.isLoading {
                DelayedProgress(text: "Loading…")
            } else if let error = summariesStore.errorMessage {
                ErrorView(message: error) {
                    Task { await summariesStore.refreshSummaries() }
                }
            } else {
                EmptyStateView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: Summary.self) { summary in
            DetailView(
                summary: summary,
                allSummaries: summariesStore.summaries,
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
        // Midnight, a new time zone, or the first opening after either.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            now = Date()
        }
    }

    private var briefList: some View {
        let hasQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let items = BriefListItem.items(for: BriefListItem.matching(query, in: summariesStore.summaries),
                                        searching: hasQuery, now: now)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let status {
                    Text(status)
                        .font(.subheadline)
                        .foregroundStyle(Color.onSurfaceVariant)
                        .padding(.bottom, 16)
                }
                if items.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
                ForEach(items) { item in
                    BriefListItemView(item: item, isRead: item.summary.map(summariesStore.isRead) ?? false)
                }
            }
            .padding(.horizontal, DesignTokens.pagePadding)
            .padding(.top, 16)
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
            .background(Color.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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
        navigationPath.append(summary)
    }
}

// MARK: - List items
private struct BriefListItemView: View {
    let item: BriefListItem
    let isRead: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        switch item {
        case .large(let summary, let label):
            link(summary, date: label) {
                VStack(alignment: .leading, spacing: 6) {
                    dim(label)
                    title(summary, .system(.title2, design: .serif, weight: .semibold))
                }
                .padding(.bottom, 24)
            }
        case .month(let name, _):
            dim(name)
                .padding(.top, 16)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
        case .row(let summary, let day, let spokenDate):
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
            link(summary, date: spokenDate) {
                layout {
                    dim(day)
                        .monospacedDigit()
                        .frame(minWidth: 30, alignment: .leading)
                    title(summary, .system(.body, design: .serif))
                }
                .padding(.vertical, 11)
                .frame(minHeight: 44)
            }
        }
    }

    private func dim(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.subheadline)
            .foregroundStyle(Color.onSurfaceVariant)
    }

    private func title(_ summary: Summary, _ font: Font) -> some View {
        Text(verbatim: summary.title)
            .font(font)
            .foregroundStyle(isRead ? Color.onSurfaceVariant : Color.onSurface)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func link(_ summary: Summary, date: String, @ViewBuilder label: () -> some View) -> some View {
        NavigationLink(value: summary) {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(date), \(summary.title)"))
        .accessibilityValue(isRead ? "Read" : "")
    }
}

// MARK: - Error View
struct ErrorView: View {
    let message: String
    let retryAction: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 48))
                .foregroundColor(.orange)
                .accessibilityHidden(true)

            Text("Something went wrong")
                .font(.headline)

            Text(message)
                .font(.subheadline)
                .foregroundColor(.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            Button("Try Again", action: retryAction)
                .buttonStyle(.borderedProminent)
                .accessibilityHint("Attempts to reload the summaries")
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Empty State View
struct EmptyStateView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "newspaper")
                .font(.system(size: 48))
                .foregroundColor(.onSurfaceVariant)
                .accessibilityHidden(true)

            Text("No summaries yet")
                .font(.headline)

            Text("Check back later for the latest engineering insights.")
                .font(.subheadline)
                .foregroundColor(.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("No summaries yet. Check back later for the latest engineering insights.")
    }
}

#Preview {
    NavigationStack {
        HomeViewContent(navigationPath: .constant(NavigationPath()))
    }
    .environmentObject(AppState())
    .environmentObject(TTSService())
}
