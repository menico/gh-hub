import Foundation

/// The last dashboard answer per account, kept on disk so GH Hub opens with
/// your pull requests and issues showing while the first refresh runs.
public struct SnapshotCache: Sendable {
    public let file: URL

    public init(file: URL = SnapshotCache.defaultFile) { self.file = file }

    public static var defaultFile: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("io.github.menico.gh-hub", isDirectory: true)
            .appendingPathComponent("snapshots.json")
    }

    /// Bumped when Snapshot changes shape; an older file is ignored, not misread.
    static let version = 1

    private struct Saved: Codable {
        var version: Int
        var savedAt: Date
        var accounts: [String: Snapshot]
        /// Account ids in the order Hub lists them.
        var order: [String]?
    }

    /// Snapshots by account id, and the account order; empty when there is no
    /// file or it is from another version.
    public func load() -> (snapshots: [String: Snapshot], order: [String]) {
        guard let data = try? Data(contentsOf: file) else { return ([:], []) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let saved = try? decoder.decode(Saved.self, from: data), saved.version == Self.version else { return ([:], []) }
        let order = (saved.order ?? []).filter { saved.accounts[$0] != nil }
        return (saved.accounts, order + saved.accounts.keys.filter { !order.contains($0) }.sorted())
    }

    public func save(_ accounts: [String: Snapshot], order: [String] = []) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(Saved(version: Self.version, savedAt: .now, accounts: accounts, order: order)) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic])
    }
}
