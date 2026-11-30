import AppKit
import Observation
import TMacsCore

/// Identifies one workspace window: a tmux session on a host. Equal requests share a window.
public struct WorkspaceRequest: Codable, Hashable, Sendable {
    public var host: String
    public var session: String
    public init(host: String, session: String) { self.host = host; self.session = session }
}

/// State behind the home screen: saved connections, their metadata, and available keys.
@MainActor @Observable
public final class AppModel {
    public private(set) var hosts: [SSHHostEntry] = []
    public private(set) var metadata: [String: HostMetadata] = [:]
    public private(set) var keys: [SSHKeyInfo] = []
    public private(set) var loadError: String?

    public let configStore: SSHConfigStore
    public let metadataStore: HostMetadataStore
    public let keyStore: SSHKeys
    public let probe: SSHProbe
    /// Lets ssh ask for passwords, passphrases and host-key decisions via native dialogs.
    public let askpass: AskpassServer
    private let askpassCoordinator: AskpassCoordinator
    /// Overrides for development: `TMACS_SSH_CONFIG` (alternative ssh config, also passed to ssh with -F)
    /// and `TMACS_SUPPORT_DIR` (where hosts.json lives).
    public let sshConfigOverride: String?

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        sshConfigOverride = environment["TMACS_SSH_CONFIG"]
        configStore = SSHConfigStore(path: sshConfigOverride ?? SSHConfigStore.defaultPath)
        if let dir = environment["TMACS_SUPPORT_DIR"] {
            metadataStore = HostMetadataStore(url: URL(fileURLWithPath: dir).appendingPathComponent("hosts.json"))
        } else {
            metadataStore = HostMetadataStore()
        }
        keyStore = SSHKeys()
        let coordinator = AskpassCoordinator()
        askpassCoordinator = coordinator
        askpass = AskpassServer { request in await MainActor.run { coordinator.handle(request) } }
        try? askpass.start()
        // Listing sessions and Test Connection may need to authenticate, so they go through askpass.
        probe = SSHProbe(sshConfigPath: sshConfigOverride, controlDirectory: environment["TMACS_CONTROL_DIR"] ?? NSHomeDirectory() + "/.tmacs/cm",
                         interactive: true, environment: askpass.environment(context: ""))
        reload()
    }

    /// ssh environment for an interactive workspace connection to `host`.
    public func sshEnvironment(for host: String) -> [String: String] { askpass.environment(context: host) }

    public func reload() {
        do {
            hosts = try configStore.hosts()
            loadError = nil
        } catch {
            hosts = []
            loadError = "Could not read \(configStore.path): \(error.localizedDescription)"
        }
        metadata = metadataStore.all()
        keys = keyStore.list()
    }

    public func entry(_ alias: String) -> SSHHostEntry? { hosts.first { $0.alias == alias } }
    public func meta(_ alias: String) -> HostMetadata { metadata[alias] ?? HostMetadata() }

    /// Saves a new or edited connection. `original` is the alias being edited (nil when adding).
    public func save(_ entry: SSHHostEntry, replacing original: String?) throws {
        if entry.alias != original, hosts.contains(where: { $0.alias == entry.alias }) {
            throw SaveError.duplicate(entry.alias)
        }
        try configStore.modify { doc in
            if let original, original != entry.alias { try doc.removeManaged(alias: original) }
            try doc.upsertManaged(entry)
        }
        if let original, original != entry.alias { try? metadataStore.rename(original, to: entry.alias) }
        reload()
    }

    public func delete(_ alias: String) throws {
        try configStore.delete(alias: alias)
        try? metadataStore.remove(alias)
        reload()
    }

    public func toggleFavorite(_ alias: String) {
        try? metadataStore.update(alias) { $0.isFavorite.toggle() }
        metadata = metadataStore.all()
    }

    public func setDefaultSession(_ session: String, for alias: String) {
        try? metadataStore.update(alias) { $0.defaultSession = session }
        metadata = metadataStore.all()
    }

    public func markConnected(_ alias: String) {
        try? metadataStore.markConnected(alias)
        metadata = metadataStore.all()
    }

    public func generateKey(for alias: String) throws -> SSHKeyInfo {
        let safe = alias.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let key = try keyStore.generate(name: "id_ed25519_\(safe)", comment: "tmacs-\(safe)")
        keys = keyStore.list()
        return key
    }

    public enum SaveError: LocalizedError {
        case duplicate(String)
        public var errorDescription: String? {
            if case .duplicate(let a) = self { return "A connection named “\(a)” already exists." }
            return nil
        }
    }

    /// Hosts matching a search string (alias, host name or user), favourites first, then by recent use.
    public func filteredHosts(_ query: String) -> [SSHHostEntry] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = q.isEmpty ? hosts : hosts.filter {
            [$0.alias, $0.hostName ?? "", $0.user ?? ""].contains { $0.lowercased().contains(q) }
        }
        return list.sorted {
            let a = meta($0.alias), b = meta($1.alias)
            if a.isFavorite != b.isFavorite { return a.isFavorite }
            if let x = a.lastConnected, let y = b.lastConnected, x != y { return x > y }
            if (a.lastConnected != nil) != (b.lastConnected != nil) { return a.lastConnected != nil }
            return $0.alias.localizedCaseInsensitiveCompare($1.alias) == .orderedAscending
        }
    }
}
