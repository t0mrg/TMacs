import Foundation

/// Reads and safely rewrites `~/.ssh/config`.
public struct SSHConfigStore: Sendable {
    public let path: String

    public init(path: String = SSHConfigStore.defaultPath) { self.path = path }

    public static var defaultPath: String { NSHomeDirectory() + "/.ssh/config" }
    public var backupPath: String { resolvedPath + ".tmacs-backup" }

    /// Follows a symlinked config so the link itself is never replaced.
    private var resolvedPath: String { (path as NSString).resolvingSymlinksInPath }

    public func loadDocument() throws -> SSHConfigDocument {
        guard FileManager.default.fileExists(atPath: resolvedPath) else { return SSHConfigDocument() }
        return SSHConfigDocument(text: try String(contentsOfFile: resolvedPath, encoding: .utf8))
    }

    /// All concrete hosts, including those from `Include`d files (read-only: only blocks in the main file can be managed).
    public func hosts() throws -> [SSHHostEntry] {
        var seen = Set<String>()
        var result: [SSHHostEntry] = []
        try collect(path: resolvedPath, isMain: true, depth: 0, seen: &seen, into: &result)
        // ssh uses the first definition of an alias; keep that one.
        var aliases = Set<String>()
        return result.filter { aliases.insert($0.alias).inserted }
    }

    private func collect(path: String, isMain: Bool, depth: Int, seen: inout Set<String>, into result: inout [SSHHostEntry]) throws {
        guard depth < 8, seen.insert(path).inserted else { return }
        guard FileManager.default.fileExists(atPath: path) else { if isMain { return } else { return } }
        let doc = SSHConfigDocument(text: try String(contentsOfFile: path, encoding: .utf8))
        // Includes are expanded where they appear in ssh; for a flat host list their position barely matters,
        // but main-file hosts keep priority over included ones for the same alias only if listed first.
        var own = doc.hosts(sourcePath: path)
        if !isMain { own = own.map { var e = $0; e.isManaged = false; return e } }
        result.append(contentsOf: own)
        for pattern in doc.includes {
            for file in Self.expand(include: pattern) { try collect(path: file, isMain: false, depth: depth + 1, seen: &seen, into: &result) }
        }
    }

    /// Expands an `Include` argument (`~`, globs, paths relative to `~/.ssh`).
    static func expand(include pattern: String) -> [String] {
        var p = (pattern as NSString).expandingTildeInPath
        if !p.hasPrefix("/") { p = NSHomeDirectory() + "/.ssh/" + p }
        var g = glob_t()
        defer { globfree(&g) }
        guard glob(p, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }.sorted()
    }

    /// Read-modify-write of the main config: reads the current file, applies `change`, backs the old file up and
    /// replaces it atomically, keeping its permissions. Nothing is written if `change` throws or alters nothing.
    public func modify(_ change: (inout SSHConfigDocument) throws -> Void) throws {
        let fm = FileManager.default
        var doc = try loadDocument()
        let before = doc
        try change(&doc)
        guard doc != before else { return }

        let target = resolvedPath
        let dir = (target as NSString).deletingLastPathComponent
        if !fm.fileExists(atPath: dir) { try fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        var permissions: NSNumber = 0o600
        if fm.fileExists(atPath: target) {
            permissions = (try? fm.attributesOfItem(atPath: target)[.posixPermissions] as? NSNumber) ?? 0o600
            let backup = target + ".tmacs-backup"
            try? fm.removeItem(atPath: backup)
            try fm.copyItem(atPath: target, toPath: backup)
        }
        let temp = dir + "/.config.tmacs-\(UUID().uuidString)"
        try doc.text.write(toFile: temp, atomically: false, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: temp)
        if fm.fileExists(atPath: target) {
            _ = try fm.replaceItemAt(URL(fileURLWithPath: target), withItemAt: URL(fileURLWithPath: temp))
        } else {
            try fm.moveItem(atPath: temp, toPath: target)
        }
    }

    public func save(_ entry: SSHHostEntry) throws { try modify { try $0.upsertManaged(entry) } }
    public func delete(alias: String) throws { try modify { try $0.removeManaged(alias: alias) } }
}
