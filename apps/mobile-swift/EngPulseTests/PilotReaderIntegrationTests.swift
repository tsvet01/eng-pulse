import XCTest
import Combine
import SwiftUI
@testable import EngPulse

final class PilotReaderIntegrationTests: XCTestCase {
    private var auth: PilotAuthClient!

    @MainActor
    func testFeedbackIsBoundToReaderLifetimeAndSurvivesMediaCacheClear() async throws {
        let root = try root()
        let context = try await context(root: root)
        let feedback = try XCTUnwrap(context.appState.pilotFeedback)
        let identity = PilotContentIdentity(articleID: UUID(), briefID: UUID())
        let shown = PilotFeedbackContext(date: "2026-10-18", identity: identity)
        try feedback.set(value: 1, aspect: .selection, context: shown)
        await context.appState.clearCache()
        let saved = try PilotFeedbackStore(root: root.appendingPathComponent("feedback-state"),
            identity: context.session.identity.id, user: context.user.id).load(target: PilotFeedbackTarget(identity: identity, aspect: .selection))
        XCTAssertEqual(saved?.pending?.value, 1, "Clear cache must preserve durable unsent feedback")
        context.invalidate()
        XCTAssertFalse(feedback.isActive)
        XCTAssertTrue(feedback.records.isEmpty)
        XCTAssertThrowsError(try feedback.set(value: -1, aspect: .selection, context: shown))
    }

    @MainActor
    func testDisplayedPayloadKeepsItsTargetAcrossPrefetchCacheClearAndReplacement() async throws {
        let context = try await context(root: root())
        let oldID = PilotContentIdentity(articleID: UUID(), briefID: UUID())
        let newID = PilotContentIdentity(articleID: oldID.articleID, briefID: UUID())
        let summary = Summary(date: "2026-10-18", url: "pilot-scoped", title: "Pilot")
        try await context.reader.store.save(PilotBriefContent(content: "old exact summary", identity: oldID), date: summary.date)
        try await context.appState.cacheService.cacheContent("unrelated generic content", for: summary.url)
        // Playback/prefetch and a visible reader use the same scoped provider.
        let prefetched = try await ArticleContentLoader.load(summary, cacheService: context.appState.cacheService)
        let displayed = try await ArticleContentLoader.loadDocument(summary, cacheService: context.appState.cacheService)
        XCTAssertEqual(prefetched, "old exact summary")
        XCTAssertEqual(displayed.identity, oldID)
        let oldView = PilotFeedbackView(model: context.feedback, context: displayed.feedbackContext(date: summary.date))
        await context.appState.clearCache()
        try await context.reader.store.save(PilotBriefContent(content: "new exact summary", identity: newID), date: summary.date)
        let replacement = try await ArticleContentLoader.loadDocument(summary, cacheService: context.appState.cacheService)
        XCTAssertEqual(replacement.content, "new exact summary")
        XCTAssertEqual(replacement.identity, newID)
        try context.feedback.set(value: 1, aspect: .brief, context: oldView.context)
        XCTAssertEqual(context.feedback.record(for: oldView.context).displayed(.brief), 1)
        XCTAssertNil(context.feedback.record(for: replacement.feedbackContext(date: summary.date)).displayed(.brief))
        XCTAssertEqual(displayed.content, "old exact summary")
        XCTAssertEqual(oldView.context.identity, oldID)
        context.invalidate()
    }

    @MainActor
    func testOldRawCacheRemainsReadableWhenFeedbackCannotBeVerified() async throws {
        let context = try await context(root: root())
        let summary = Summary(date: "2026-10-18", url: "old-raw", title: "Saved pilot")
        let raw = "{\"deep_dive\":\"old offline content\"}"
        try await context.reader.store.save(raw, date: summary.date)
        let loaded = try await ArticleContentLoader.loadDocument(summary, cacheService: context.appState.cacheService)
        let view = PilotFeedbackView(model: context.feedback, context: loaded.feedbackContext(date: summary.date))
        await context.feedback.refresh(context: view.context)
        XCTAssertEqual(loaded.content, raw)
        XCTAssertNil(loaded.identity)
        XCTAssertNotNil(context.feedback.error(for: view.context))
        XCTAssertThrowsError(try context.feedback.set(value: 1, aspect: .brief, context: view.context))
        let stillReadable = try await ArticleContentLoader.load(summary, cacheService: context.appState.cacheService)
        XCTAssertEqual(stillReadable, raw)
        context.invalidate()
    }

    func testEachRatingWordSavesItsOwnMeaning() {
        XCTAssertEqual(PilotFeedbackAspect.selection.choices.map(\.word), ["Useful", "Not useful"])
        XCTAssertEqual(PilotFeedbackAspect.brief.choices.map(\.word), ["Good", "Poor"])
        for aspect in PilotFeedbackAspect.allCases { XCTAssertEqual(aspect.choices.map(\.value), [1, -1]) }
    }

    @MainActor
    func testRatingsTakeTwoLinesOnTheNarrowestPhoneAndStayStillWhenChosen() async throws {
        let context = try await context(root: root())
        let shown = PilotFeedbackContext(date: "2026-12-30", identity: PilotContentIdentity(articleID: UUID(), briefID: UUID()))
        func size(_ text: DynamicTypeSize) -> CGSize {
            let view = PilotFeedbackView(model: context.feedback, context: shown).dynamicTypeSize(text)
            let width = 375 - 2 * DesignTokens.pagePadding
            return UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 2000))
        }
        let before = size(.large)
        XCTAssertEqual(before.height, 88, accuracy: 1)
        XCTAssertGreaterThan(size(.accessibility5).height, 176, "Large text gets a line for each word")
        try context.feedback.set(value: -1, aspect: .selection, context: shown)
        XCTAssertEqual(context.feedback.record(for: shown).displayed(.selection), -1)
        XCTAssertEqual(size(.large), before, "A chosen word is bold but must not push the others")
        context.invalidate()
    }

    @MainActor
    func testReturningReaderPublishesSavedArticlesBeforeAnyNetworkResponse() async throws {
        let root = try root()
        let identity = UUID()
        let user = UUID()
        let credentials = PilotCredentials(accessToken: "test", refreshToken: "test", expiresAt: 4102444800,
            identity: PilotIdentity(id: identity, email: "pilot@example.com"))
        let receipt = Data("{\"identity\":\"\(identity)\",\"feed\":\"engineering\",\"user\":{\"id\":\"\(user)\",\"email\":\"pilot@example.com\",\"is_admin\":false}}".utf8)
        let config = PilotConfiguration(supabaseURL: URL(string: "https://auth.invalid")!, publishableKey: "public-test",
            apiURL: URL(string: "https://api.invalid/v1")!)
        let auth = PilotAuthClient(configuration: config, transport: OfflineTransport(),
            storage: ReaderTestCredentials(data: try JSONEncoder().encode(credentials)))
        let transport = StartupTransport()
        let api = PilotAPIClient(configuration: config, auth: auth, transport: transport)
        let model = PilotAccountModel(auth: auth, api: api, admissionStorage: ReaderTestCredentials(data: receipt))
        let store = PilotFeedStore(root: root, identity: identity, user: user)
        try await store.save([PilotBriefSummary(date: "2026-10-17", title: "Saved engineering brief",
            articleURL: "https://example.com/article", snippet: "Ready to read", model: nil, evalScore: nil)])
        let services = AppServices(account: model, api: api, cacheRoot: root)
        let ready = expectation(description: "Cached reader is ready without a network response")
        var firstTitles: [String]?
        let observation = services.$pilotReader.compactMap { $0 }.prefix(1).sink { context in
            firstTitles = context.appState.summaries.map(\.title)
            ready.fulfill()
        }
        let restore = Task { await model.restore() }
        await transport.waitForRequest()
        await fulfillment(of: [ready], timeout: 2)
        XCTAssertEqual(firstTitles, ["Saved engineering brief"], "The first visible reader must already contain saved articles")
        let reader = services.pilotReader
        await transport.respond(status: 503)
        await restore.value
        XCTAssertTrue(reader === services.pilotReader, "Background verification must preserve the displayed reader during an outage")
        await model.signOut()
        XCTAssertNil(services.pilotReader)
        XCTAssertTrue(reader?.appState.summaries.isEmpty ?? false)
        withExtendedLifetime(observation) {}
    }

    private func root() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testAccountCacheDirectoriesNeverShareArticlesAudioOrLists() async throws {
        let root = try root()
        let first = CacheService(directory: root.appendingPathComponent("a"))
        let second = CacheService(directory: root.appendingPathComponent("b"))
        let key = UUID().uuidString
        try await first.cacheContent("account-a", for: key)
        let file = BriefAudio.fixture(Data([1, 2, 3]))
        _ = try await first.saveAudio(Data([1, 2, 3]), for: file)
        try await first.cacheSummaries([.preview])
        let content = await second.getCachedContent(for: key)
        let audio = await second.audioURL(for: file)
        let list = try await second.getCachedSummaries()
        XCTAssertNil(content)
        XCTAssertNil(audio)
        XCTAssertEqual(list, [])
        await second.clearAll()
        let preserved = await first.getCachedContent(for: key)
        XCTAssertEqual(preserved, "account-a")
    }

    func testScopedContentProviderOverridesLegacyCacheAndURL() async throws {
        let summary = Summary(date: "2026-10-17", url: UUID().uuidString, title: "Pilot")
        let cache = CacheService(directory: try root()) { item in
            XCTAssertEqual(item.date, "2026-10-17")
            return PilotBriefContent(content: "authenticated payload")
        }
        try await cache.cacheContent("legacy public payload", for: summary.url)
        let content = try await ArticleContentLoader.load(summary, cacheService: cache)
        XCTAssertEqual(content, "authenticated payload")
    }

    func testDeniedScopedProviderCannotFallBackToCachedPublicArticle() async throws {
        let summary = Summary(date: "2026-10-17", url: UUID().uuidString, title: "Pilot")
        let cache = CacheService(directory: try root()) { _ in throw PilotError.accessDenied }
        try await cache.cacheContent("legacy public payload", for: summary.url)
        do {
            _ = try await ArticleContentLoader.load(summary, cacheService: cache)
            XCTFail("Denied pilot content must not use the public cache or network")
        } catch { XCTAssertEqual(error as? PilotError, .accessDenied) }
    }
    @MainActor
    private func context(root: URL, user: UUID = UUID(), transport: PilotTransport = OfflineTransport(),
                         audioLoader: BriefAudioLoader = BriefAudioLoader()) async throws -> PilotReaderContext {
        let identity = PilotIdentity(id: UUID(), email: "pilot@example.com")
        let credentials = PilotCredentials(accessToken: "test", refreshToken: "test", expiresAt: 4102444800, identity: identity)
        let config = PilotConfiguration(supabaseURL: URL(string: "https://auth.invalid")!, publishableKey: "public-test",
            apiURL: URL(string: "https://api.invalid/v1")!)
        let auth = PilotAuthClient(configuration: config, transport: OfflineTransport(),
            storage: ReaderTestCredentials(data: try JSONEncoder().encode(credentials)))
        self.auth = auth
        let session = try await auth.currentSession()
        return PilotReaderContext(api: PilotAPIClient(configuration: config, auth: auth, transport: transport),
            session: try XCTUnwrap(session), user: PilotUser(id: user, email: "pilot@example.com", isAdmin: false), root: root,
            audioLoader: audioLoader)
    }

    @MainActor
    func testPhoneReaderMapsSavedAPIListAndScopesPlaybackIdentity() async throws {
        let root = try root()
        let first = try await context(root: root)
        let second = try await context(root: root)
        let row = PilotBriefSummary(date: "2026-10-17", title: "API brief", articleURL: "https://example.com/article",
            snippet: "Engineering", model: "test-model", evalScore: 0.9)
        try await first.reader.store.save([row])
        try await second.reader.store.save([row])
        await first.appState.loadSummaries()
        await second.appState.loadSummaries()
        let a = try XCTUnwrap(first.appState.summaries.first)
        let b = try XCTUnwrap(second.appState.summaries.first)
        XCTAssertEqual(a.title, row.title)
        XCTAssertEqual(a.originalUrl, row.articleURL)
        XCTAssertTrue(a.isInsightBrief)
        XCTAssertNotEqual(a.url, b.url, "Playback positions must belong to one account")
        XCTAssertTrue(first.appState.isOffline)
        XCTAssertNil(first.appState.errorMessage)
        first.invalidate(); second.invalidate()
    }

    @MainActor
    func testContextInvalidationClearsReaderAndStopsQueuedPlayback() async throws {
        let context = try await context(root: root())
        context.appState.summaries = [.preview]
        context.ttsService.playQueue([.preview])
        XCTAssertEqual(context.ttsService.state, .loading)
        context.invalidate()
        XCTAssertFalse(context.reader.isActive)
        XCTAssertFalse(context.pushPreference.isActive)
        XCTAssertTrue(context.appState.summaries.isEmpty)
        XCTAssertNil(context.ttsService.currentArticleUrl)
        XCTAssertEqual(context.ttsService.state, .stopped)
        XCTAssertTrue(context.ttsService.queue.isEmpty)
        do {
            _ = try await ArticleContentLoader.load(.preview, cacheService: context.appState.cacheService)
            XCTFail("Old screens cannot load content after logout")
        } catch { XCTAssertEqual(error as? PilotError, .sessionChanged) }
        context.ttsService.playQueue([.preview])
        XCTAssertEqual(context.ttsService.state, .stopped, "Stale UI commands cannot restart a signed-out player")
        XCTAssertTrue(context.ttsService.queue.isEmpty)
        context.ttsService.stop()
    }

    @MainActor
    func testSharedServicesOpenReaderOnAdmissionAndCloseItOnLogout() async throws {
        let identity = PilotIdentity(id: UUID(), email: "pilot@example.com")
        let credentials = PilotCredentials(accessToken: "test", refreshToken: "test", expiresAt: 4102444800, identity: identity)
        let config = PilotConfiguration(supabaseURL: URL(string: "https://auth.invalid")!, publishableKey: "public-test",
            apiURL: URL(string: "https://api.invalid/v1")!)
        let auth = PilotAuthClient(configuration: config, transport: OfflineTransport(),
            storage: ReaderTestCredentials(data: try JSONEncoder().encode(credentials)))
        let api = PilotAPIClient(configuration: config, auth: auth, transport: UserTransport())
        let model = PilotAccountModel(auth: auth, api: api)
        let services = AppServices(account: model, api: api, cacheRoot: try root())
        let ready = expectation(description: "Reader preparation completes")
        let observation = services.$pilotReader.compactMap { $0 }.prefix(1).sink { _ in ready.fulfill() }
        XCTAssertNil(services.pilotReader)
        await model.restore()
        await fulfillment(of: [ready], timeout: 2)
        let reader = try XCTUnwrap(services.pilotReader)
        await model.restore()
        XCTAssertTrue(reader === services.pilotReader, "Refreshing the same admission preserves playback")
        reader.appState.summaries = [.preview]
        await model.signOut()
        XCTAssertNil(services.pilotReader)
        XCTAssertFalse(reader.reader.isActive)
        XCTAssertTrue(reader.appState.summaries.isEmpty)
        withExtendedLifetime(observation) {}
    }

    @MainActor
    func testDeletingAnAccountRemovesOnlyItsSavedFiles() async throws {
        let root = try root()
        let identity = PilotIdentity(id: UUID(), email: "pilot@example.com")
        let credentials = PilotCredentials(accessToken: "test", refreshToken: "test", expiresAt: 4102444800, identity: identity)
        let config = PilotConfiguration(supabaseURL: URL(string: "https://auth.invalid")!, publishableKey: "public-test",
            apiURL: URL(string: "https://api.invalid/v1")!)
        let auth = PilotAuthClient(configuration: config, transport: UserTransport(),
            storage: ReaderTestCredentials(data: try JSONEncoder().encode(credentials)))
        let api = PilotAPIClient(configuration: config, auth: auth, transport: UserTransport())
        let model = PilotAccountModel(auth: auth, api: api)
        let services = AppServices(account: model, api: api, cacheRoot: root)
        await model.restore()
        let other = root.appendingPathComponent(UUID().uuidString)
        let mine = [root, root.appendingPathComponent("feedback-state")].map { $0.appendingPathComponent(identity.id.uuidString) }
        for directory in mine + [other] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let readMarks = PilotReadStore(root: mine[1].deletingLastPathComponent(), identity: identity.id,
            user: try XCTUnwrap(UUID(uuidString: "11111111-1111-1111-1111-111111111111")))
        try readMarks.save(["2026-12-30"])
        await services.deleteAccount()
        XCTAssertEqual(model.phase, .signedOut)
        for directory in mine { XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path)) }
        XCTAssertEqual(readMarks.load(), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    // MARK: - Read marks

    private func brief(_ date: String) -> Summary { Summary(date: date, url: date, title: "Title") }

    @MainActor
    func testReadMarksSurviveClearCacheAndARestart() async throws {
        let root = try root()
        let context = try await context(root: root)
        context.appState.markRead(brief("2026-12-30"))
        XCTAssertTrue(context.appState.isRead(brief("2026-12-30")))
        XCTAssertFalse(context.appState.isRead(brief("2026-12-29")))
        await context.appState.clearCache()
        let store = PilotReadStore(root: root.appendingPathComponent("feedback-state"),
            identity: context.session.identity.id, user: context.user.id)
        XCTAssertEqual(store.load(), ["2026-12-30"])
        XCTAssertTrue(AppState(readStore: store).isRead(brief("2026-12-30")), "The first list after a restart is already right")
    }

    @MainActor
    func testMarkAllUnreadBringsTheDotsBackAndSurvivesARestart() async throws {
        let root = try root()
        let context = try await context(root: root, transport: FeedTransport(count: 20))
        await context.appState.loadSummaries()
        let dots = context.appState.unreadDates
        XCTAssertEqual(dots.count, 7)
        XCTAssertFalse(context.appState.hasReadMarks)
        context.appState.summaries.forEach { context.appState.markRead($0) }
        XCTAssertEqual(context.appState.unreadDates, [])
        XCTAssertTrue(context.appState.hasReadMarks)

        context.appState.markAllUnread()
        XCTAssertEqual(context.appState.unreadDates, dots)
        XCTAssertFalse(context.appState.hasReadMarks)
        XCTAssertEqual(PilotReadStore(root: root.appendingPathComponent("feedback-state"),
            identity: context.session.identity.id, user: context.user.id).load(), [])
        context.invalidate()
    }

    @MainActor
    func testReadMarkAfterSignOutIsNotWritten() async throws {
        let root = try root()
        let context = try await context(root: root)
        context.appState.markRead(brief("2026-12-29"))
        context.invalidate()
        context.appState.markRead(brief("2026-12-30"))
        XCTAssertFalse(context.appState.isRead(brief("2026-12-30")))
        XCTAssertEqual(PilotReadStore(root: root.appendingPathComponent("feedback-state"),
            identity: context.session.identity.id, user: context.user.id).load(), ["2026-12-29"])
    }

    @MainActor
    func testLegacyListHasNoReadMarks() {
        let state = AppState()
        state.markRead(brief("2026-12-30"))
        XCTAssertFalse(state.isRead(brief("2026-12-30")))
    }

    /// The real list in a window, optionally with a brief already open.
    @MainActor
    private func show(_ context: PilotReaderContext, path: NavigationPath = NavigationPath()) throws -> UIWindow {
        struct Screen: View {
            @State var path: NavigationPath
            var body: some View { NavigationStack(path: $path) { HomeViewContent(navigationPath: $path) } }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Screen(path: path)
            .environmentObject(context.appState).environmentObject(context.ttsService))
        window.isHidden = false
        addTeardownBlock { @MainActor in window.isHidden = true }
        return window
    }

    @MainActor
    private func wait(_ reason: String, until isDone: () -> Bool) async throws {
        for _ in 0..<60 {
            if isDone() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail(reason)
    }

    /// How many pixels below the top bar are blue like the unread dot, and how many are dark like a title.
    @MainActor
    private func pixels(in window: UIWindow) -> (blue: Int, dark: Int) {
        let (bytes, width) = drawing(of: window)
        var blue = 0, dark = 0
        for i in stride(from: width * 120 * 4, to: bytes.count, by: 4) {
            let (r, g, b) = (bytes[i], bytes[i + 1], bytes[i + 2])
            if b > 200, r < 80 { blue += 1 }
            if max(r, g, b) < 80 { dark += 1 }
        }
        return (blue, dark)
    }

    /// The window's pixels, four bytes each.
    @MainActor
    private func drawing(of window: UIWindow) -> (bytes: [UInt8], width: Int) {
        let size = window.bounds.size
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let width = Int(size.width), height = Int(size.height)
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        context?.interpolationQuality = .none // Smoothing changes the colour of thin letters.
        context?.draw(image.cgImage!, in: CGRect(origin: .zero, size: size))
        return (bytes, width)
    }

    @MainActor
    func testOpeningABriefMarksItRead() async throws {
        let context = try await context(root: root(), transport: ListTransport([(200, Self.goodList)]))
        try await context.reader.store.save(PilotBriefContent(content: #"{"key_idea":"Key.","deep_dive":"Deep."}"#), date: "2026-12-30")
        await context.appState.loadSummaries()
        let summary = try XCTUnwrap(context.appState.summaries.first)
        _ = try show(context, path: NavigationPath([summary]))
        try await wait("An opened brief is read") { context.appState.isRead(summary) }
        context.invalidate()
    }

    @MainActor
    func testTheDotOnScreenGoesOnceABriefIsReadAndTheTitleStaysDark() async throws {
        let context = try await context(root: root(), transport: ListTransport([(200, Self.goodList)]))
        await context.appState.loadSummaries()
        let window = try show(context)
        window.overrideUserInterfaceStyle = .light
        try await wait("An unread brief has a blue dot") { pixels(in: window).blue > 20 }
        XCTAssertGreaterThan(pixels(in: window).dark, 20)
        context.appState.markRead(try XCTUnwrap(context.appState.summaries.first))
        try await wait("The dot goes without scrolling") { pixels(in: window).blue == 0 }
        XCTAssertGreaterThan(pixels(in: window).dark, 20, "A read title is not dimmed")
        context.invalidate()
    }

    @MainActor
    func testReopeningAsksForTheFeedOnce() async throws {
        let credentials = PilotCredentials(accessToken: "test", refreshToken: "test", expiresAt: 4102444800,
            identity: PilotIdentity(id: UUID(), email: "pilot@example.com"))
        let config = PilotConfiguration(supabaseURL: URL(string: "https://auth.invalid")!, publishableKey: "public-test",
            apiURL: URL(string: "https://api.invalid/v1")!)
        let auth = PilotAuthClient(configuration: config, transport: OfflineTransport(),
            storage: ReaderTestCredentials(data: try JSONEncoder().encode(credentials)))
        let transport = FeedTransport(count: 1)
        let api = PilotAPIClient(configuration: config, auth: auth, transport: transport)
        let services = AppServices(account: PilotAccountModel(auth: auth, api: api), api: api, cacheRoot: try root())
        await services.pilotAccountModel?.restore()
        try await wait("The reader opens") { services.pilotReader != nil }
        await transport.forget()
        await services.resume()
        let paths = await transport.paths.filter { ["me", "feeds", "briefs"].contains($0) }
        XCTAssertEqual(paths.prefix(2).sorted(), ["feeds", "me"])
        XCTAssertEqual(paths.dropFirst(2), ["briefs"])
        XCTAssertEqual(services.pilotReader?.appState.summaries.count, 1)
        await services.pilotAccountModel?.signOut()
    }

    // MARK: - Header

    @MainActor
    private func scroller(_ view: UIView) -> UIScrollView? {
        if let found = view as? UIScrollView, found.bounds.height > 400 { return found }
        return view.subviews.lazy.compactMap { self.scroller($0) }.first
    }

    /// Shows a page in a window and returns it with its scroll view.
    @MainActor
    private func page(_ view: some View, in context: PilotReaderContext) async throws -> (UIWindow, UIScrollView) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NavigationStack { view.background(Color.surface) }
            .environmentObject(context.appState).environmentObject(context.ttsService))
        window.isHidden = false
        addTeardownBlock { @MainActor in window.isHidden = true }
        try await wait("The page is on screen") { scroller(window) != nil }
        try await Task.sleep(for: .milliseconds(300))
        return (window, try XCTUnwrap(scroller(window)))
    }

    /// The lines with text at the left of the page, away from the header's own title and buttons.
    @MainActor
    private func textLines(in window: UIWindow) -> [Int] {
        let (bytes, width) = drawing(of: window)
        return (0..<bytes.count / width / 4).filter { y in
            let row = y * width * 4
            return (24..<60).contains { x in abs(Int(bytes[row + x * 4]) - Int(bytes[row + 4])) > 40 }
        }
    }

    @MainActor
    private func headerPages() async throws -> (PilotReaderContext, [(String, AnyView)]) {
        let context = try await context(root: root(), transport: FeedTransport(count: 20))
        await context.appState.loadSummaries()
        let brief = try XCTUnwrap(context.appState.summaries.first)
        await context.appState.download?.value // Awaiting also lifts its low priority, so a busy machine cannot hold it back.
        XCTAssertNotNil(context.appState.savedContent(for: brief))
        context.appState.summaries.forEach { context.appState.markRead($0) }
        return (context, [("list", AnyView(HomeViewContent(navigationPath: .constant(NavigationPath())))),
            ("article", AnyView(DetailView(summary: brief, saved: context.appState.savedContent(for: brief), cacheService: context.appState.cacheService)))])
    }

    @MainActor
    func testTextStartsRightBelowTheHeaderOnBothPages() async throws {
        let (context, pages) = try await headerPages()
        var starts: [Int] = []
        for (name, view) in pages {
            let (window, scroll) = try await page(view, in: context)
            let header = Int(scroll.adjustedContentInset.top)
            let first = try XCTUnwrap(textLines(in: window).first, name)
            XCTAssertGreaterThanOrEqual(first, header, "The header covers nothing, \(name)")
            XCTAssertLessThanOrEqual(first, header + 12, name)
            starts.append(first - header)
        }
        XCTAssertLessThanOrEqual(abs(starts[0] - starts[1]), 3, "Both pages start on the same line")
        context.invalidate()
    }

    @MainActor
    func testTheHeaderTextKeepsTheSameMiddleForEverySite() async throws {
        let (context, _) = try await headerPages()
        let saved = context.appState.savedContent(for: try XCTUnwrap(context.appState.summaries.first))
        var middles: [Int] = []
        for site in ["go.dev", "www.media.mit.edu", "magazine.sebastianraschka.com"] {
            let brief = Summary(date: "2026-12-28", url: "brief", title: "Title", originalUrl: "https://\(site)/a")
            let (window, scroll) = try await page(DetailView(summary: brief, saved: saved, cacheService: context.appState.cacheService), in: context)
            let (bytes, width) = drawing(of: window)
            let rows = Int(window.safeAreaInsets.top)..<Int(scroll.adjustedContentInset.top) - 14
            let text = (0..<width - 125).filter { x in // Without the buttons at the right.
                rows.contains { y in abs(Int(bytes[(y * width + x) * 4]) - Int(bytes[(y * width + 4) * 4])) > 40 }
            }
            middles.append((try XCTUnwrap(text.first, site) + XCTUnwrap(text.last, site)) / 2)
        }
        XCTAssertLessThanOrEqual(try XCTUnwrap(middles.max()) - XCTUnwrap(middles.min()), 4, "\(middles)")
        context.invalidate()
    }

    @MainActor
    func testTitlesShowUnderTheListHeaderButNotBehindHeaderText() async throws {
        let (context, pages) = try await headerPages()
        for (name, view) in pages + [("settings", AnyView(SettingsView(path: .constant(NavigationPath()))))] {
            let (window, scroll) = try await page(view, in: context)
            let header = Int(window.safeAreaInsets.top)..<Int(scroll.adjustedContentInset.top) - 14 // The row of buttons.
            XCTAssertFalse(textLines(in: window).contains { header.contains($0) }, name)
            scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y + 40), animated: false)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(textLines(in: window).contains { header.contains($0) }, name == "list", name)
        }
        context.invalidate()
    }

    @MainActor
    func testTheShadowVersionReplacesTheTextAndStartsAtTheTop() async throws {
        let (context, _) = try await headerPages()
        let brief = try XCTUnwrap(context.appState.summaries.first)
        let deep = String(repeating: "A long shadow. ", count: 400)
        let versions = ComparisonModel(date: brief.date) {
            try await BriefComparison.load(date: brief.date, transport: ShadowTransport(shadow: #"{"key_idea":"Shadow.","deep_dive":"\#(deep)"}"#))
        }
        let (window, published) = try await page(DetailView(summary: brief, saved: context.appState.savedContent(for: brief),
            isAdmin: true, versions: versions), in: context)
        let before = published.contentSize.height
        published.setContentOffset(CGPoint(x: 0, y: 120), animated: false)
        versions.show(.shadow)
        try await wait("The shadow version is on screen") { (self.scroller(window)?.contentSize.height ?? 0) > before + 1000 }
        let shadow = try XCTUnwrap(scroller(window))
        XCTAssertEqual(shadow.contentOffset.y, -shadow.adjustedContentInset.top, accuracy: 1)
        context.invalidate()
    }

    // MARK: - Settings

    /// A signed-in account with its reader open.
    @MainActor
    private func services(isAdmin: Bool) async throws -> (AppServices, PilotAccountModel, PilotUser) {
        let identity = PilotIdentity(id: UUID(), email: "pilot@example.com")
        let credentials = PilotCredentials(accessToken: "test", refreshToken: "test", expiresAt: 4102444800, identity: identity)
        let config = PilotConfiguration(supabaseURL: URL(string: "https://auth.invalid")!, publishableKey: "public-test",
            apiURL: URL(string: "https://api.invalid/v1")!)
        let auth = PilotAuthClient(configuration: config, transport: OfflineTransport(),
            storage: ReaderTestCredentials(data: try JSONEncoder().encode(credentials)))
        let api = PilotAPIClient(configuration: config, auth: auth, transport: UserTransport(isAdmin: isAdmin))
        let model = PilotAccountModel(auth: auth, api: api)
        let services = AppServices(account: model, api: api, cacheRoot: try root())
        await model.restore()
        try await wait("The reader opens") { services.pilotReader != nil }
        guard case .admitted(_, let user) = model.phase else { throw PilotError.invalidResponse }
        return (services, model, user)
    }

    @MainActor
    func testEverySettingsPageStartsRightBelowTheHeader() async throws {
        let (services, model, user) = try await services(isAdmin: true)
        let context = try XCTUnwrap(services.pilotReader)
        for (name, view) in [("settings", AnyView(SettingsView(services: services, path: .constant(NavigationPath())))),
            ("account", AnyView(PilotAccountPage(model: model, user: user))),
            ("invitations", AnyView(PilotInvitePage(model: model))), ("testing", AnyView(PilotTestingPage(model: model)))] {
            let (window, scroll) = try await page(view, in: context)
            let header = Int(scroll.adjustedContentInset.top)
            let first = try XCTUnwrap(textLines(in: window).first, name)
            XCTAssertGreaterThanOrEqual(first, header, name)
            XCTAssertLessThanOrEqual(first, header + 12, name)
        }
        await model.signOut()
    }

    @MainActor
    func testOnlyAdminsSeeTheAdminRows() async throws {
        var heights: [CGFloat] = []
        for isAdmin in [false, true] {
            let (services, model, _) = try await services(isAdmin: isAdmin)
            let reader = try XCTUnwrap(services.pilotReader)
            XCTAssertEqual(reader.appState.isAdmin, isAdmin, "Articles offer the shadow version to admins only")
            let (_, scroll) = try await page(SettingsView(services: services, path: .constant(NavigationPath())), in: reader)
            heights.append(scroll.contentSize.height)
            await model.signOut()
        }
        XCTAssertGreaterThanOrEqual(heights[1] - heights[0], 88, "Two more rows for an admin")
    }

    @MainActor
    func testTheHeaderDoesNotCoverTheOfflineNote() async throws {
        let context = try await context(root: root(), transport: ListTransport([(200, Self.goodList)]))
        await context.appState.loadSummaries()
        await context.appState.loadSummaries()
        XCTAssertTrue(context.appState.isOffline)
        let (window, scroll) = try await page(HomeViewContent(navigationPath: .constant(NavigationPath())), in: context)
        let header = Int(scroll.adjustedContentInset.top)
        let first = try XCTUnwrap(textLines(in: window).first)
        XCTAssertGreaterThanOrEqual(first, header)
        XCTAssertLessThanOrEqual(first, header + 12)
        context.invalidate()
    }

    // MARK: - Opening a brief

    @MainActor
    func testTheNewestThirtyBriefsAreReadyToOpen() async throws {
        let transport = FeedTransport(count: 35)
        let context = try await context(root: root(), transport: transport)
        await context.appState.loadSummaries()
        let briefs = context.appState.summaries
        XCTAssertEqual(briefs.count, 35)
        await context.appState.download?.value
        XCTAssertNotNil(context.appState.savedContent(for: briefs[29]))
        XCTAssertNil(context.appState.savedContent(for: briefs[30]))
        let (asked, mostAtOnce) = await (transport.asked, transport.mostAtOnce)
        XCTAssertEqual(asked, briefs.prefix(30).map(\.date), "Newest first, each once")
        XCTAssertEqual(mostAtOnce, 1, "One at a time, so a brief opened meanwhile does not wait behind them")
        context.invalidate()
        XCTAssertNil(context.appState.savedContent(for: briefs[0]))
    }

    @MainActor
    func testOneBrokenBriefDoesNotStopTheDownloads() async throws {
        let transport = FeedTransport(count: 4, broken: 1)
        let context = try await context(root: root(), transport: transport)
        await context.appState.loadSummaries()
        let briefs = context.appState.summaries
        await context.appState.download?.value
        XCTAssertNotNil(context.appState.savedContent(for: briefs[3]), "Older briefs are still downloaded")
        XCTAssertNil(context.appState.savedContent(for: briefs[1]))
        context.invalidate()
    }

    @MainActor
    func testDownloadsStopWhenTheServiceIsDown() async throws {
        let transport = FeedTransport(count: 4, broken: 1, status: 503)
        let context = try await context(root: root(), transport: transport)
        await context.appState.loadSummaries()
        await context.appState.download?.value
        let asked = await transport.asked
        XCTAssertEqual(asked, context.appState.summaries.prefix(2).map(\.date))
        context.invalidate()
    }

    // MARK: - Offline audio

    private func choose(_ choice: OfflineAudio?) { UserDefaults.standard.set(choice?.rawValue, forKey: OfflineAudio.key) }

    /// A reader whose briefs all have audio. `broken` is the brief whose file is wrong.
    @MainActor
    private func audioContext(count: Int, broken: Int? = nil) async throws -> (PilotReaderContext, FeedTransport, PlaybackTransport) {
        choose(nil)
        let feed = FeedTransport(count: count, hasAudio: true), files = PlaybackTransport()
        addTeardownBlock { [self] in files.close(); choose(nil) }
        let context = try await context(root: root(), transport: feed, audioLoader: BriefAudioLoader(session: files.session))
        let bad = broken.map { String(format: "2026-12-%02d", 28 - $0) }
        files.serve { url in
            let date = String(url.lastPathComponent.prefix(10))
            return date == bad ? Data("wrong".utf8) : FeedTransport.audio(date)
        }
        return (context, feed, files)
    }

    /// The places in the list of the briefs whose audio is on the phone.
    @MainActor
    private func saved(_ context: PilotReaderContext) async -> [Int] {
        var places: [Int] = []
        for (place, brief) in context.appState.summaries.enumerated() {
            if let audio = brief.audio, await context.appState.cacheService.audioURL(for: audio) != nil { places.append(place) }
        }
        return places
    }

    @MainActor
    func testTheChosenNumberOfBriefsHaveTheirAudioSaved() async throws {
        let (context, _, files) = try await audioContext(count: 33)
        let state = context.appState
        await state.loadSummaries()
        await state.download?.value
        var places = await saved(context)
        XCTAssertEqual(places, Array(0..<7), "A week unless another number was chosen")
        XCTAssertEqual((0..<7).map { files.request($0).request.url?.lastPathComponent.prefix(10) }, state.summaries.prefix(7).map { $0.date.prefix(10) }, "Newest first")
        XCTAssertEqual(state.savedAudio, 7)

        choose(.month)
        state.offlineAudioChanged()
        await state.download?.value
        places = await saved(context)
        XCTAssertEqual(places, Array(0..<30))
        XCTAssertEqual(files.count, 30, "Nothing is downloaded twice")

        choose(.week)
        state.offlineAudioChanged()
        await state.download?.value
        places = await saved(context)
        XCTAssertEqual(places, Array(0..<7), "A smaller number frees the space at once")

        choose(.off)
        try await context.reader.clearCache()
        await state.loadSummaries()
        await state.download?.value
        places = await saved(context)
        XCTAssertEqual(places, [])
        XCTAssertEqual(files.count, 30, "Off downloads nothing by itself")
        context.invalidate()
    }

    @MainActor
    func testAudioWaitsForWiFiWhileTheTextIsSaved() async throws {
        let (context, _, files) = try await audioContext(count: 9)
        files.serve { _ in nil }
        await context.appState.loadSummaries()
        await context.appState.download?.value
        XCTAssertEqual(files.count, 1, "It stops at the first refusal")
        XCTAssertTrue(context.appState.summaries.allSatisfy { context.appState.savedContent(for: $0) != nil })
        XCTAssertFalse(context.appState.isOffline)

        files.serve { FeedTransport.audio(String($0.lastPathComponent.prefix(10))) }
        await context.appState.loadSummaries()
        await context.appState.download?.value
        let places = await saved(context)
        XCTAssertEqual(places, Array(0..<7), "The next refresh goes on")
        context.invalidate()
    }

    @MainActor
    func testOneBrokenFileDoesNotStopTheAudio() async throws {
        let (context, _, _) = try await audioContext(count: 4, broken: 1)
        await context.appState.loadSummaries()
        await context.appState.download?.value
        let places = await saved(context)
        XCTAssertEqual(places, [0, 2, 3])
        context.invalidate()
    }

    @MainActor
    func testAnOlderPlayedBriefKeepsItsAudioWhileOffline() async throws {
        let (context, feed, _) = try await audioContext(count: 9)
        let state = context.appState
        await state.loadSummaries()
        await state.download?.value
        let older = state.summaries[8]
        _ = try await state.cacheService.saveAudio(FeedTransport.audio(older.date), for: XCTUnwrap(older.audio))

        await feed.goOffline()
        await state.loadSummaries()
        await state.download?.value
        XCTAssertTrue(state.isOffline)
        let places = await saved(context)
        XCTAssertEqual(places, Array(0..<7) + [8])
        context.invalidate()
    }

    @MainActor
    func testClearingTheCacheStopsTheDownloads() async throws {
        let (context, _, _) = try await audioContext(count: 9)
        await context.appState.loadSummaries()
        let download = try XCTUnwrap(context.appState.download)
        await context.appState.clearCache()
        await download.value
        let places = await saved(context)
        XCTAssertEqual(places, [])
        context.invalidate()
    }

    /// A page in a window whose path the test can change.
    @MainActor
    private func screen(_ box: PathBox, in context: PilotReaderContext,
                        @ViewBuilder root: @escaping (Binding<NavigationPath>) -> some View) async throws -> (UIWindow, UINavigationController) {
        func stack(_ controller: UIViewController?) -> UINavigationController? {
            controller as? UINavigationController ?? controller?.children.lazy.compactMap { stack($0) }.first
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: PathScreen(box: box, root: root)
            .environmentObject(context.appState).environmentObject(context.ttsService))
        window.isHidden = false
        addTeardownBlock { @MainActor in window.isHidden = true }
        try await wait("The first page is on screen") { stack(window.rootViewController)?.viewControllers.count == 1 }
        try await Task.sleep(for: .milliseconds(500)) // iOS never slides while the first screen is still appearing.
        return (window, try XCTUnwrap(stack(window.rootViewController)))
    }

    @MainActor
    func testTheSearchFieldStaysBesideTheButtonsAfterReadingABrief() async throws {
        func field(_ view: UIView) -> UITextField? { view as? UITextField ?? view.subviews.lazy.compactMap { field($0) }.first }
        let context = try await context(root: root(), transport: ListTransport([(200, Self.goodList)]))
        await context.appState.loadSummaries()
        let box = PathBox()
        let (window, navigation) = try await screen(box, in: context) { HomeViewContent(query: "saved", isSearching: true, navigationPath: $0) }
        func place() throws -> CGRect { let field = try XCTUnwrap(field(window)); return field.convert(field.bounds, to: window) }
        let before = try place()
        XCTAssertGreaterThan(before.width, window.bounds.width * 0.45, "It fills the header")

        Binding(get: { box.path }, set: { box.path = $0 }).open(try XCTUnwrap(context.appState.summaries.first))
        try await Task.sleep(for: .milliseconds(300))
        try XCTUnwrap(navigation.topViewController?.navigationItem.backAction).performWithSender(nil, target: nil)
        try await Task.sleep(for: .milliseconds(300))
        let after = try place()
        XCTAssertEqual(after.minX, before.minX, accuracy: 1)
        XCTAssertEqual(after.width, before.width, accuracy: 1)
        XCTAssertLessThan(after.maxX, window.bounds.width - 100, "The buttons stay clear")
        context.invalidate()
    }

    /// Opens each page from the root, goes back, and fails if anything slides.
    @MainActor
    private func assertAtOnce(_ pages: [(String, any Hashable)], in context: PilotReaderContext,
                              @ViewBuilder root: @escaping (Binding<NavigationPath>) -> some View) async throws {
        let box = PathBox()
        let (_, navigation) = try await screen(box, in: context, root: root)

        func moves(_ action: () -> Void) async throws -> Bool {
            var moved = false
            action()
            for _ in 0..<100 {
                moved = moved || navigation.transitionCoordinator != nil || navigation.view.layer.animation(forKey: kCATransition) != nil
                try await Task.sleep(for: .milliseconds(3))
            }
            return moved
        }

        let path = Binding(get: { box.path }, set: { box.path = $0 })
        for (name, page) in pages {
            let opening = try await moves { path.open(page) }
            XCTAssertEqual(navigation.viewControllers.count, 2, name)
            XCTAssertFalse(opening, name)

            let back = try XCTUnwrap(navigation.topViewController?.navigationItem.backAction, name)
            let closing = try await moves { back.performWithSender(nil, target: nil) }
            XCTAssertEqual(navigation.viewControllers.count, 1, name)
            XCTAssertFalse(closing, name)
            XCTAssertTrue(box.path.isEmpty, "\(name): the app knows the page was closed, so it can be opened again")
        }
    }

    @MainActor
    func testPagesOpenAndCloseAtOnce() async throws {
        let context = try await context(root: root(), transport: ListTransport([(200, Self.goodList)]))
        await context.appState.loadSummaries()
        let brief = try XCTUnwrap(context.appState.summaries.first)
        try await assertAtOnce([("brief", brief), ("settings", "settings")], in: context) { HomeViewContent(navigationPath: $0) }
        context.invalidate()
    }

    @MainActor
    func testThePagesInsideSettingsOpenAndCloseAtOnce() async throws {
        let (services, model, _) = try await services(isAdmin: true)
        let context = try XCTUnwrap(services.pilotReader)
        try await assertAtOnce(SettingsRoute.allCases.map { ("\($0)", $0) }, in: context) { SettingsView(services: services, path: $0) }
        await model.signOut()
    }

    // MARK: - A failed refresh

    private static let goodList = #"[{"date":"2026-12-30","article_title":"Saved","article_url":"https://example.com/a","snippet":"S"}]"#

    @MainActor
    func testUnreadableListReplyKeepsTheList() async throws {
        let context = try await context(root: root(), transport: ListTransport([(200, Self.goodList), (200, "not-json"), (200, Self.goodList)]))
        await context.appState.loadSummaries()
        XCTAssertEqual(context.appState.summaries.map(\.title), ["Saved"])
        XCTAssertFalse(context.appState.didRefreshFail)
        await context.appState.refreshSummaries()
        XCTAssertEqual(context.appState.summaries.map(\.title), ["Saved"])
        XCTAssertTrue(context.appState.didRefreshFail)
        XCTAssertFalse(context.appState.isOffline)
        XCTAssertNil(context.appState.errorMessage)
        await context.appState.refreshSummaries()
        XCTAssertFalse(context.appState.didRefreshFail, "The next good refresh clears the message")
        context.invalidate()
    }

    @MainActor
    func testOfflineReplacesTheFailedRefreshMessage() async throws {
        let context = try await context(root: root(), transport: ListTransport([(200, Self.goodList), (200, "not-json"), (503, "{}")]))
        for _ in 1...3 { await context.appState.refreshSummaries() }
        XCTAssertTrue(context.appState.isOffline)
        XCTAssertFalse(context.appState.didRefreshFail)
        context.invalidate()
    }

    @MainActor
    func testFailedRefreshReplacesTheOfflineMessage() async throws {
        let context = try await context(root: root(), transport: ListTransport([(200, Self.goodList), (503, "{}"), (200, "not-json")]))
        for _ in 1...3 { await context.appState.refreshSummaries() }
        XCTAssertFalse(context.appState.isOffline)
        XCTAssertTrue(context.appState.didRefreshFail)
        context.invalidate()
    }

    @MainActor
    func testFailedFirstLoadStillShowsTheError() async throws {
        let context = try await context(root: root(), transport: ListTransport([(200, "not-json")]))
        await context.appState.loadSummaries()
        XCTAssertTrue(context.appState.summaries.isEmpty)
        XCTAssertNotNil(context.appState.errorMessage)
        XCTAssertFalse(context.appState.didRefreshFail)
        context.invalidate()
    }

    @MainActor
    func testLostAccessStillEmptiesTheList() async throws {
        let context = try await context(root: root(), transport: ListTransport([(200, Self.goodList), (403, "{}")]))
        await context.appState.loadSummaries()
        await context.appState.refreshSummaries()
        XCTAssertTrue(context.appState.summaries.isEmpty)
        XCTAssertFalse(context.appState.didRefreshFail)
        XCTAssertFalse(context.reader.isActive)
        context.invalidate()
    }

    @MainActor
    func testChangedSignInStillEmptiesTheList() async throws {
        let context = try await context(root: root(), transport: ListTransport([(200, Self.goodList)]))
        await context.appState.loadSummaries()
        try? await auth.signOut()
        await context.appState.refreshSummaries()
        XCTAssertTrue(context.appState.summaries.isEmpty, "Another person's list must not stay on screen")
        XCTAssertFalse(context.appState.didRefreshFail)
        context.invalidate()
    }
}


private struct ReaderTestCredentials: PilotCredentialStorage {
    let data: Data
    func read() throws -> Data? { data }
    func write(_ data: Data?) throws {}
}
private struct OfflineTransport: PilotTransport {
    func send(_ request: URLRequest) async throws -> (Data, Int) { throw URLError(.notConnectedToInternet) }
}

private final class PathBox: ObservableObject { @Published var path = NavigationPath() }

private struct PathScreen<Root: View>: View {
    @ObservedObject var box: PathBox
    let root: (Binding<NavigationPath>) -> Root
    var body: some View { NavigationStack(path: $box.path) { root($box.path) } }
}

private struct ShadowTransport: PilotTransport {
    let shadow: String
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        request.url!.path.contains("v3-shadow") ? (Data(shadow.utf8), 200) : (Data(), 404)
    }
}

private struct UserTransport: PilotTransport {
    var isAdmin = false
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        if request.url?.lastPathComponent == "feeds" {
            return (Data(#"[{"id":"33333333-3333-3333-3333-333333333333","slug":"engineering","is_active":true,"member":true}]"#.utf8), 200)
        }
        return (Data(#"{"id":"11111111-1111-1111-1111-111111111111","email":"pilot@example.com","is_admin":\#(isAdmin)}"#.utf8), 200)
    }
}

private actor StartupTransport: PilotTransport {
    private var pending: CheckedContinuation<(Data, Int), Error>?
    private var observer: CheckedContinuation<Void, Never>?
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        guard request.url?.lastPathComponent == "me" else { throw PilotError.invalidResponse }
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            observer?.resume(); observer = nil
        }
    }
    func waitForRequest() async {
        if pending != nil { return }
        await withCheckedContinuation { observer = $0 }
    }
    func respond(status: Int) {
        pending?.resume(returning: (Data("{}".utf8), status)); pending = nil
    }
}

/// Answers each list request with the next reply.
private actor ListTransport: PilotTransport {
    private var replies: [(Int, String)]
    init(_ replies: [(Int, String)]) { self.replies = replies }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        switch request.url?.lastPathComponent {
        case "feeds":
            return (Data(#"[{"id":"33333333-3333-3333-3333-333333333333","slug":"engineering","is_active":true,"member":true}]"#.utf8), 200)
        case "briefs" where !replies.isEmpty:
            let reply = replies.removeFirst()
            return (Data(reply.1.utf8), reply.0)
        default: throw URLError(.notConnectedToInternet)
        }
    }
}

/// A list of briefs and every brief in it. Counts how many briefs are asked for at once.
private actor FeedTransport: PilotTransport {
    private let dates: [String]
    private(set) var asked: [String] = []
    private(set) var mostAtOnce = 0
    private(set) var paths: [String] = []
    private var active = 0
    private var isOffline = false
    func goOffline() { isOffline = true }
    func forget() { paths = [] }
    private let broken: Int?
    private let status: Int
    private let hasAudio: Bool
    /// The audio of the brief from this day.
    static func audio(_ date: String) -> Data { Data("audio of \(date)".utf8) }
    init(count: Int, broken: Int? = nil, status: Int = 200, hasAudio: Bool = false) {
        self.broken = broken; self.status = status; self.hasAudio = hasAudio
        dates = (0..<count).map { String(format: "2026-%02d-%02d", 12 - $0 / 28, 28 - $0 % 28) }
    }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        guard let last = request.url?.lastPathComponent else { throw URLError(.badURL) }
        if isOffline { throw URLError(.notConnectedToInternet) }
        paths.append(last)
        if last == "me" { return (Data(#"{"id":"11111111-1111-1111-1111-111111111111","email":"pilot@example.com","is_admin":false}"#.utf8), 200) }
        if last == "feeds" {
            return (Data(#"[{"id":"33333333-3333-3333-3333-333333333333","slug":"engineering","is_active":true,"member":true}]"#.utf8), 200)
        }
        if last == "briefs" {
            let rows = try dates.map { date in
                let audio = hasAudio ? try JSONEncoder().encode(BriefAudio.fixture(Self.audio(date), date: date)) : Data("null".utf8)
                return #"{"date":"\#(date)","article_title":"T","article_url":"https://example.com/a","snippet":"S","audio":\#(String(decoding: audio, as: UTF8.self))}"#
            }
            return (Data("[\(rows.joined(separator: ","))]".utf8), 200)
        }
        asked.append(last)
        active += 1
        mostAtOnce = max(mostAtOnce, active)
        try await Task.sleep(for: .milliseconds(5))
        active -= 1
        if let broken, last == dates[broken] { return (Data("{}".utf8), status) }
        return (Data(#"{"feed_slug":"engineering","date":"\#(last)","format":"insight-brief-v3","payload":{"key_idea":"Key.","deep_dive":"Deep."}}"#.utf8), 200)
    }
}
