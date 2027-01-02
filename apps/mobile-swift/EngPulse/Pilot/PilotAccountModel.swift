import Combine
import Foundation

@MainActor
final class PilotAccountModel: ObservableObject {
    enum Phase: Equatable {
        case restoring
        case signedOut
        case needsInvite(PilotSession)
        case admitted(PilotSession, PilotUser)
        case waiting(PilotSession)
        case blocked(PilotSession)

        var session: PilotSession? {
            switch self {
            case .restoring, .signedOut: return nil
            case .needsInvite(let session), .admitted(let session, _), .waiting(let session), .blocked(let session):
                return session
            }
        }
    }

    @Published private(set) var phase: Phase = .restoring {
        didSet {
            switch phase {
            case .signedOut: push?.leave(session: oldValue.session)
            case .blocked(let session), .needsInvite(let session): push?.leave(session: session)
            default: break
            }
        }
    }
    @Published private(set) var isBusy = false
    @Published private(set) var isDeleting = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var codeSentTo: String?
    let push: PilotPushModel?
    private let auth: PilotAuthClient
    private let api: PilotAPIClient
    private let admissionStorage: (any PilotCredentialStorage)?
    private var operation = UUID()
    private var appleAttempt: UUID?
    private var deniedWhileDeleting = false
    private struct Admission: Codable { let identity: UUID; let user: PilotUser; let feed: String }

    init(auth: PilotAuthClient, api: PilotAPIClient, admissionStorage: (any PilotCredentialStorage)? = nil, push: PilotPushModel? = nil) {
        self.auth = auth; self.api = api; self.admissionStorage = admissionStorage; self.push = push
        push?.onAccessFailure = { [weak self] error, session in self?.readerFailed(error, session: session) }
    }

    /// Returns the feed when the service has just confirmed access to it.
    @discardableResult
    func restore() async -> UUID? {
        var feed: UUID?
        await run {
            guard let session = try await self.auth.currentSession() else { return Admitted(.signedOut) }
            if await self.auth.needsRenewal { Task { [api = self.api] in await api.connect() } }
            if self.phase == .restoring, let saved = self.savedAdmission(for: session) {
                self.phase = .admitted(session, saved.user)
            }
            return try await self.admission(session)
        } apply: { feed = $0.feed; self.apply($0) }
        return feed
    }

    func sendCode(email: String) async {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        await run {
            try await self.auth.sendCode(email: email)
            return email
        } apply: { self.codeSentTo = $0 }
    }

    func changeEmail() {
        guard !isBusy else { return }
        codeSentTo = nil
        errorMessage = nil
    }

    func verifyCode(email: String, code: String) async {
        await run {
            _ = try await self.auth.verifyCode(email: email, code: code)
            guard let session = try await self.auth.currentSession() else { throw PilotError.signInRequired }
            return try await self.admission(session)
        } apply: { self.apply($0) }
    }

    func beginAppleSignIn() -> UUID? {
        guard !isBusy, phase == .signedOut else { return nil }
        operation = UUID()
        appleAttempt = operation
        errorMessage = nil
        isBusy = true
        return appleAttempt
    }

    func completeAppleSignIn(idToken: String?, nonce: String?, attempt: UUID, cancelled: Bool = false) async {
        guard appleAttempt == attempt, operation == attempt, phase == .signedOut else { return }
        appleAttempt = nil
        isBusy = false
        if cancelled { return }
        guard let idToken, let nonce else { reportAppleError(); return }
        await signInWithApple(idToken: idToken, nonce: nonce)
    }

    private func signInWithApple(idToken: String, nonce: String) async {
        await run {
            _ = try await self.auth.signInWithApple(idToken: idToken, nonce: nonce)
            guard let session = try await self.auth.currentSession() else { throw PilotError.signInRequired }
            return try await self.admission(session)
        } apply: { self.apply($0) }
    }

    func acceptInvite(_ code: String) async {
        guard case .needsInvite(let session) = phase else { return }
        await run {
            let user = try await self.api.acceptInvite(code, session: session)
            return try await self.admission(session, user: user)
        } apply: { self.apply($0) }
    }

    func signOut() async {
        guard !isDeleting else { return }
        operation = UUID()
        appleAttempt = nil
        let version = operation
        let previous = phase
        phase = .signedOut
        try? admissionStorage?.write(nil)
        codeSentTo = nil
        errorMessage = nil
        isBusy = true
        await push?.finishCleanup()
        do { try await auth.signOut() }
        catch {
            guard operation == version else { return }
            phase = previous
            errorMessage = "Couldn’t remove the saved session. Unlock your device and try again."
        }
        if operation == version { isBusy = false }
    }

    /// Server data goes first: the sign-in is still needed to authorize a retry.
    @discardableResult
    func deleteAccount() async -> Bool {
        guard let session = phase.session, !isBusy else { return false }
        var deleted = false
        isDeleting = true
        deniedWhileDeleting = false
        await run {
            self.push?.leave(session: session)
            await self.push?.finishCleanup()
            try await self.api.deleteAccount(session: session)
            try await self.auth.deleteIdentity(session: session)
        } apply: { deleted = true }
        isDeleting = false
        if deleted {
            push?.forget(session: session)
            await signOut()
        } else if deniedWhileDeleting, phase.session == session {
            try? admissionStorage?.write(nil)
            phase = .blocked(session)
        }
        return deleted
    }

    /// TestFlight builds last 90 days; codes match that.
    func createInvite(people: Int) async throws -> String {
        guard case .admitted(let session, _) = phase else { throw PilotError.signInRequired }
        return try await api.createInvite(maxUses: people, expiresInDays: 90, session: session)
    }

    func sendTestAlert() async throws -> PilotAlertReport {
        guard case .admitted(let session, _) = phase else { throw PilotError.signInRequired }
        return try await api.sendTestAlert(session: session)
    }

    func readerFailed(_ error: PilotError, session: PilotSession) {
        guard phase.session == session,
              [.accessDenied, .inviteRequired, .signInRequired, .sessionChanged].contains(error) else { return }
        // Once the server deletes the user, reader requests fail before deletion finishes.
        if isDeleting { deniedWhileDeleting = true; return }
        operation = UUID()
        appleAttempt = nil
        isBusy = false
        try? admissionStorage?.write(nil)
        switch error {
        case .accessDenied, .inviteRequired: phase = .blocked(session)
        case .signInRequired, .sessionChanged: phase = .signedOut
        default: return
        }
        errorMessage = error.localizedDescription
    }

    func reportAppleError() {
        errorMessage = "Apple sign-in could not finish. Please try again or sign in by email."
    }

    private struct Admitted {
        let phase: Phase
        let message: String?
        let feed: UUID?
        init(_ phase: Phase, _ message: String? = nil, feed: UUID? = nil) {
            self.phase = phase; self.message = message; self.feed = feed
        }
    }

    /// Asks for both at once. The account's own error decides, whichever reply comes first.
    private func accountAndFeed(_ session: PilotSession) async throws -> (PilotUser, UUID) {
        let api = api
        async let feed = await Result { try await api.engineeringFeedID(session: session) }
        do {
            let user = try await api.currentUser(session: session)
            return (user, try await feed.get())
        } catch PilotError.sessionChanged {
            // Both wait for one renewal, and only the first to see it refused gets the real reason.
            if case .failure(PilotError.signInRequired) = await feed { throw PilotError.signInRequired }
            throw PilotError.sessionChanged
        }
    }

    private func admission(_ session: PilotSession, user knownUser: PilotUser? = nil) async throws -> Admitted {
        do {
            let (user, feed) = if let knownUser { (knownUser, try await api.engineeringFeedID(session: session)) }
                else { try await accountAndFeed(session) }
            return Admitted(.admitted(session, user), feed: feed)
        }
        catch PilotError.inviteRequired {
            try? admissionStorage?.write(nil)
            return Admitted(.needsInvite(session))
        }
        catch PilotError.accessDenied {
            try? admissionStorage?.write(nil)
            return Admitted(.blocked(session), PilotError.accessDenied.localizedDescription)
        }
        catch PilotError.signInRequired { throw PilotError.signInRequired }
        catch PilotError.sessionChanged { throw PilotError.sessionChanged }
        catch {
            if pilotAllowsOffline(error), let saved = savedAdmission(for: session) {
                return Admitted(.admitted(session, saved.user), "Offline. You can read your saved briefs.")
            }
            return Admitted(.waiting(session), Self.message(for: error))
        }
    }

    private func savedAdmission(for session: PilotSession) -> Admission? {
        guard let data = try? admissionStorage?.read(),
              let saved = try? JSONDecoder().decode(Admission.self, from: data),
              saved.identity == session.identity.id, saved.feed == "engineering" else { return nil }
        return saved
    }

    private func apply(_ result: Admitted) {
        if case .admitted(let session, let user) = result.phase,
           let data = try? JSONEncoder().encode(Admission(identity: session.identity.id, user: user, feed: "engineering")) {
            try? admissionStorage?.write(data)
        }
        phase = result.phase
        if case .admitted(let session, let user) = phase, result.message == nil {
            push?.admit(session, user: user.id)
        }
        errorMessage = result.message
        codeSentTo = nil
    }

    private func run<Value>(_ work: () async throws -> Value, apply: (Value) -> Void) async {
        guard !isBusy else { return }
        let version = operation
        isBusy = true
        errorMessage = nil
        do {
            let value = try await work()
            guard operation == version else { return }
            apply(value)
        } catch {
            guard operation == version else { return }
            if error as? PilotError == .signInRequired || error as? PilotError == .sessionChanged {
                try? admissionStorage?.write(nil)
                phase = .signedOut
                codeSentTo = nil
            } else if error as? PilotError == .accessDenied, let session = phase.session {
                try? admissionStorage?.write(nil)
                phase = .blocked(session)
            }
            errorMessage = Self.message(for: error)
        }
        if operation == version { isBusy = false }
    }

    private static func message(for error: Error) -> String {
        if let error = error as? PilotError { return error.localizedDescription }
        return "Couldn’t connect. Check your connection and try again."
    }
}

private extension Result where Failure == Error {
    init(_ work: () async throws -> Success) async {
        do { self = .success(try await work()) } catch { self = .failure(error) }
    }
}
