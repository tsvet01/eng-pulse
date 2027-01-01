import CryptoKit
import Foundation

/// Downloads a brief's audio and accepts only the exact file the list describes.
struct BriefAudioLoader: Sendable {
    enum LoadError: Error { case untrusted, badStatus(Int), wrongFile }

    /// Keeps no cookies or copies: `CacheService` stores the file.
    static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 8
        settings.urlCache = nil
        settings.waitsForConnectivity = false
        return URLSession(configuration: settings)
    }()

    private let session: URLSession

    init(session: URLSession = BriefAudioLoader.session) {
        self.session = session
    }

    func data(for audio: BriefAudio) async throws -> Data {
        guard audio.isTrusted, let url = URL(string: audio.url) else { throw LoadError.untrusted }
        let (data, response) = try await session.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw LoadError.badStatus(status) }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard data.count == audio.bytes, hash == audio.sha256 else { throw LoadError.wrongFile }
        return data
    }
}
