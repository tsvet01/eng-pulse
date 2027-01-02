import Combine
import Foundation

/// One current reader is shared by every phone window and CarPlay scene.
@MainActor
final class AppServices: ObservableObject {
    static let shared = AppServices()
    let cacheService: CacheService
    let appState: AppState
    let ttsService: TTSService
    let pilotAccountModel: PilotAccountModel?
    @Published private(set) var pilotReader: PilotReaderContext?
    private var accountObservation: AnyCancellable?
    private var readerPreparation: Task<Void, Never>?
    private var preparingReader: PilotReaderContext?
    private var accountRoots: [URL] = []

    private convenience init() {
        if PilotBuild.isEnabled, let config = try? PilotConfiguration.from() {
            let auth = PilotAuthClient(configuration: config, storage: PilotKeychain())
            let api = PilotAPIClient(configuration: config, auth: auth)
            let model = PilotAccountModel(auth: auth, api: api,
                admissionStorage: PilotKeychain(service: "org.tsvetkov.eng-pulse.admitted-account"),
                push: NotificationService.pilotPush(api: api))
            self.init(account: model, api: api)
        } else { self.init(account: nil, api: nil) }
    }

    init(account: PilotAccountModel?, api: PilotAPIClient?, cacheRoot: URL? = nil, feedbackRoot: URL? = nil) {
        let cache = CacheService()
        cacheService = cache
        appState = AppState(cacheService: cache)
        ttsService = TTSService(cacheService: cache)
        pilotAccountModel = account
        guard let account, let api else { return }
        let root = cacheRoot ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EngPulsePilot", isDirectory: true)
        let feedbackRoot = feedbackRoot ?? cacheRoot?.appendingPathComponent("feedback-state")
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("EngPulsePilotFeedback", isDirectory: true)
        accountRoots = [root, feedbackRoot]
        accountObservation = account.$phase.removeDuplicates().sink { [weak self] phase in
            self?.updateReader(phase, api: api, root: root, feedbackRoot: feedbackRoot)
        }
    }

    /// Checks access again, then gets new briefs and sends saved ratings.
    func resume() async {
        let feed = await pilotAccountModel?.restore()
        await pilotReader?.appState.refreshSummaries(feedID: feed ?? nil)
        await pilotReader?.feedback.synchronize()
    }

    /// Deletes the account, then its saved briefs, audio and ratings on this device.
    func deleteAccount() async {
        guard let account = pilotAccountModel, let identity = account.phase.session?.identity.id,
              await account.deleteAccount() else { return }
        for root in accountRoots {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(identity.uuidString))
        }
    }

    private func updateReader(_ phase: PilotAccountModel.Phase, api: PilotAPIClient, root: URL, feedbackRoot: URL) {
        if case .admitted(let session, let user) = phase,
           let current = pilotReader ?? preparingReader,
           current.session == session, current.user.id == user.id, current.reader.isActive {
            return
        }
        readerPreparation?.cancel()
        readerPreparation = nil
        preparingReader?.invalidate()
        preparingReader = nil
        pilotReader?.invalidate()
        pilotReader = nil
        guard case .admitted(let session, let user) = phase else { return }
        let context = PilotReaderContext(api: api, session: session, user: user, root: root, feedbackRoot: feedbackRoot)
        context.reader.onAccessFailure = { [weak self, weak context] error in
            guard let self, let context, self.pilotReader === context else { return }
            self.pilotAccountModel?.readerFailed(error, session: session)
        }
        context.feedback.onAccessFailure = context.reader.onAccessFailure
        context.preferences.onAccessFailure = context.reader.onAccessFailure
        context.pushPreference.onAccessFailure = context.reader.onAccessFailure
        preparingReader = context
        readerPreparation = Task { [weak self] in
            await context.appState.loadCachedSummaries()
            guard let self, !Task.isCancelled, self.preparingReader === context else { return }
            self.preparingReader = nil
            self.pilotReader = context
            self.readerPreparation = nil
            await context.feedback.synchronize()
        }
    }
}

@MainActor
final class PilotReaderContext {
    let session: PilotSession
    let user: PilotUser
    let reader: PilotFeedReader
    let feedback: PilotFeedbackModel
    let preferences: PilotPreferencesModel
    let pushPreference: PilotPushPreferenceModel
    let appState: AppState
    let ttsService: TTSService
    var id: UUID { session.id }

    init(api: PilotAPIClient, session: PilotSession, user: PilotUser, root: URL, feedbackRoot: URL? = nil,
         audioLoader: BriefAudioLoader = BriefAudioLoader()) {
        self.session = session; self.user = user
        let store = PilotFeedStore(root: root, identity: session.identity.id, user: user.id)
        let reader = PilotFeedReader(api: api, session: session, store: store)
        self.reader = reader
        preferences = PilotPreferencesModel(api: api, session: session)
        pushPreference = PilotPushPreferenceModel(api: api, session: session)
        let feedbackRoot = feedbackRoot ?? root.appendingPathComponent("feedback-state")
        feedback = PilotFeedbackModel(api: api, session: session, store: PilotFeedbackStore(
            root: feedbackRoot, identity: session.identity.id, user: user.id))
        let cache = CacheService(directory: store.directory.appendingPathComponent("media")) { summary in
            try await reader.document(date: summary.date)
        }
        appState = AppState(cacheService: cache, pilotReader: reader, pilotFeedback: feedback,
            readStore: PilotReadStore(root: feedbackRoot, identity: session.identity.id, user: user.id),
            scope: "\(session.identity.id)/\(user.id)", isAdmin: user.isAdmin, audioLoader: audioLoader)
        ttsService = TTSService(cacheService: cache, audioLoader: audioLoader)
    }

    func invalidate() {
        reader.invalidate()
        feedback.invalidate()
        preferences.invalidate()
        pushPreference.invalidate()
        appState.invalidate()
        ttsService.invalidate()
    }
}
