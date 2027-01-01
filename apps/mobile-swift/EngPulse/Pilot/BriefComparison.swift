import Foundation

/// The unpublished version of a day's brief, and what the judge said about both.
/// Public files from the daily job; the app shows them to admins only.
struct BriefComparison: Equatable, Sendable {
    enum Version: Sendable { case published, shadow }
    enum Winner: Sendable { case published, shadow, tie }
    struct Verdict: Equatable, Sendable {
        let score: Double
        let reasoning: String
    }

    let shadow: String?
    let published: Verdict?
    let shadowVerdict: Verdict?
    let winner: Winner?

    private static let base = "https://storage.googleapis.com/tsvet01-agent-brain"
    private static let shadowID = "v3-shadow"

    static func load(date: String, transport: any PilotTransport = PilotURLTransport()) async throws -> BriefComparison {
        guard date.range(of: #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z"#, options: .regularExpression) != nil else {
            throw PilotError.invalidResponse
        }
        async let shadow = file("summaries/v3-shadow/\(date).json", transport)
        async let report = try? file("eval-v3/\(date).json", transport)
        return try await BriefComparison(shadow: shadow, report: report)
    }

    /// Nil when there is no such file.
    private static func file(_ path: String, _ transport: any PilotTransport) async throws -> Data? {
        guard let url = URL(string: "\(base)/\(path)") else { throw PilotError.invalidResponse }
        let (data, status) = try await transport.send(URLRequest(url: url))
        switch status {
        case 200: return data
        case 404: return nil
        default: throw PilotError.unavailable
        }
    }

    private init(shadow: Data?, report: Data?) {
        self.shadow = shadow.map { String(decoding: $0, as: UTF8.self) }
        let report = report.flatMap { try? JSONDecoder().decode(Report.self, from: $0) }
        let other = report?.scores.first { $0.id != Self.shadowID }
        published = other?.verdict
        shadowVerdict = report?.scores.first { $0.id == Self.shadowID }?.verdict
        switch report?.winner {
        case Self.shadowID: winner = .shadow
        case "tie": winner = .tie
        case let id? where id == other?.id: winner = .published
        default: winner = nil
        }
    }

    func verdict(for version: Version) -> Verdict? { version == .shadow ? shadowVerdict : published }

    /// For example "Shadow version · 5.0 · judge’s pick".
    func title(for version: Version) -> String {
        var parts = [version == .shadow ? "Shadow version" : "Published version"]
        if let verdict = verdict(for: version) {
            parts.append(String(format: "%.1f", verdict.score))
            switch (winner, version) {
            case (.tie, _): parts.append("tie")
            case (.shadow, .shadow), (.published, .published): parts.append("judge’s pick")
            default: break
            }
        }
        return parts.joined(separator: " · ")
    }

    private struct Report: Decodable {
        struct Score: Decodable {
            let id: String
            let keyIdea, whyItMatters, deepDive, action: Double
            let reasoning: String?
            var verdict: Verdict { Verdict(score: (keyIdea + whyItMatters + deepDive + action) / 4, reasoning: reasoning ?? "") }
            enum CodingKeys: String, CodingKey {
                case id = "summary_id", keyIdea = "key_idea_clarity", whyItMatters = "why_it_matters_relevance"
                case deepDive = "deep_dive_depth", action = "action_quality", reasoning
            }
        }
        let scores: [Score]
        let winner: String?
        enum CodingKeys: String, CodingKey { case scores, winner = "pairwise_winner" }
    }
}
