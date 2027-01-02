import SwiftUI
import FirebaseCore
import FirebaseAuth

@main
struct EngPulseApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var appState: AppState
    @StateObject private var ttsService: TTSService
    @Environment(\.scenePhase) private var scenePhase
    private let isTesting = ProcessInfo.processInfo.environment["ENGPULSE_TESTING"] == "1"

    init() {
        // Shared with the CarPlay scene so both surfaces drive the same
        // article list and audio playback
        let services = AppServices.shared
        _appState = StateObject(wrappedValue: services.appState)
        _ttsService = StateObject(wrappedValue: services.ttsService)
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if isTesting {
                    Color.clear
                } else if PilotBuild.allowsLegacyServices {
                    ContentView()
                } else {
                    PilotEntryView()
                }
            }
                .environmentObject(appState)
                .environmentObject(ttsService)
                .task {
                    if !isTesting { await setupNotifications() }
                }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                UNUserNotificationCenter.current().setBadgeCount(0)
            } else if newPhase == .background, !PilotBuild.allowsLegacyServices {
                // A fresh process restores the feed, not the last article shown.
                UIApplication.shared.ignoreSnapshotOnNextApplicationLaunch()
            }
        }
    }

    private func setupNotifications() async {
        guard PilotBuild.allowsLegacyServices else { return }
        let granted = await NotificationService.shared.requestAuthorization()
        print("Notification permission: \(granted ? "granted" : "denied")")
        if granted {
            NotificationService.shared.subscribeToTopic("daily_briefings")
        }
    }
}

// MARK: - App Delegate for Push Notifications
class AppDelegate: NSObject, UIApplicationDelegate {

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        guard ProcessInfo.processInfo.environment["ENGPULSE_TESTING"] != "1" else { return true }
        if PilotBuild.isEnabled || PilotBuild.allowsLegacyServices {
            UNUserNotificationCenter.current().delegate = NotificationService.shared
        }
        guard PilotBuild.allowsLegacyServices else { return true }
        FirebaseApp.configure()

        // Sign in anonymously (fire-and-forget, retries on next launch if fails)
        if Auth.auth().currentUser == nil {
            Auth.auth().signInAnonymously { _, error in
                if let error {
                    print("Anonymous auth failed: \(error.localizedDescription)")
                }
            }
        }

        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        Task { @MainActor in
            if PilotBuild.isEnabled {
                await AppServices.shared.pilotAccountModel?.push?.received(deviceToken)
            } else {
                NotificationService.shared.didRegisterForRemoteNotifications(deviceToken: deviceToken)
            }
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        if PilotBuild.isEnabled {
            AppServices.shared.pilotAccountModel?.push?.registrationFailed()
        } else if PilotBuild.allowsLegacyServices {
            print("Failed to register for remote notifications")
        }
    }

    nonisolated func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        guard PilotBuild.allowsLegacyServices else { return .noData }
        let articleUrl = userInfo["article_url"] as? String
        await MainActor.run {
            if let url = articleUrl {
                NotificationCenter.default.post(
                    name: .didReceiveArticleNotification,
                    object: nil,
                    userInfo: ["url": url]
                )
            }
        }
        return .newData
    }
}

// MARK: - App State
@MainActor
class AppState: ObservableObject {
    @Published var summaries: [Summary] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var isOffline = false
    /// The list on screen is older because the last refresh failed for a reason other than the connection.
    @Published private(set) var didRefreshFail = false
    @Published private var readDates: Set<String> = []

    private let apiService = APIService()
    let cacheService: CacheService
    let pilotFeedback: PilotFeedbackModel?
    let isAdmin: Bool
    private var activeLoad: Task<Void, Never>?
    private(set) var download: Task<Void, Never>?
    private let audioLoader: BriefAudioLoader
    /// Audio files saved ahead since the start, so Settings can follow the size.
    @Published private(set) var savedAudio = 0
    private let pilotReader: PilotFeedReader?
    private let readStore: PilotReadStore?
    private let scope: String?
    private var isActive = true
    private var didLoadPilotCache = false

    init(cacheService: CacheService = CacheService(), pilotReader: PilotFeedReader? = nil,
         pilotFeedback: PilotFeedbackModel? = nil, readStore: PilotReadStore? = nil, scope: String? = nil, isAdmin: Bool = false,
         audioLoader: BriefAudioLoader = BriefAudioLoader()) {
        self.cacheService = cacheService
        self.pilotReader = pilotReader
        self.pilotFeedback = pilotFeedback
        self.readStore = readStore
        self.scope = scope
        self.isAdmin = isAdmin
        self.audioLoader = audioLoader
        readDates = readStore?.load() ?? []
        isLoading = pilotReader != nil
    }

    /// Coalesces concurrent callers (phone UI and the CarPlay scene can both
    /// trigger a load at launch) into a single fetch.
    func loadSummaries(feedID: UUID? = nil) async {
        guard isActive, pilotReader != nil || PilotBuild.allowsLegacyServices else { return }
        if let activeLoad {
            await activeLoad.value
            return
        }
        let task = Task { await performLoadSummaries(feedID) }
        activeLoad = task
        await task.value
        activeLoad = nil
    }

    private func performLoadSummaries(_ feedID: UUID?) async {
        if let pilotReader { await performPilotLoad(pilotReader, feedID); return }
        errorMessage = nil
        isOffline = false

        // Always show cached data immediately — never wait for network
        if summaries.isEmpty,
           let cached = try? await cacheService.getCachedSummaries(), !cached.isEmpty {
            summaries = cached.filter(\.isInsightBrief)
        }

        // Refresh in background — never set isLoading if we already have data
        if summaries.isEmpty { isLoading = true }

        do {
            let fresh = try await apiService.fetchSummaries().filter(\.isInsightBrief)
            summaries = fresh
            try? await cacheService.cacheSummaries(fresh)
            isOffline = false
            prefetchArticles(Array(fresh.prefix(5)))
        } catch {
            if summaries.isEmpty {
                errorMessage = error.localizedDescription
            } else {
                isOffline = true
            }
        }

        isLoading = false
    }

    func loadCachedSummaries() async {
        guard let reader = pilotReader, isActive, !didLoadPilotCache else { return }
        didLoadPilotCache = true
        if let cached = try? await reader.cachedSummaries(), isActive, !Task.isCancelled {
            summaries = cached.map(pilotSummary)
        }
        if isActive { isLoading = summaries.isEmpty }
    }

    private func performPilotLoad(_ reader: PilotFeedReader, _ feedID: UUID?) async {
        errorMessage = nil
        await loadCachedSummaries()
        guard isActive else { return }
        isLoading = summaries.isEmpty
        defer { isLoading = false }
        do {
            let result = try await reader.summaries(feedID: feedID)
            guard isActive, !Task.isCancelled else { return }
            summaries = result.items.map(pilotSummary)
            isOffline = result.offline
            didRefreshFail = false
            downloadNewest(reader, cleansUp: !result.offline)
        } catch {
            guard isActive, !Task.isCancelled else { return }
            isOffline = false
            // Without access nothing stays on screen; any other failure keeps the list.
            if !reader.isActive || PilotFeedReader.losesAccess(error) { summaries = [] }
            didRefreshFail = !summaries.isEmpty
            if summaries.isEmpty { errorMessage = error.localizedDescription }
        }
    }

    private func pilotSummary(_ row: PilotBriefSummary) -> Summary {
        Summary(date: row.date, url: "eng-pulse://\(scope ?? "")/engineering/\(row.date)",
            title: row.title, summarySnippet: row.snippet, originalUrl: row.articleURL,
            model: row.model, evalScore: row.evalScore, format: "insight-brief-v3", audio: row.audio)
    }

    func invalidate() {
        isActive = false
        activeLoad?.cancel()
        activeLoad = nil
        download?.cancel()
        download = nil
        summaries = []
        isLoading = false
        isOffline = false
        didRefreshFail = false
        readDates = []
        errorMessage = nil
    }

    /// The text of a brief that can be shown at once.
    func savedContent(for summary: Summary) -> PilotBriefContent? { pilotReader?.opened(date: summary.date) }

    func isRead(_ summary: Summary) -> Bool { readDates.contains(summary.date) }

    /// Briefs shown with an unread dot. None in a build that keeps no read marks, because a dot would never go away.
    var unreadDates: Set<String> { readStore == nil ? [] : BriefList.unreadDates(in: summaries, isRead: isRead) }

    func markRead(_ summary: Summary) {
        guard isActive, let readStore, readDates.insert(summary.date).inserted else { return }
        try? readStore.save(readDates)
    }

    var hasReadMarks: Bool { !readDates.isEmpty }

    /// For testing the dots.
    func markAllUnread() {
        guard isActive, let readStore else { return }
        readDates = []
        try? readStore.save(readDates)
    }

    func refreshSummaries(feedID: UUID? = nil) async {
        await loadSummaries(feedID: feedID)
    }

    func clearCache() async {
        download?.cancel()
        try? await pilotReader?.clearCache()
        await cacheService.clearAll()
    }

    func formattedCacheSize() async -> String {
        if let pilotReader {
            let bytes = await pilotReader.store.cacheSize()
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
        return await cacheService.formattedCacheSize()
    }

    /// Downloads or removes audio after another number was chosen.
    func offlineAudioChanged() {
        if let pilotReader, isActive { downloadNewest(pilotReader, cleansUp: true) }
    }

    /// Gets a month of briefs ready to open, then the chosen audio, one at a time. Skips a broken one. Stops without a connection; the next refresh goes on.
    private func downloadNewest(_ reader: PilotFeedReader, cleansUp: Bool) {
        download?.cancel()
        download = Task(priority: .utility) { [dates = summaries.prefix(30).map(\.date)] in
            for date in dates where reader.opened(date: date) == nil {
                guard !Task.isCancelled, reader.isActive else { return }
                do { _ = try await reader.document(date: date) } catch { if pilotAllowsOffline(error) { return } }
            }
            await downloadAudio(reader, cleansUp: cleansUp)
        }
    }

    private func downloadAudio(_ reader: PilotFeedReader, cleansUp: Bool) async {
        let choice = OfflineAudio.current
        let wanted = summaries.prefix(choice.rawValue).compactMap(\.audio)
        for audio in wanted {
            guard !Task.isCancelled, reader.isActive else { return }
            if await cacheService.audioURL(for: audio) != nil { continue }
            do {
                let data = try await audioLoader.data(for: audio, ahead: true)
                guard !Task.isCancelled, reader.isActive else { return }
                _ = try await cacheService.saveAudio(data, for: audio)
                savedAudio += 1
            } catch is URLError { break } catch {}
        }
        guard cleansUp, !Task.isCancelled, reader.isActive else { return }
        await cacheService.cleanupOldAudio(keeping: wanted, count: choice.kept)
    }

    private func prefetchArticles(_ articles: [Summary]) {
        for article in articles {
            Task.detached(priority: .utility) { [cacheService] in
                // Loader is cache-first and validates HTTP status, so prefetch
                // can never poison the cache with an error page
                _ = try? await ArticleContentLoader.load(article, cacheService: cacheService)
            }
        }
    }
}
