import Foundation

/// App-side data about a host that does not belong in ssh config.
public struct HostMetadata: Codable, Equatable, Sendable {
    public var isFavorite = false
    public var colorName: String?
    public var lastConnected: Date?
    public var defaultSession: String?
    public init(isFavorite: Bool = false, colorName: String? = nil, lastConnected: Date? = nil, defaultSession: String? = nil) {
        self.isFavorite = isFavorite; self.colorName = colorName; self.lastConnected = lastConnected; self.defaultSession = defaultSession
    }
}

/// `hosts.json` in Application Support, keyed by ssh Host alias.
public final class HostMetadataStore: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()
    private var cache: [String: HostMetadata]?

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TMacs/hosts.json")
    }

    public init(url: URL = HostMetadataStore.defaultURL) { self.url = url }

    private func loaded() -> [String: HostMetadata] {
        if let cache { return cache }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let data = (try? Data(contentsOf: url)).flatMap { try? decoder.decode([String: HostMetadata].self, from: $0) } ?? [:]
        cache = data
        return data
    }

    public func all() -> [String: HostMetadata] { lock.withLock { loaded() } }
    public func metadata(for alias: String) -> HostMetadata { lock.withLock { loaded()[alias] ?? HostMetadata() } }

    public func update(_ alias: String, _ change: (inout HostMetadata) -> Void) throws {
        try lock.withLock {
            var all = loaded()
            var m = all[alias] ?? HostMetadata()
            change(&m)
            all[alias] = m
            try write(all)
        }
    }

    public func rename(_ old: String, to new: String) throws {
        try lock.withLock {
            var all = loaded()
            guard let m = all.removeValue(forKey: old) else { return }
            all[new] = m
            try write(all)
        }
    }

    public func remove(_ alias: String) throws {
        try lock.withLock {
            var all = loaded()
            guard all.removeValue(forKey: alias) != nil else { return }
            try write(all)
        }
    }

    public func markConnected(_ alias: String, at date: Date = Date()) throws { try update(alias) { $0.lastConnected = date } }

    private func write(_ all: [String: HostMetadata]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(all).write(to: url, options: .atomic)
        cache = all
    }
}
