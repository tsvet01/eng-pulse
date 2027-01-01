import Foundation
import XCTest
@testable import PilotCore

@MainActor
final class PilotPushTests: XCTestCase {
    let token = Data(repeating: 0xab, count: 32)
    let wire = String(repeating: "ab", count: 32)
    let digest = "271a413bd339c5709fdceaec41f14f11e9fbfb5042d72d331c65f32b284cd09a"
    var root: URL!
    override func setUp() async throws { root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func fixture(_ transport: any PilotTransport, journal: MemoryCredentials = MemoryCredentials(),
                         granted: Bool = true, register: @escaping () -> Void = {}, authorization: ((Bool) async throws -> Bool)? = nil) async throws -> (PilotPushModel, PilotSession) {
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([]),
            storage: MemoryCredentials(data: try JSONEncoder().encode(testSession())))
        let api = PilotAPIClient(configuration: .test, auth: auth, transport: transport)
        let session = try await auth.currentSession()
        return (PilotPushModel(api: api, journal: journal, receiptDirectory: root, environment: "sandbox", version: "7.1",
            authorization: authorization ?? { _ in granted }, register: register, unregister: {}), try XCTUnwrap(session))
    }

    func testOnlyAdminsSeePushWhileItIsBeingTested() {
        for isAdmin in [true, false] {
            XCTAssertEqual(PilotUser(id: userA, email: "pilot@example.com", isAdmin: isAdmin).canUsePush, isAdmin)
        }
    }

    func testOnlyExplicitAuthorizedAdmissionRegistersAndWritesFingerprint() async throws {
        let transport = RecordingTransport([.response(204, "")])
        let (model, session) = try await fixture(transport)
        await model.enable()
        await model.received(token)
        model.admit(session, user: userB)
        await model.received(token)
        let early = await transport.requests
        XCTAssertTrue(early.isEmpty)
        XCTAssertFalse(model.canPresent(feed: "pilot-test"))

        await model.enable()
        await model.received(token)
        let sent = await transport.requests
        let request = try XCTUnwrap(sent.first)
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertEqual(request.url?.path, "/v1/devices")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access-a")
        XCTAssertEqual(try body(request) as? [String: String],
                       ["platform":"ios", "environment":"sandbox", "token":wire, "app_version":"7.1"])
        let receipt = try JSONDecoder().decode([String:String].self, from: Data(contentsOf: root.appendingPathComponent("confirmed.json")))
        XCTAssertEqual(receipt, ["user_id":userB.uuidString.lowercased(), "token_sha256":digest, "environment":"sandbox"])
        XCTAssertTrue(model.canPresent(feed: "pilot-test"))
        XCTAssertFalse(model.canPresent(feed: "engineering"))
    }

    func testConfirmedBannerSurvivesForegroundRefreshUntilTokenActuallyChanges() async throws {
        let transport = PausedTransport()
        let checking = expectation(description: "Rechecking system permission")
        var permission: CheckedContinuation<Bool, Never>?
        let (model, session) = try await fixture(transport) { prompt in
            if prompt { return true }
            return await withCheckedContinuation { permission = $0; checking.fulfill() }
        }
        model.admit(session, user: userA)
        await model.enable()
        let initial = Task { await model.received(token) }
        await transport.waitForRequests(1)
        await transport.respond(0, status: 204)
        await initial.value

        model.admit(session, user: userA)
        await fulfillment(of: [checking], timeout: 2)
        XCTAssertTrue(model.canPresent(feed: "pilot-test"))
        permission?.resume(returning: true)
        await model.finishCleanup()
        XCTAssertTrue(model.canPresent(feed: "pilot-test"))
        let same = Task { await model.received(token) }
        await transport.waitForRequests(2)
        XCTAssertTrue(model.canPresent(feed: "pilot-test"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("confirmed.json").path))
        await transport.respond(1, status: 204)
        await same.value

        let rotated = Task { await model.received(Data(repeating: 0xcd, count: 32)) }
        await transport.waitForRequests(3)
        XCTAssertFalse(model.canPresent(feed: "pilot-test"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("confirmed.json").path))
        await transport.respond(2, status: 204)
        await transport.waitForRequests(4)
        await transport.respond(3, status: 204)
        await rotated.value
        XCTAssertTrue(model.canPresent(feed: "pilot-test"))
    }

    func testDeniedPermissionCannotBindEvenIfAppleProvidesToken() async throws {
        let transport = RecordingTransport([])
        let (model, session) = try await fixture(transport, granted: false)
        model.admit(session, user: userA)
        await model.enable()
        await model.received(token)
        let sent = await transport.requests
        XCTAssertTrue(sent.isEmpty)
        XCTAssertFalse(model.canPresent(feed: "pilot-test"))
    }

    func testRotationCleansOldBindingBeforeReplacingItAndLogoutRemovesNewToken() async throws {
        let transport = RecordingTransport(Array(repeating: .response(204, ""), count: 4))
        let (model, session) = try await fixture(transport)
        model.admit(session, user: userA)
        await model.enable()
        await model.received(token)
        await model.received(Data(repeating: 0xcd, count: 32))
        model.leave()
        await model.finishCleanup()
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["PUT", "DELETE", "PUT", "DELETE"])
        XCTAssertEqual(try requests.map { try body($0)["token"] as? String }, [wire, wire, String(repeating:"cd",count:32), String(repeating:"cd",count:32)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("confirmed.json").path))
        XCTAssertFalse(model.canPresent(feed: "pilot-test"))
    }

    func testLostPutResponseAndFailedLogoutCannotTransferBindingToAnotherUser() async throws {
        let journal = MemoryCredentials()
        let transport = RecordingTransport([.failure(URLError(.timedOut)), .failure(URLError(.notConnectedToInternet))])
        let (model, session) = try await fixture(transport, journal: journal)
        model.admit(session, user: userA)
        await model.enable()
        await model.received(token)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("confirmed.json").path))
        model.leave()
        await model.finishCleanup()
        let secondTransport = RecordingTransport([])
        let (other, nextSession) = try await fixture(secondTransport, journal: journal)
        other.admit(nextSession, user: userB)
        await other.enable()
        await other.received(token)
        let wrongOwner = await secondTransport.requests
        XCTAssertTrue(wrongOwner.isEmpty)
        let recoveryTransport = RecordingTransport([.response(204, "")])
        let (restored, newSession) = try await fixture(recoveryTransport, journal: journal)
        restored.admit(newSession, user: userA)
        await restored.finishCleanup()
        let recovery = await recoveryTransport.requests
        XCTAssertEqual(recovery.map(\.httpMethod), ["DELETE"])
        XCTAssertEqual(try recovery.map { try body($0)["token"] as? String }, [wire])
        XCTAssertNil(try journal.read())
    }

    func testSameAdmittedOwnerRestoresConsentButRequiresFreshAppleToken() async throws {
        let journal = MemoryCredentials()
        let first = RecordingTransport([.response(204, "")])
        let (original, session) = try await fixture(first, journal: journal)
        original.admit(session, user: userB)
        await original.enable()
        await original.received(token)
        let transport = RecordingTransport([.response(204, "")])
        let (restarted, restoredSession) = try await fixture(transport, journal: journal)
        restarted.admit(restoredSession, user: userB)
        await restarted.finishCleanup()
        let early = await transport.requests
        XCTAssertTrue(early.isEmpty)
        XCTAssertFalse(restarted.canPresent(feed: "pilot-test"))
        await restarted.received(token)
        let renewed = await transport.requests
        XCTAssertEqual(renewed.map(\.httpMethod), ["PUT"])
        XCTAssertTrue(restarted.canPresent(feed: "pilot-test"))
    }

    func testOfflineCachedAdmissionCannotRegisterUntilMembershipIsVerifiedAndLogoutCleansWhileAuthenticated() async throws {
        let credentials = MemoryCredentials(data: try JSONEncoder().encode(testSession()))
        let auth = PilotAuthClient(configuration: .test, transport: RecordingTransport([.response(200, "")]), storage: credentials)
        let cached = Data("{\"identity\":\"\(userA)\",\"feed\":\"engineering\",\"user\":{\"id\":\"\(userB)\",\"email\":\"pilot@example.com\",\"is_admin\":false}}".utf8)
        let transport = RecordingTransport([.failure(URLError(.notConnectedToInternet)),
            .ok("{\"id\":\"\(userB)\",\"email\":\"pilot@example.com\",\"is_admin\":false}"),
            .response(204,""), .response(204,"")], feeds: .ok(verifiedEngineeringFeed))
        let api = PilotAPIClient(configuration: .test, auth: auth, transport: transport)
        let push = PilotPushModel(api: api, journal: MemoryCredentials(), receiptDirectory: root, environment: "sandbox",
            version: "1", authorization: { _ in true }, register: {}, unregister: {})
        let account = PilotAccountModel(auth: auth, api: api, admissionStorage: MemoryCredentials(data: cached), push: push)
        await account.restore()
        guard case .admitted = account.phase else { return XCTFail("Offline reader should remain available") }
        await push.enable()
        await push.received(token)
        XCTAssertEqual(push.status, .unavailable)
        await account.restore()
        await push.enable()
        await push.received(token)
        await account.signOut()
        let requests = await transport.requests.filter { $0.url?.path == "/v1/devices" }
        XCTAssertEqual(requests.map(\.httpMethod), ["PUT", "DELETE"])
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Authorization") }, ["Bearer access-a", "Bearer access-a"])
        XCTAssertNil(try credentials.read())
    }

    func testCleanupFailureForOldSessionDoesNotRevokeNewSession() async throws {
        let transport = PausedTransport()
        let (model, first) = try await fixture(transport)
        model.admit(first, user: userA)
        await model.enable()
        let upload = Task { await model.received(token) }
        await transport.waitForRequests(1)
        await transport.respond(0, status: 204)
        await upload.value
        var revoked = [UUID]()
        model.onAccessFailure = { _, session in revoked.append(session.id) }
        let replacement = PilotSession(id: UUID(), identity: PilotIdentity(id: userB, email: "next@example.com"))
        model.admit(replacement, user: userB)
        await transport.waitForRequests(2)
        await transport.respond(1, status: 403)
        await model.finishCleanup()
        XCTAssertTrue(revoked.isEmpty)
        XCTAssertFalse(model.canPresent(feed: "pilot-test"))
    }

    func testRevokedSystemPermissionDisablesSavedBindingWithoutPromptingAgain() async throws {
        let journal = MemoryCredentials()
        let first = RecordingTransport([.response(204, "")])
        let (original, session) = try await fixture(first, journal: journal)
        original.admit(session, user: userB)
        await original.enable()
        await original.received(token)
        let transport = RecordingTransport([.response(204, "")])
        let (restored, newSession) = try await fixture(transport, journal: journal, granted: false)
        restored.admit(newSession, user: userB)
        await restored.finishCleanup()
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["DELETE"])
        XCTAssertEqual(restored.status, .denied)
        XCTAssertNil(try journal.read())
        XCTAssertFalse(restored.canPresent(feed: "pilot-test"))
    }

    func testLogoutWaitsForInFlightPutBeforeDeleteAndSuppressesLateReceipt() async throws {
        let transport = PausedTransport()
        let (model, session) = try await fixture(transport)
        model.admit(session, user: userA)
        await model.enable()
        let uploading = Task { await model.received(token) }
        await transport.waitForRequests(1)
        model.leave()
        XCTAssertFalse(model.canPresent(feed: "pilot-test"))
        await transport.respond(0, status: 204)
        await transport.waitForRequests(2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("confirmed.json").path))
        await transport.respond(1, status: 204)
        await uploading.value
        await model.finishCleanup()
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["PUT", "DELETE"])
    }

    func testEnvironmentComesFromProvisioningEntitlementAndDoesNotGuessOnMalformedProfiles() throws {
        for (entitlement, expected) in [("development","sandbox"), ("production","production")] {
            let plist = try PropertyListSerialization.data(fromPropertyList: ["Entitlements":["aps-environment":entitlement]],
                format: .xml, options: 0)
            XCTAssertEqual(PilotPushEnvironment.resolve(profile: Data([0xff]) + plist + Data([0xfe]), storeReceipt: false), expected)
        }
        XCTAssertNil(PilotPushEnvironment.resolve(profile: Data("not a profile".utf8), storeReceipt: true))
        XCTAssertNil(PilotPushEnvironment.resolve(profile: nil, storeReceipt: false))
        XCTAssertEqual(PilotPushEnvironment.resolve(profile: nil, storeReceipt: true), "production")
    }

    private func preferenceFixture(_ transport: any PilotTransport, authTransport: any PilotTransport = RecordingTransport([])) async throws -> (PilotPushPreferenceModel, PilotAuthClient) {
        let auth = PilotAuthClient(configuration: .test, transport: authTransport,
            storage: MemoryCredentials(data: try JSONEncoder().encode(testSession())))
        let api = PilotAPIClient(configuration: .test, auth: auth, transport: transport)
        let current = try await auth.currentSession()
        return (PilotPushPreferenceModel(api: api, session: try XCTUnwrap(current)), auth)
    }

    func testAskingAgainIsQuietAndNeverUndoesAChange() async throws {
        let transport = PausedTransport()
        let (model, _) = try await preferenceFixture(transport)
        let first = Task { await model.load() }
        await transport.waitForRequests(1)
        XCTAssertTrue(model.isBusy, "The first answer is still on its way")
        await transport.respond(0, body: verifiedEngineeringFeed)
        await transport.waitForRequests(2)
        await transport.respond(1, body: "{\"notify_push\":true}")
        await first.value

        let again = Task { await model.load() }
        await transport.waitForRequests(3)
        XCTAssertFalse(model.isBusy, "Settings must not change while it checks again")
        XCTAssertEqual(model.notifyPush, true)

        let change = Task { await model.set(false) }
        await transport.waitForRequests(4)
        XCTAssertTrue(model.isBusy)
        await transport.respond(3, status: 204, body: "")
        await change.value
        await transport.respond(2, body: "{\"notify_push\":true}")
        await again.value
        XCTAssertEqual(model.notifyPush, false, "An older answer arrived after the change")
        XCTAssertNil(model.errorMessage)
    }

    func testPushPreferenceLoadsAndUpdatesOwnEngineeringMembership() async throws {
        let transport = RecordingTransport([
            .ok(verifiedEngineeringFeed),
            .ok("{\"notify_push\":true}"),
            .response(204, ""),
            .response(204, "")
        ])
        let (model, _) = try await preferenceFixture(transport)
        await model.load()
        XCTAssertEqual(model.notifyPush, true)
        XCTAssertNil(model.errorMessage)

        await model.set(false)
        XCTAssertEqual(model.notifyPush, false)
        XCTAssertNil(model.errorMessage)

        // Setting the already-confirmed value sends no redundant PATCH.
        await model.set(false)
        await model.set(true)
        XCTAssertEqual(model.notifyPush, true)

        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "PATCH", "PATCH"])
        XCTAssertEqual(requests.map { $0.url?.path }, [
            "/v1/feeds",
            "/v1/feeds/33333333-3333-3333-3333-333333333333/membership",
            "/v1/feeds/33333333-3333-3333-3333-333333333333/membership",
            "/v1/feeds/33333333-3333-3333-3333-333333333333/membership"
        ])
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "Authorization"), "Bearer access-a")
        XCTAssertEqual(try body(requests[2])["notify_push"] as? Bool, false)
        XCTAssertEqual(try body(requests[3])["notify_push"] as? Bool, true)
    }

    func testEnablingAlertsWaitsForDeviceRegistrationBeforeSavingPreference() async throws {
        let transport = RecordingTransport([.ok(verifiedEngineeringFeed), .ok("{\"notify_push\":false}"),
            .response(204, ""), .response(204, "")])
        let requested = expectation(description: "Apple registration requested")
        let (push, session) = try await fixture(transport, register: { requested.fulfill() })
        push.admit(session, user: userA)
        let (preference, _) = try await preferenceFixture(transport)
        await preference.load()
        let enabling = Task { await preference.set(true, registering: push) }
        await fulfillment(of: [requested], timeout: 1)
        let beforeToken = await transport.requests
        XCTAssertEqual(beforeToken.map(\.httpMethod), ["GET", "GET"])
        XCTAssertEqual(preference.notifyPush, false)
        XCTAssertTrue(preference.isBusy)
        await push.received(token)
        await enabling.value
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "PUT", "PATCH"])
        XCTAssertEqual(push.status, .ready)
        XCTAssertEqual(preference.notifyPush, true)
        XCTAssertFalse(preference.isBusy)
    }

    func testExistingAccountOptInStillRegistersANewPhone() async throws {
        let transport = RecordingTransport([.ok(verifiedEngineeringFeed), .ok("{\"notify_push\":true}"), .response(204, "")])
        let requested = expectation(description: "New phone registration requested")
        let (push, session) = try await fixture(transport, register: { requested.fulfill() })
        push.admit(session, user: userA)
        let (preference, _) = try await preferenceFixture(transport)
        await preference.load()
        let enabling = Task { await preference.set(true, registering: push) }
        await fulfillment(of: [requested], timeout: 1)
        await push.received(token)
        await enabling.value
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "PUT"])
        XCTAssertEqual(push.status, .ready)
        XCTAssertEqual(preference.notifyPush, true)
    }

    func testDeniedPhonePermissionDoesNotEnableAccountAlerts() async throws {
        let transport = RecordingTransport([.ok(verifiedEngineeringFeed), .ok("{\"notify_push\":false}")])
        let (push, session) = try await fixture(transport, granted: false)
        push.admit(session, user: userA)
        let (preference, _) = try await preferenceFixture(transport)
        await preference.load()
        await preference.set(true, registering: push)
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET"])
        XCTAssertEqual(push.status, .denied)
        XCTAssertEqual(preference.notifyPush, false)
        XCTAssertFalse(preference.isBusy)
    }

    func testRegistrationFailureDoesNotSaveAccountPreference() async throws {
        let transport = RecordingTransport([.ok(verifiedEngineeringFeed), .ok("{\"notify_push\":false}"),
            .failure(URLError(.notConnectedToInternet))])
        let requested = expectation(description: "Registration requested")
        let (push, session) = try await fixture(transport, register: { requested.fulfill() })
        push.admit(session, user: userA)
        let (preference, _) = try await preferenceFixture(transport)
        await preference.load()
        let enabling = Task { await preference.set(true, registering: push) }
        await fulfillment(of: [requested], timeout: 1)
        await push.received(token)
        await enabling.value
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "PUT"])
        guard case .failed = push.status else { return XCTFail("Registration failure should be visible") }
        XCTAssertEqual(preference.notifyPush, false)
        XCTAssertFalse(preference.isBusy)
    }

    func testSignOutWhileWaitingForAppleDoesNotEnableAnotherAccount() async throws {
        let transport = RecordingTransport([.ok(verifiedEngineeringFeed), .ok("{\"notify_push\":false}")])
        let requested = expectation(description: "Registration requested")
        let (push, session) = try await fixture(transport, register: { requested.fulfill() })
        push.admit(session, user: userA)
        let (preference, _) = try await preferenceFixture(transport)
        await preference.load()
        let enabling = Task { await preference.set(true, registering: push) }
        await fulfillment(of: [requested], timeout: 1)
        preference.invalidate()
        push.leave()
        await enabling.value
        await push.finishCleanup()
        await push.received(token)
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET"])
        XCTAssertNil(preference.notifyPush)
        XCTAssertEqual(push.status, .unavailable)
    }

    func testRegistrationWaitTimesOutAndCanRecover() async throws {
        let transport = RecordingTransport([.response(204, "")])
        let (push, session) = try await fixture(transport)
        push.admit(session, user: userA)
        let ready = await push.enableAndWait(timeout: .milliseconds(1))
        XCTAssertFalse(ready)
        guard case .failed = push.status else { return XCTFail("A stalled registration must not stay busy forever") }
        await push.enable()
        await push.received(token)
        XCTAssertEqual(push.status, .ready)
    }

    func testTimedOutRegistrationIgnoresLateAppleTokenWithoutRetry() async throws {
        let transport = RecordingTransport([.response(204, "")])
        let (push, session) = try await fixture(transport)
        push.admit(session, user: userA)
        let ready = await push.enableAndWait(timeout: .milliseconds(1))
        XCTAssertFalse(ready)
        await push.received(token)
        let requests = await transport.requests
        XCTAssertTrue(requests.isEmpty)
        guard case .failed = push.status else { return XCTFail("Late token must not revive a timed-out registration") }
    }

    func testTimedOutRegistrationIgnoresLateUploadSuccess() async throws {
        let transport = PausedTransport()
        let requested = expectation(description: "Registration requested")
        let (push, session) = try await fixture(transport, register: { requested.fulfill() })
        push.admit(session, user: userA)
        let enabling = Task { await push.enableAndWait(timeout: .milliseconds(30)) }
        await fulfillment(of: [requested], timeout: 1)
        let upload = Task { await push.received(token) }
        await transport.waitForRequests(1)
        let ready = await enabling.value
        XCTAssertFalse(ready)
        await transport.respond(0, status: 204)
        await upload.value
        guard case .failed = push.status else { return XCTFail("Late upload success must not revive a timed-out registration") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("confirmed.json").path))
    }

    func testPreferenceSaveCanRetryAfterDeviceIsAlreadyRegistered() async throws {
        let transport = RecordingTransport([.ok(verifiedEngineeringFeed), .ok("{\"notify_push\":false}"),
            .response(204, ""), .failure(URLError(.timedOut)), .response(204, "")])
        let requested = expectation(description: "Registration requested")
        let (push, session) = try await fixture(transport, register: { requested.fulfill() })
        push.admit(session, user: userA)
        let (preference, _) = try await preferenceFixture(transport)
        await preference.load()
        let enabling = Task { await preference.set(true, registering: push) }
        await fulfillment(of: [requested], timeout: 1)
        await push.received(token)
        await enabling.value
        XCTAssertEqual(push.status, .ready)
        XCTAssertEqual(preference.notifyPush, false)
        XCTAssertNotNil(preference.errorMessage)
        await preference.set(true, registering: push)
        XCTAssertEqual(preference.notifyPush, true)
        XCTAssertNil(preference.errorMessage)
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "PUT", "PATCH", "PATCH"])
    }

    func testPushPreferenceFailedSaveRemainsUnconfirmedUntilReloaded() async throws {
        let transport = RecordingTransport([
            .ok(verifiedEngineeringFeed),
            .ok("{\"notify_push\":true}"),
            .failure(URLError(.timedOut)),
            .ok("{\"notify_push\":false}")
        ])
        let (model, _) = try await preferenceFixture(transport)
        await model.load()
        await model.set(false)
        XCTAssertEqual(model.notifyPush, true)
        XCTAssertNotNil(model.errorMessage)

        await model.load()
        XCTAssertEqual(model.notifyPush, false)
        XCTAssertNil(model.errorMessage)
    }

    func testPushPreferenceRejectsMalformedPayloadAndReportsRemovedMembership() async throws {
        let malformed = RecordingTransport([.ok(verifiedEngineeringFeed), .ok("{}")])
        let (badModel, _) = try await preferenceFixture(malformed)
        var accessFailures = [PilotError]()
        badModel.onAccessFailure = { accessFailures.append($0) }
        await badModel.load()
        XCTAssertNil(badModel.notifyPush)
        XCTAssertEqual(badModel.errorMessage, PilotError.invalidResponse.localizedDescription)
        XCTAssertTrue(accessFailures.isEmpty)

        let revoked = RecordingTransport([
            .ok(verifiedEngineeringFeed),
            .ok("{\"notify_push\":true}"),
            .response(404, "{\"error\":\"not_found\",\"message\":\"membership\"}")
        ])
        let (revokedModel, _) = try await preferenceFixture(revoked)
        revokedModel.onAccessFailure = { accessFailures.append($0) }
        await revokedModel.load()
        await revokedModel.set(false)
        XCTAssertNil(revokedModel.notifyPush)
        XCTAssertEqual(accessFailures, [.accessDenied])
    }

    func testPushPreferenceDiscardsLateResponseAfterInvalidationAndLogout() async throws {
        let transport = PausedTransport()
        let (model, auth) = try await preferenceFixture(transport)
        var accessFailures = [PilotError]()
        model.onAccessFailure = { accessFailures.append($0) }

        let loading = Task { await model.load() }
        await transport.waitForRequests(1)
        await transport.respond(0, body: verifiedEngineeringFeed)
        await transport.waitForRequests(2)
        model.invalidate()
        try await auth.signOut()
        await transport.respond(1, body: "{\"notify_push\":true}")
        await loading.value

        XCTAssertFalse(model.isActive)
        XCTAssertNil(model.notifyPush)
        XCTAssertTrue(accessFailures.isEmpty)
        await model.load()
        await model.set(false)
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 2)
    }

    func testPushPreferenceRefreshesExpiredTokenOnPatch() async throws {
        let authTransport = RecordingTransport([.ok(sessionJSON(access: "rotated-token"))])
        let transport = RecordingTransport([
            .ok(verifiedEngineeringFeed),
            .ok("{\"notify_push\":true}"),
            .response(401, "{}"),
            .response(204, "")
        ])
        let (model, _) = try await preferenceFixture(transport, authTransport: authTransport)
        await model.load()
        await model.set(false)
        XCTAssertEqual(model.notifyPush, false)
        XCTAssertNil(model.errorMessage)
        let requests = await transport.requests
        XCTAssertEqual(requests.last?.httpMethod, "PATCH")
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer rotated-token")
    }

    func testPushPreferenceCancellationDoesNotReportError() async throws {
        let transport = RecordingTransport([.failure(URLError(.cancelled))])
        let (model, _) = try await preferenceFixture(transport)
        await model.load()
        XCTAssertNil(model.notifyPush)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.isActive)
    }
}
