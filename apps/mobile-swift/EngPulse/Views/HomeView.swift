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
                        .font(.subheadline)
                        .foregroundStyle(Color.onSurfaceVariant)
                        .padding(.bottom, 16)
                }
                if briefs.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
                ForEach(briefs) { brief in
                    BriefRow(summary: brief, isUnread: unread.contains(brief.date))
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

// MARK: - Row
private struct BriefRow: View {
    let summary: Summary
    let isUnread: Bool

    var body: some View {
        NavigationLink(value: summary) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: summary.title)
                    .font(.system(.title3, design: .serif))
                    .foregroundStyle(Color.onSurface)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .overlay(alignment: .topLeading) { if isUnread { unreadDot } }
                Text(verbatim: BriefList.detail(summary))
                    .font(.footnote)
                    .foregroundStyle(Color.onSurfaceVariant)
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isUnread ? "Unread" : "")
    }

    /// Sits in the page margin beside the first line, so titles stay lined up. The hidden letter gives the line's height.
    private var unreadDot: some View {
        Text(verbatim: "X")
            .font(.system(.title3, design: .serif))
            .hidden()
            .frame(width: 8)
            .overlay { Circle().fill(.blue).frame(width: 8, height: 8) }
            .offset(x: -16)
            .accessibilityHidden(true)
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
