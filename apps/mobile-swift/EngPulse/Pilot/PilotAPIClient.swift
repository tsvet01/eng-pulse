import Foundation

/// First path segment of an API route.
enum PilotAPIVersion: String { case v1, v2, admin }

struct PilotUser: Codable, Equatable, Sendable {
    let id: UUID
    let email: String
    let isAdmin: Bool
    /// Daily alerts are still being tested, so invited users don't see them yet.
    var canUsePush: Bool { isAdmin }
    enum CodingKeys: String, CodingKey {
        case id, email
        case isAdmin = "is_admin"
    }
}

struct PilotSession: Equatable, Sendable {
    let id: UUID
    let identity: PilotIdentity
}

struct PilotAPIClient: Sendable {
    let configuration: PilotConfiguration
    let auth: PilotAuthClient
    var transport: any PilotTransport = PilotURLTransport()

    /// Opens the connection early, so the first real request does not wait for it.
    func connect() async {
        let url = configuration.apiURL.deletingLastPathComponent().appendingPathComponent("healthz")
        _ = try? await transport.send(URLRequest(url: url))
    }

    func currentUser(session: PilotSession) async throws -> PilotUser {
        try await userRequest(path: "me", method: "GET", body: nil, session: session)
    }

    func acceptInvite(_ code: String, session: PilotSession) async throws -> PilotUser {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { throw PilotError.invalidInvite }
        let data = try JSONSerialization.data(withJSONObject: ["invite_code": code])
        return try await userRequest(path: "users", method: "POST", body: data, session: session)
    }

    /// Repeats succeed, so a lost response can be retried.
    func deleteAccount(session: PilotSession) async throws {
        _ = try await request(path: "me", method: "DELETE", session: session)
    }

    func createInvite(maxUses: Int, expiresInDays: Int, session: PilotSession) async throws -> String {
        struct Invite: Decodable { let code: String }
        let body = try JSONSerialization.data(withJSONObject: ["max_uses": maxUses, "expires_in_days": expiresInDays])
        let data = try await response(path: "invites", method: "POST", body: body, version: .admin, session: session).data
        guard let invite = try? JSONDecoder().decode(Invite.self, from: data) else { throw PilotError.invalidResponse }
        return invite.code
    }

    func sendTestAlert(session: PilotSession) async throws -> PilotAlertReport {
        let data = try await response(path: "push-test", method: "POST", version: .admin, session: session).data
        guard let report = try? JSONDecoder().decode(PilotAlertReport.self, from: data) else { throw PilotError.invalidResponse }
        return report
    }

    private func userRequest(path: String, method: String, body: Data?, session: PilotSession) async throws -> PilotUser {
        let data = try await request(path: path, method: method, body: body, session: session)
        guard let user = try? JSONDecoder().decode(PilotUser.self, from: data) else { throw PilotError.invalidResponse }
        return user
    }

    func request(path: String, method: String = "GET", body: Data? = nil,
                 query: [URLQueryItem] = [], session: PilotSession) async throws -> Data {
        try await response(path: path, method: method, body: body, query: query, session: session).data
    }

    func response(path: String, method: String = "GET", body: Data? = nil,
                  query: [URLQueryItem] = [], headers: [String: String] = [:], version: PilotAPIVersion = .v1, session: PilotSession) async throws -> PilotHTTPResponse {
        for attempt in 0...1 {
            let token = try await auth.accessToken(for: session, forceRefresh: attempt == 1)
            let base = configuration.apiURL.deletingLastPathComponent().appendingPathComponent(version.rawValue)
            var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
            if !query.isEmpty { components.queryItems = query }
            var request = URLRequest(url: components.url!)
            request.httpMethod = method
            request.httpBody = body
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            let response = try await transport.sendResponse(request)
            let data = response.data
            let status = response.status
            try await auth.requireCurrent(session)
            if status == 401 {
                if attempt == 0 { continue }
                try await auth.discard(session)
                throw PilotError.signInRequired
            }
            if status == 200 || status == 201 || (status == 204 && ["PUT", "PATCH", "DELETE"].contains(method)) {
                return response
            }
            struct Failure: Decodable { let error: String; let message: String? }
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            let code = failure?.error
            switch status {
            case 403: throw code == "invite_required" ? PilotError.inviteRequired : .accessDenied
            case 404 where code == "not_found" && failure?.message == "membership": throw PilotError.accessDenied
            case 409:
                if code == "preference_conflict" { throw PilotError.preferenceConflict }
                throw code == "feedback_conflict" ? PilotError.feedbackConflict : .accountConflict
            case 422:
                if code == "mapping_unavailable" { throw PilotError.mappingUnavailable }
                throw method == "POST" ? PilotError.invalidInvite : .invalidResponse
            case 429: throw PilotError.rateLimited
            case 500...599: throw PilotError.unavailable
            default: throw PilotError.invalidResponse
            }
        }
        throw PilotError.signInRequired
    }
}
