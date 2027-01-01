import Foundation

/// Which version of a brief an admin is reading. Nothing is downloaded until it is asked for.
@MainActor
final class ComparisonModel: ObservableObject {
    enum Phase: Equatable { case idle, loading, loaded(BriefComparison), failed }

    @Published private(set) var version = BriefComparison.Version.published
    @Published private(set) var phase = Phase.idle
    private(set) var shadowBrief: InsightBrief?
    private var didSwitch = false
    private let fetch: () async throws -> BriefComparison

    init(date: String, fetch: (() async throws -> BriefComparison)? = nil) {
        self.fetch = fetch ?? { try await BriefComparison.load(date: date) }
    }

    var comparison: BriefComparison? {
        if case .loaded(let comparison) = phase { return comparison }
        return nil
    }

    /// The line above the text, once the admin has switched.
    var title: String? { didSwitch ? comparison?.title(for: version) : nil }

    func show(_ version: BriefComparison.Version) {
        didSwitch = true
        self.version = version
    }

    func load() async {
        guard phase == .idle || phase == .failed else { return }
        phase = .loading
        do {
            let comparison = try await fetch()
            shadowBrief = comparison.shadow.flatMap(InsightBrief.decode(from:))
            phase = .loaded(comparison)
        } catch { phase = .failed }
    }
}
