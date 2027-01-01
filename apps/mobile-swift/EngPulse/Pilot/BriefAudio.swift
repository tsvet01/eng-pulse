import Foundation

/// The spoken version of a brief: one public file, made by the daily job for all readers.
struct BriefAudio: Codable, Hashable, Sendable {
    static let maxBytes = 20 * 1024 * 1024

    let id: String
    let url: String
    let sha256: String
    let bytes: Int
    let durationSeconds: Double
    let voice: String
    let speed: Double

    enum CodingKeys: String, CodingKey {
        case id, url, sha256, bytes, voice, speed
        case durationSeconds = "duration_seconds"
    }

    /// Only our own files are played, whatever the list says.
    var isTrusted: Bool {
        id.range(of: #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9a-f]{16}\z"#, options: .regularExpression) != nil
            && url == "https://storage.googleapis.com/tsvet01-agent-brain/audio/v3/\(id).flac"
            && (1...Self.maxBytes).contains(bytes)
            && speed.isFinite && speed > 0
    }
}

extension KeyedDecodingContainer {
    /// A bad audio record must not hide the brief, so it counts as no audio.
    func decodeIfPresent(_ type: BriefAudio.Type, forKey key: Key) throws -> BriefAudio? {
        try? decode(type, forKey: key)
    }
}
