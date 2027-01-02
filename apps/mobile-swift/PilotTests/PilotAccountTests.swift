import XCTest
@testable import PilotCore

@MainActor
final class PilotAccountTests: XCTestCase {
    func testStartupDoesNotOfferLoginUntilStoredSessionHasBeenChecked() async throws {
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]), storage: MemoryCredentials())
        let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth))
        XCTAssertNotEqual(model.phase, .signedOut, "Unresolved startup must not display login")
        await model.restore()
        XCTAssertEqual(model.phase, .signedOut, "Show login once storage confirms there is no account")
    }

    func testReturningAccountOpensBeforeNetworkAndClosesIfAccessIsRevoked() async throws {
        let receipt = Data("{\"identity\":\"\(userA)\",\"feed\":\"engineering\",\"user\":{\"id\":\"\(userA)\",\"email\":\"pilot@example.com\",\"is_admin\":false}}".utf8)
        let admission = MemoryCredentials(data: receipt)
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]),
            storage: MemoryCredentials(data: try JSONEncoder().encode(testSession())))
        let transport = PausedTransport()
        let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth,
            transport: transport), admissionStorage: admission)
        let restore = Task { await model.restore() }
        await transport.waitForRequests(2)
        if case .admitted(_, let user) = model.phase {
            XCTAssertEqual(user.id, userA)
        } else { XCTFail("A verified returning account must open while the server is still pending") }
        await transport.respond("me", status: 403, body: "{\"error\":\"forbidden\"}")
        await transport.respond("feeds", body: verifiedEngineeringFeed)
        await restore.value
        guard case .blocked = model.phase else { return XCTFail("Server revocation must remove the reader") }
        XCTAssertNil(try admission.read())
    }

    /// Two requests, or a failure when the second never comes.
    private func bothRequests(_ transport: PausedTransport) async throws {
        for _ in 0..<200 where await transport.requests.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        let paths = await transport.requests.compactMap { $0.url?.lastPathComponent }
        struct NotTogether: Error {}
        XCTAssertEqual(paths.sorted(), ["feeds", "me"], "Both are sent before any reply")
        if paths.count != 2 { throw NotTogether() }
    }

    func testAccountAndFeedAreCheckedTogether() async throws {
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]),
            storage: MemoryCredentials(data: try JSONEncoder().encode(testSession())))
        let transport = PausedTransport()
        let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth, transport: transport))
        let restore = Task { await model.restore() }
        try await bothRequests(transport)
        await transport.respond("feeds", body: verifiedEngineeringFeed)
        await transport.respond("me", body: admittedUser)
        let feed = await restore.value
        XCTAssertEqual(feed, UUID(uuidString: "33333333-3333-3333-3333-333333333333"))
        guard case .admitted = model.phase else { return XCTFail("Both replies admit the account") }
    }

    func testInviteIsAskedForWhicheverReplyComesFirst() async throws {
        for order in [["me", "feeds"], ["feeds", "me"]] {
            let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]),
                storage: MemoryCredentials(data: try JSONEncoder().encode(testSession())))
            let transport = PausedTransport()
            let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth, transport: transport))
            let restore = Task { await model.restore() }
            try await bothRequests(transport)
            for path in order {
                await transport.respond(path, status: 403, body: path == "me" ? "{\"error\":\"invite_required\"}" : "{\"error\":\"forbidden\"}")
                try await Task.sleep(for: .milliseconds(20))
            }
            let feed = await restore.value
            XCTAssertNil(feed)
            guard case .needsInvite = model.phase else { return XCTFail("The account's own answer decides, \(order)") }
        }
    }

    func testRefusedRenewalAsksToSignInAgainOnce() async throws {
        for _ in 0..<20 { // The two requests can meet the refusal in either order.
            let authTransport = RecordingTransport([.response(400, "{}")])
            let auth = PilotAuthClient(configuration: .test, transport: authTransport,
                storage: MemoryCredentials(data: try JSONEncoder().encode(testSession())))
            let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth,
                transport: RecordingTransport([.response(401, "{}")], feeds: .response(401, "{}"))))
            await model.restore()
            XCTAssertEqual(model.phase, .signedOut)
            XCTAssertEqual(model.errorMessage, PilotError.signInRequired.localizedDescription)
            let renewals = await authTransport.requests.count
            XCTAssertEqual(renewals, 1)
        }
    }

    func testOfflineRestoreConfirmsNoFeed() async throws {
        let receipt = Data("{\"identity\":\"\(userA)\",\"feed\":\"engineering\",\"user\":{\"id\":\"\(userA)\",\"email\":\"pilot@example.com\",\"is_admin\":false}}".utf8)
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]),
            storage: MemoryCredentials(data: try JSONEncoder().encode(testSession())))
        let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth,
            transport: RecordingTransport([.response(503, "{}")], feeds: .ok(verifiedEngineeringFeed))), admissionStorage: MemoryCredentials(data: receipt))
        let feed = await model.restore()
        XCTAssertNil(feed)
        guard case .admitted = model.phase else { return XCTFail("Saved briefs stay readable") }
    }

    func testTheServiceIsConnectedWhileTheSignInRenews() async throws {
        let authTransport = PausedTransport()
        let auth = PilotAuthClient(configuration: .test, transport: authTransport,
            storage: MemoryCredentials(data: try JSONEncoder().encode(testSession(expiresAt: 1))))
        let transport = RecordingTransport([.ok("{}"), .ok(admittedUser)], feeds: .ok(verifiedEngineeringFeed))
        let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth, transport: transport))
        let restore = Task { await model.restore() }
        await authTransport.waitForRequests(1)
        for _ in 0..<100 where await transport.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let early = await transport.requests
        XCTAssertEqual(early.map { $0.url?.absoluteString }, ["https://api.example.com/healthz"])
        XCTAssertNil(early.first?.value(forHTTPHeaderField: "Authorization"), "The old sign-in is not sent")
        await authTransport.respond(0, body: sessionJSON(access: "renewed"))
        await restore.value
        guard case .admitted = model.phase else { return XCTFail("The renewed sign-in opens the account") }
    }

    func testStartupNeverOpensAnotherIdentityOrAnUnverifiedReceipt() async throws {
        for receipt in [
            "{\"identity\":\"\(userB)\",\"feed\":\"engineering\",\"user\":{\"id\":\"\(userB)\",\"email\":\"other@example.com\",\"is_admin\":false}}",
            "{\"identity\":\"\(userA)\",\"user\":{\"id\":\"\(userA)\",\"email\":\"pilot@example.com\",\"is_admin\":false}}"
        ] {
            let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]),
                storage: MemoryCredentials(data: try JSONEncoder().encode(testSession())))
            let transport = PausedTransport()
            let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth,
                transport: transport), admissionStorage: MemoryCredentials(data: Data(receipt.utf8)))
            let restore = Task { await model.restore() }
            await transport.waitForRequests(2)
            if case .admitted = model.phase { XCTFail("Unverified or unrelated receipt must not open saved articles") }
            await transport.respond("me", status: 503)
            await transport.respond("feeds", status: 503)
            await restore.value
            guard case .waiting = model.phase else { return XCTFail("Keep unverified accounts outside the reader") }
        }
    }

    func testExistingSessionNeedsInviteAndCanRetryAnInvalidCode() async throws {
        let store = MemoryCredentials(data: try JSONEncoder().encode(testSession()))
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]), storage: store)
        let api = PilotAPIClient(configuration: .test, auth: auth, transport: RecordingTransport([
            .response(403, "{\"error\":\"invite_required\"}"),
            .response(422, "{\"error\":\"bad_request\"}"),
            .response(201, "{\"id\":\"\(userA)\",\"email\":\"pilot@example.com\",\"is_admin\":false}")
        ], feeds: .ok(verifiedEngineeringFeed)))
        let model = PilotAccountModel(auth: auth, api: api)
        await model.restore()
        guard case .needsInvite = model.phase else { return XCTFail("Show invite entry") }
        await model.acceptInvite("bad")
        guard case .needsInvite = model.phase else { return XCTFail("Keep invite entry for retry") }
        XCTAssertEqual(model.errorMessage, PilotError.invalidInvite.localizedDescription)
        await model.acceptInvite("good")
        guard case .admitted(_, let user) = model.phase else { return XCTFail("Valid invite admits account") }
        XCTAssertEqual(user.email, "pilot@example.com")
        XCTAssertNil(model.errorMessage)
    }

    func testAPIOutageAfterSignInDoesNotLookLikeSuccessfulAdmission() async throws {
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([.ok(sessionJSON())]), storage: MemoryCredentials())
        let api = PilotAPIClient(configuration: .test, auth: auth, transport: RecordingTransport([.response(503, "{}")], feeds: .response(503, "{}")))
        let model = PilotAccountModel(auth: auth, api: api)
        await model.verifyCode(email: "pilot@example.com", code: "123456")
        guard case .waiting = model.phase else { return XCTFail("Keep authenticated session but do not admit") }
    }

    func testDisabledAccountCannotEnterAnotherInvite() async throws {
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]),
            storage: MemoryCredentials(data: try JSONEncoder().encode(testSession())))
        let api = PilotAPIClient(configuration: .test, auth: auth, transport: RecordingTransport([.response(403, "{\"error\":\"forbidden\"}")], feeds: .response(403, "{\"error\":\"forbidden\"}")))
        let model = PilotAccountModel(auth: auth, api: api)
        await model.restore()
        guard case .blocked = model.phase else { return XCTFail("Disabled account must not receive invitation prompt") }
    }

    func testLogoutDuringAdmissionDiscardsLateReplyAndOldAccount() async throws {
        let store = MemoryCredentials(data: try JSONEncoder().encode(testSession()))
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([.failure(URLError(.notConnectedToInternet))]), storage: store)
        let transport = PausedTransport()
        let api = PilotAPIClient(configuration: .test, auth: auth, transport: transport)
        let model = PilotAccountModel(auth: auth, api: api)
        let restore = Task { await model.restore() }
        await transport.waitForRequests(2)
        await model.signOut()
        await transport.respond("me", body: "{\"id\":\"\(userA)\",\"email\":\"pilot@example.com\",\"is_admin\":true}")
        await transport.respond("feeds", body: verifiedEngineeringFeed)
        await restore.value
        XCTAssertEqual(model.phase, .signedOut)
        XCTAssertNil(try store.read())
        XCTAssertNil(model.codeSentTo)
        XCTAssertFalse(model.isBusy)
    }
    func testAppleCallbackFromBeforeLogoutCannotSignBackIn() async throws {
        let transport = RecordingTransport([.ok(sessionJSON())])
        let store = MemoryCredentials()
        let auth = PilotAuthClient(configuration: .test, transport: transport, storage: store)
        let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth, transport: RecordingTransport([])))
        await model.restore()
        let attempt = try XCTUnwrap(model.beginAppleSignIn())
        XCTAssertTrue(model.isBusy)
        await model.signOut()
        await model.completeAppleSignIn(idToken: "late-apple-token", nonce: "nonce", attempt: attempt)
        XCTAssertEqual(model.phase, .signedOut)
        XCTAssertNil(try store.read())
        let requests = await transport.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testApplePromptSerializesAllWindowsUntilCancelled() async throws {
        let transport = RecordingTransport([.ok("{}")])
        let auth = PilotAuthClient(configuration: .test, transport: transport, storage: MemoryCredentials())
        let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth, transport: RecordingTransport([])))
        await model.restore()
        let attempt = try XCTUnwrap(model.beginAppleSignIn())
        XCTAssertNil(model.beginAppleSignIn())
        await model.sendCode(email: "pilot@example.com")
        let requestsDuringPrompt = await transport.requests
        XCTAssertTrue(requestsDuringPrompt.isEmpty)
        await model.completeAppleSignIn(idToken: nil, nonce: nil, attempt: attempt, cancelled: true)
        XCTAssertFalse(model.isBusy)
        XCTAssertNil(model.errorMessage)
        await model.sendCode(email: "pilot@example.com")
        let requestsAfterCancel = await transport.requests
        XCTAssertEqual(requestsAfterCancel.count, 1)
    }

    func testOfflineRestartRequiresPriorAdmissionForTheSameIdentity() async throws {
        let credentials = MemoryCredentials(data: try JSONEncoder().encode(testSession()))
        let admission = MemoryCredentials()
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]), storage: credentials)
        let userJSON = "{\"id\":\"\(userA)\",\"email\":\"pilot@example.com\",\"is_admin\":true}"
        let first = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth,
            transport: RecordingTransport([.ok(userJSON)], feeds: .ok(verifiedEngineeringFeed))), admissionStorage: admission)
        await first.restore()
        XCTAssertNotNil(try admission.read())
        let offline = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth,
            transport: RecordingTransport([.failure(URLError(.notConnectedToInternet))], feeds: .failure(URLError(.notConnectedToInternet)))),
            admissionStorage: admission)
        await offline.restore()
        if case .admitted(_, let user) = offline.phase { XCTAssertEqual(user.id, userA) }
        else { XCTFail("Previously admitted identity can read its saved data offline") }
        let b = PilotCredentials(accessToken: "b", refreshToken: "b", expiresAt: 4102444800,
            identity: PilotIdentity(id: userB, email: "b@example.com"))
        let otherAuth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]), storage: MemoryCredentials(data: try JSONEncoder().encode(b)))
        let other = PilotAccountModel(auth: otherAuth, api: PilotAPIClient(configuration: .test, auth: otherAuth,
            transport: RecordingTransport([.failure(URLError(.notConnectedToInternet))], feeds: .failure(URLError(.notConnectedToInternet)))),
            admissionStorage: admission)
        await other.restore()
        guard case .waiting = other.phase else { return XCTFail("Never reuse another identity's admission") }
    }

    func testServerDenialClearsOfflineAdmission() async throws {
        let receipt = Data("{\"identity\":\"\(userA)\",\"user\":{\"id\":\"\(userA)\",\"email\":\"pilot@example.com\",\"is_admin\":false}}".utf8)
        let admission = MemoryCredentials(data: receipt)
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]), storage: MemoryCredentials(data: try JSONEncoder().encode(testSession())))
        let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth,
            transport: RecordingTransport([.response(403, "{\"error\":\"forbidden\"}")], feeds: .response(403, "{\"error\":\"forbidden\"}"))), admissionStorage: admission)
        await model.restore()
        guard case .blocked = model.phase else { return XCTFail("Block denied account") }
        XCTAssertNil(try admission.read())
    }

    func testExplicitLogoutClearsOfflineAdmissionAsWellAsCredentials() async throws {
        let admission = MemoryCredentials(data: Data("saved admission".utf8))
        let credentials = MemoryCredentials(data: try JSONEncoder().encode(testSession()))
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([.failure(URLError(.notConnectedToInternet))]), storage: credentials)
        let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth, transport: RecordingTransport([])), admissionStorage: admission)
        await model.signOut()
        XCTAssertEqual(model.phase, .signedOut)
        XCTAssertNil(try admission.read())
        XCTAssertNil(try credentials.read())
    }

    func testReaderRevocationCannotBeUndoneByAnInFlightAdmissionRefresh() async throws {
        let admission = MemoryCredentials()
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]),
            storage: MemoryCredentials(data: try JSONEncoder().encode(testSession())))
        let transport = PausedTransport()
        let model = PilotAccountModel(auth: auth,
            api: PilotAPIClient(configuration: .test, auth: auth, transport: transport), admissionStorage: admission)
        let userJSON = "{\"id\":\"\(userA)\",\"email\":\"pilot@example.com\",\"is_admin\":true}"
        let initial = Task { await model.restore() }
        await transport.waitForRequests(2)
        await transport.respond("me", body: userJSON)
        await transport.respond("feeds", body: verifiedEngineeringFeed)
        await initial.value
        let session = try XCTUnwrap(model.phase.session)
        let refresh = Task { await model.restore() }
        await transport.waitForRequests(4)
        model.readerFailed(.accessDenied, session: session)
        await transport.respond("me", body: userJSON)
        await transport.respond("feeds", body: verifiedEngineeringFeed)
        await refresh.value
        XCTAssertEqual(model.phase, .blocked(session))
        XCTAssertNil(try admission.read())
        XCTAssertFalse(model.isBusy)
    }

    func testMembershipDenialNeedsFreshConfirmationBeforeReadmissionAndAfterRestart() async throws {
        let credentials = MemoryCredentials(data: try JSONEncoder().encode(testSession()))
        let admission = MemoryCredentials()
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]), storage: credentials)
        let transport = MembershipTransport()
        let api = PilotAPIClient(configuration: .test, auth: auth, transport: transport)
        let first = PilotAccountModel(auth: auth, api: api, admissionStorage: admission)
        await first.restore()
        guard case .admitted(let session, _) = first.phase else { return XCTFail("Initial membership admits") }
        first.readerFailed(.accessDenied, session: session)
        XCTAssertNil(try admission.read())
        await transport.setMembershipAvailable(false)
        await first.restore()
        if case .admitted = first.phase { XCTFail("Account existence does not restore revoked membership") }
        XCTAssertNil(try admission.read())
        let restartedAuth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]), storage: credentials)
        let restarted = PilotAccountModel(auth: restartedAuth,
            api: PilotAPIClient(configuration: .test, auth: restartedAuth, transport: transport), admissionStorage: admission)
        await restarted.restore()
        if case .admitted = restarted.phase { XCTFail("Restart must not restore denied membership during an outage") }
        XCTAssertNil(try admission.read())
        await transport.setMembershipAvailable(true)
        await restarted.restore()
        guard case .admitted = restarted.phase else { return XCTFail("Fresh membership can restore access") }
        XCTAssertNotNil(try admission.read())
    }

    func testInviteRetryCannotBypassMissingMembership() async throws {
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]),
            storage: MemoryCredentials(data: try JSONEncoder().encode(testSession())))
        let admission = MemoryCredentials()
        let api = PilotAPIClient(configuration: .test, auth: auth, transport: RecordingTransport([
            .response(403, "{\"error\":\"invite_required\"}"),
            .ok("{\"id\":\"\(userA)\",\"email\":\"pilot@example.com\",\"is_admin\":false}")
        ], feeds: .ok("[]")))
        let model = PilotAccountModel(auth: auth, api: api, admissionStorage: admission)
        await model.restore()
        await model.acceptInvite("already-registered")
        guard case .blocked = model.phase else { return XCTFail("Existing signup record does not prove membership") }
        XCTAssertNil(try admission.read())
    }

    func testUnverifiedLegacyAdmissionReceiptCannotUnlockOfflineReader() async throws {
        let receipt = Data("{\"identity\":\"\(userA)\",\"user\":{\"id\":\"\(userA)\",\"email\":\"pilot@example.com\",\"is_admin\":false}}".utf8)
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]),
            storage: MemoryCredentials(data: try JSONEncoder().encode(testSession())))
        let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth,
            transport: RecordingTransport([.response(503, "{}")], feeds: .response(503, "{}"))), admissionStorage: MemoryCredentials(data: receipt))
        await model.restore()
        guard case .waiting = model.phase else { return XCTFail("Require one verified feed admission before offline reading") }
    }

    func testRefreshRejectionAndUnexpectedStatusNeverBecomeOfflineAdmission() async throws {
        for status in [403, 302, 404] {
            let receipt = Data("{\"identity\":\"\(userA)\",\"feed\":\"engineering\",\"user\":{\"id\":\"\(userA)\",\"email\":\"pilot@example.com\",\"is_admin\":false}}".utf8)
            let admission = MemoryCredentials(data: receipt)
            let credentials = MemoryCredentials(data: try JSONEncoder().encode(testSession(expiresAt: 1)))
            let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([.response(status, "{}")]), storage: credentials)
            let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth,
                transport: RecordingTransport([])), admissionStorage: admission)
            await model.restore()
            if case .admitted = model.phase { XCTFail("HTTP \(status) is not an outage") }
            if status == 403 {
                XCTAssertEqual(model.phase, .signedOut)
                XCTAssertNil(try credentials.read())
                XCTAssertNil(try admission.read())
                XCTAssertEqual(model.errorMessage, PilotError.signInRequired.localizedDescription)
            } else { XCTAssertEqual(model.errorMessage, PilotError.invalidResponse.localizedDescription) }
        }
    }

    func testDeletingAnAccountRemovesServerDataThenTheSignInAndSignsOut() async throws {
        let store = MemoryCredentials(data: try JSONEncoder().encode(testSession()))
        let admission = MemoryCredentials()
        let authTransport = RecordingTransport([.response(204, ""), .response(403, "{}")])
        let auth = PilotAuthClient(configuration: .test, transport: authTransport, storage: store)
        let apiTransport = RecordingTransport([.ok(admittedUser), .response(204, "")], feeds: .ok(verifiedEngineeringFeed))
        let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth, transport: apiTransport),
            admissionStorage: admission)
        await model.restore()
        let deleted = await model.deleteAccount()
        XCTAssertTrue(deleted)
        XCTAssertEqual(model.phase, .signedOut)
        XCTAssertNil(try store.read())
        XCTAssertNil(try admission.read())
        let apiRequest = await apiTransport.requests.last
        XCTAssertEqual(apiRequest?.httpMethod, "DELETE")
        XCTAssertEqual(apiRequest?.url?.absoluteString, "https://api.example.com/v1/me")
        let authRequest = await authTransport.firstRequest()
        XCTAssertEqual(authRequest?.url?.absoluteString, "https://auth.example.com/rest/v1/rpc/delete_own_account")
        XCTAssertEqual(authRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer access-a")
    }

    func testFailedDeletionKeepsTheSessionSoItCanBeRetried() async throws {
        let store = MemoryCredentials(data: try JSONEncoder().encode(testSession()))
        let authTransport = RecordingTransport([.response(404, "{}"), .response(204, ""), .ok("{}")])
        let auth = PilotAuthClient(configuration: .test, transport: authTransport, storage: store)
        let api = PilotAPIClient(configuration: .test, auth: auth, transport: RecordingTransport([
            .response(403, "{\"error\":\"invite_required\"}"), .response(503, "{}"), .response(204, ""), .response(204, "")
        ], feeds: .response(403, "{\"error\":\"invite_required\"}")))
        let model = PilotAccountModel(auth: auth, api: api)
        await model.restore()
        // First the API is down, then the sign-in record can't be removed.
        for _ in 0..<2 {
            let deleted = await model.deleteAccount()
            XCTAssertFalse(deleted)
            XCTAssertNotNil(try store.read())
            XCTAssertEqual(model.errorMessage, PilotError.unavailable.localizedDescription)
            XCTAssertFalse(model.isBusy)
        }
        let deleted = await model.deleteAccount()
        XCTAssertTrue(deleted, "A person without an invitation can delete their sign-in too")
        XCTAssertEqual(model.phase, .signedOut)
    }

    func testReaderDenialDuringDeletionCannotStrandTheAccount() async throws {
        let store = MemoryCredentials(data: try JSONEncoder().encode(testSession()))
        let hook = DeletionHook()
        let auth = PilotAuthClient(configuration: .test, transport: hook, storage: store)
        let api = PilotAPIClient(configuration: .test, auth: auth, transport: RecordingTransport([
            .ok(admittedUser), .response(204, "")
        ], feeds: .ok(verifiedEngineeringFeed)))
        let model = PilotAccountModel(auth: auth, api: api)
        await model.restore()
        let session = try XCTUnwrap(model.phase.session)
        hook.duringDeletion = { model.readerFailed(.inviteRequired, session: session) }
        let deleted = await model.deleteAccount()
        XCTAssertTrue(deleted)
        XCTAssertEqual(model.phase, .signedOut)
        XCTAssertNil(try store.read())
    }

    func testReaderDenialThenFailedDeletionLeavesARetryOutsideTheReader() async throws {
        let store = MemoryCredentials(data: try JSONEncoder().encode(testSession()))
        let hook = DeletionHook()
        hook.deletionStatus = 503
        let auth = PilotAuthClient(configuration: .test, transport: hook, storage: store)
        let api = PilotAPIClient(configuration: .test, auth: auth, transport: RecordingTransport([
            .ok(admittedUser), .response(204, ""), .response(204, "")
        ], feeds: .ok(verifiedEngineeringFeed)))
        let model = PilotAccountModel(auth: auth, api: api)
        await model.restore()
        let session = try XCTUnwrap(model.phase.session)
        hook.duringDeletion = { model.readerFailed(.inviteRequired, session: session) }
        let failed = await model.deleteAccount()
        XCTAssertFalse(failed)
        XCTAssertEqual(model.phase, .blocked(session))
        XCTAssertEqual(model.errorMessage, PilotError.unavailable.localizedDescription)
        hook.deletionStatus = 204
        let deleted = await model.deleteAccount()
        XCTAssertTrue(deleted)
        XCTAssertEqual(model.phase, .signedOut)
    }

    func testSignOutCannotInterruptADeletion() async throws {
        let store = MemoryCredentials(data: try JSONEncoder().encode(testSession()))
        let hook = DeletionHook()
        hook.deletionStatus = 503
        let auth = PilotAuthClient(configuration: .test, transport: hook, storage: store)
        let api = PilotAPIClient(configuration: .test, auth: auth, transport: RecordingTransport([
            .response(403, "{\"error\":\"invite_required\"}"), .response(204, "")
        ], feeds: .response(403, "{\"error\":\"invite_required\"}")))
        let model = PilotAccountModel(auth: auth, api: api)
        await model.restore()
        hook.duringDeletion = { await model.signOut() }
        let deleted = await model.deleteAccount()
        XCTAssertFalse(deleted)
        XCTAssertNotNil(try store.read(), "The sign-in is still needed to finish deleting")
        XCTAssertNotNil(model.phase.session, "A failed deletion stays visible and can be retried")
        XCTAssertEqual(model.errorMessage, PilotError.unavailable.localizedDescription)
    }

    func testDeletionForgetsOnlyThisAccountsPushBinding() async throws {
        for owner in [userA, userB] {
            let journal = MemoryCredentials(data: Data("{\"identity\":\"\(owner)\",\"user\":\"\(owner)\",\"enabled\":false,\"token\":\"ab\"}".utf8))
            let auth = PilotAuthClient(configuration: .test, transport: DeletionHook(),
                storage: MemoryCredentials(data: try JSONEncoder().encode(testSession())))
            let api = PilotAPIClient(configuration: .test, auth: auth, transport: DeviceCleanupFails())
            let push = PilotPushModel(api: api, journal: journal, receiptDirectory: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString), environment: "sandbox", version: "1", authorization: { _ in false },
                register: {}, unregister: {})
            let model = PilotAccountModel(auth: auth, api: api, push: push)
            await model.restore()
            let deleted = await model.deleteAccount()
            XCTAssertTrue(deleted)
            XCTAssertEqual(try journal.read() == nil, owner == userA)
        }
    }

    func testAdminCreatesAnInviteThroughTheAdminRoute() async throws {
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]),
            storage: MemoryCredentials(data: try JSONEncoder().encode(testSession())))
        let transport = RecordingTransport([.ok(admittedUser),
            .response(201, "{\"code\":\"ABCD2345EFGH\",\"max_uses\":5,\"used_count\":0,\"expires_at\":null}")], feeds: .ok(verifiedEngineeringFeed))
        let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth, transport: transport))
        await model.restore()
        let code = try await model.createInvite(people: 5)
        XCTAssertEqual(code, "ABCD2345EFGH")
        let recorded = await transport.requests.last
        let request = try XCTUnwrap(recorded)
        XCTAssertEqual(request.url?.absoluteString, "https://api.example.com/admin/invites")
        XCTAssertEqual(try body(request) as? [String: Int], ["max_uses": 5, "expires_in_days": 90])
    }

    func testAdminSendsATestAlertThroughTheAdminRoute() async throws {
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]),
            storage: MemoryCredentials(data: try JSONEncoder().encode(testSession())))
        let transport = RecordingTransport([.ok(admittedUser), .ok("{\"phones\":[null,\"APNs 403 BadKey\"],\"last_alert\":{\"date\":\"2027-01-02\",\"state\":\"sent\",\"reason\":null,\"at\":\"2027-01-02T06:14:03Z\"}}")],
            feeds: .ok(verifiedEngineeringFeed))
        let model = PilotAccountModel(auth: auth, api: PilotAPIClient(configuration: .test, auth: auth, transport: transport))
        await model.restore()
        let report = try await model.sendTestAlert()
        XCTAssertEqual(report.test, "Apple accepted it for 1 phone.\nNot sent: APNs 403 BadKey.")
        XCTAssertEqual(report.lastDaily(timeZone: .gmt), "Last daily alert, for 2027-01-02: Apple accepted it at 06:14.")
        let request = await transport.requests.last
        XCTAssertEqual(request?.url?.absoluteString, "https://api.example.com/admin/push-test")
        XCTAssertEqual(request?.httpMethod, "POST")
    }

    func testTheAlertReportSaysWhyNothingArrived() {
        func report(_ state: String, _ reason: String?) -> PilotAlertReport {
            PilotAlertReport(phones: [], last_alert: .init(date: "2027-01-02", state: state, reason: reason, at: "2027-01-02T06:14:03Z"))
        }
        XCTAssertEqual(report("sent", nil).test, "No phone is set up for alerts. Turn on Daily brief alerts first.")
        for (state, reason, text) in [("skipped", "no_device", "not sent, no phone was set up"), ("skipped", "preference_off", "not sent, alerts were off"),
            ("skipped", "expired", "not sent, expired"), ("failed", "APNs 400", "not sent, APNs 400"), ("pending", nil, "waiting to be sent"),
            ("pending", "send timed out", "trying again, send timed out")] as [(String, String?, String)] {
            XCTAssertEqual(report(state, reason).lastDaily(), "Last daily alert, for 2027-01-02: \(text).")
        }
        XCTAssertEqual(PilotAlertReport(phones: [nil, nil], last_alert: nil).test, "Apple accepted it for 2 phones.")
        XCTAssertEqual(PilotAlertReport(phones: [nil], last_alert: nil).lastDaily(), "No daily alert has been queued yet.")
    }

}

@MainActor
private final class DeletionHook: PilotTransport {
    var duringDeletion: (() async -> Void)?
    var deletionStatus = 204
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        guard request.url?.lastPathComponent == "delete_own_account" else { return (Data(), 204) }
        await duringDeletion?()
        return (Data(), deletionStatus)
    }
}

private struct DeviceCleanupFails: PilotTransport {
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        switch (request.httpMethod, request.url?.lastPathComponent) {
        case (_, "devices"): return (Data("{}".utf8), 503)
        case ("DELETE", _): return (Data(), 204)
        case (_, "feeds"): return (Data(verifiedEngineeringFeed.utf8), 200)
        default: return (Data(admittedUser.utf8), 200)
        }
    }
}

private let admittedUser = "{\"id\":\"\(userA)\",\"email\":\"pilot@example.com\",\"is_admin\":true}"


private actor MembershipTransport: PilotTransport {
    private var available = true
    func setMembershipAvailable(_ value: Bool) { available = value }
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        if request.url?.lastPathComponent == "me" {
            return (Data("{\"id\":\"\(userA)\",\"email\":\"pilot@example.com\",\"is_admin\":false}".utf8), 200)
        }
        guard request.url?.lastPathComponent == "feeds" else { throw PilotError.invalidResponse }
        if !available { return (Data("{}".utf8), 503) }
        return (Data(verifiedEngineeringFeed.utf8), 200)
    }
}
