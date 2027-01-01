import Foundation

/// Dates of the briefs one account has read on this phone.
struct PilotReadStore {
    let file: URL

    init(root: URL, identity: UUID, user: UUID) {
        file = root.appendingPathComponent(identity.uuidString).appendingPathComponent(user.uuidString)
            .appendingPathComponent("read-briefs.json")
    }

    /// A missing or damaged file means nothing was read.
    func load() -> Set<String> {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode(Set<String>.self, from: data)) ?? []
    }

    func save(_ dates: Set<String>) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(dates.sorted()).write(to: file, options: .atomic)
    }
}
