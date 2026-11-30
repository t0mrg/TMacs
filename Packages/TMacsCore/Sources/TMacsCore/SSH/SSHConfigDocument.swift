import Foundation

/// A host from an ssh config file, reduced to the options TMacs understands.
public struct SSHHostEntry: Equatable, Sendable, Identifiable {
    public var alias: String
    public var hostName: String?
    public var user: String?
    public var port: Int?
    public var identityFiles: [String]
    public var proxyJump: String?
    /// True for blocks TMacs created (and may therefore edit or delete).
    public var isManaged: Bool
    /// The file the block lives in (an `Include`d file for non-main sources).
    public var sourcePath: String?

    public var id: String { alias }

    public init(alias: String, hostName: String? = nil, user: String? = nil, port: Int? = nil,
                identityFiles: [String] = [], proxyJump: String? = nil, isManaged: Bool = false, sourcePath: String? = nil) {
        self.alias = alias; self.hostName = hostName; self.user = user; self.port = port
        self.identityFiles = identityFiles; self.proxyJump = proxyJump; self.isManaged = isManaged; self.sourcePath = sourcePath
    }
}

public enum SSHConfigError: Error, Equatable, LocalizedError {
    case notManaged(String)
    case invalidAlias(String)
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .notManaged(let a): "“\(a)” is defined in your ssh config outside TMacs, so TMacs will not change it."
        case .invalidAlias(let a): "“\(a)” is not a valid host alias."
        case .notFound(let a): "No host named “\(a)”."
        }
    }
}

/// A lossless, line-based view of an ssh config file. Every line is kept verbatim, so unparsed content (comments,
/// unknown options, `Match` blocks, odd spacing) survives any edit untouched.
public struct SSHConfigDocument: Equatable, Sendable {
    /// Marker comment placed directly above each Host block that TMacs owns.
    public static let managedMarker = "# tmacs:managed"

    public private(set) var lines: [String]
    private var endsWithNewline: Bool

    public init(text: String = "") {
        endsWithNewline = text.hasSuffix("\n") || text.isEmpty
        var l = text.components(separatedBy: "\n")
        if text.hasSuffix("\n") { l.removeLast() }
        lines = text.isEmpty ? [] : l
    }

    public var text: String {
        lines.isEmpty ? "" : lines.joined(separator: "\n") + (endsWithNewline ? "\n" : "")
    }

    // MARK: Scanning

    struct Block {
        var range: Range<Int>      // includes the marker line and trailing lines up to the next block
        var header: Int
        var isHost: Bool
        var patterns: [String]
        var managed: Bool
    }

    /// Splits a config line into (key, value); nil for blank lines and comments.
    static func keyValue(_ line: String) -> (key: String, value: String)? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.hasPrefix("#") else { return nil }
        guard let sep = t.firstIndex(where: { $0 == " " || $0 == "\t" || $0 == "=" }) else { return (t, "") }
        let key = String(t[..<sep])
        var rest = t[t.index(after: sep)...].drop { $0 == " " || $0 == "\t" || $0 == "=" }
        // A trailing comment is only recognised outside quotes.
        var value = ""
        var quoted = false
        for ch in rest {
            if ch == "\"" { quoted.toggle(); continue }
            if ch == "#", !quoted, value.last == " " || value.isEmpty { break }
            value.append(ch)
        }
        rest = Substring(value)
        return (key, rest.trimmingCharacters(in: .whitespaces))
    }

    static func words(_ value: String) -> [String] { TmuxWords.split(value) }

    private var blocks: [Block] {
        var headers: [(Int, Bool, [String])] = []
        for (i, line) in lines.enumerated() {
            guard let (k, v) = Self.keyValue(line) else { continue }
            switch k.lowercased() {
            case "host": headers.append((i, true, Self.words(v)))
            case "match": headers.append((i, false, Self.words(v)))
            default: break
            }
        }
        var out: [Block] = []
        for (n, h) in headers.enumerated() {
            let managed = h.0 > 0 && lines[h.0 - 1].trimmingCharacters(in: .whitespaces) == Self.managedMarker
            let start = managed ? h.0 - 1 : h.0
            var end = lines.count
            if n + 1 < headers.count {
                let next = headers[n + 1].0
                end = (next > 0 && lines[next - 1].trimmingCharacters(in: .whitespaces) == Self.managedMarker) ? next - 1 : next
            }
            out.append(Block(range: start..<end, header: h.0, isHost: h.1, patterns: h.2, managed: managed))
        }
        return out
    }

    // MARK: Reading

    /// Own `Include` directives (paths as written).
    public var includes: [String] {
        var result: [String] = []
        for line in lines {
            if let (k, v) = Self.keyValue(line), k.lowercased() == "include" { result += Self.words(v) }
        }
        return result
    }

    /// Concrete hosts (wildcard patterns and negations are skipped) defined in this document.
    public func hosts(sourcePath: String? = nil) -> [SSHHostEntry] {
        var result: [SSHHostEntry] = []
        for block in blocks where block.isHost {
            var entry = SSHHostEntry(alias: "", isManaged: block.managed, sourcePath: sourcePath)
            for line in lines[(block.header + 1)..<block.range.upperBound] {
                guard let (k, v) = Self.keyValue(line) else { continue }
                switch k.lowercased() {
                case "hostname": entry.hostName = v
                case "user": entry.user = v
                case "port": entry.port = Int(v)
                case "identityfile": entry.identityFiles.append(v)
                case "proxyjump": entry.proxyJump = v
                default: break
                }
            }
            for p in block.patterns where !p.contains("*") && !p.contains("?") && !p.hasPrefix("!") {
                var e = entry; e.alias = p; result.append(e)
            }
        }
        return result
    }

    // MARK: Editing (managed blocks only)

    public static func isValidAlias(_ alias: String) -> Bool {
        !alias.isEmpty && !alias.hasPrefix("-") && !alias.hasPrefix("!")
            && alias.allSatisfy { !$0.isWhitespace && !"*?#,\"'\\=".contains($0) }
    }

    /// Adds a managed block for `entry`, or updates the existing managed block for that alias in place.
    /// Throws `.notManaged` if the alias is defined by a block TMacs does not own.
    public mutating func upsertManaged(_ entry: SSHHostEntry) throws {
        guard Self.isValidAlias(entry.alias) else { throw SSHConfigError.invalidAlias(entry.alias) }
        if let block = blocks.first(where: { $0.isHost && $0.patterns.contains(entry.alias) }) {
            guard block.managed, block.patterns == [entry.alias] else { throw SSHConfigError.notManaged(entry.alias) }
            var b = block
            setOption("HostName", entry.hostName.map { [$0] } ?? [], in: &b)
            setOption("User", entry.user.map { [$0] } ?? [], in: &b)
            setOption("Port", entry.port.map { [String($0)] } ?? [], in: &b)
            setOption("IdentityFile", entry.identityFiles, in: &b)
            setOption("ProxyJump", entry.proxyJump.map { [$0] } ?? [], in: &b)
            return
        }
        if let last = lines.last, !last.trimmingCharacters(in: .whitespaces).isEmpty { lines.append("") }
        lines.append(Self.managedMarker)
        lines.append("Host \(entry.alias)")
        func add(_ k: String, _ v: String?) { if let v, !v.isEmpty { lines.append("    \(k) \(Self.format(v))") } }
        add("HostName", entry.hostName); add("User", entry.user); add("Port", entry.port.map(String.init))
        entry.identityFiles.forEach { add("IdentityFile", $0) }
        add("ProxyJump", entry.proxyJump)
        endsWithNewline = true
    }

    /// Deletes a managed block. Throws `.notManaged` for anything else.
    public mutating func removeManaged(alias: String) throws {
        guard let block = blocks.first(where: { $0.isHost && $0.patterns.contains(alias) }) else { throw SSHConfigError.notFound(alias) }
        guard block.managed, block.patterns == [alias] else { throw SSHConfigError.notManaged(alias) }
        var range = block.range
        // Drop a blank separator line left behind above the block.
        if range.lowerBound > 0, lines[range.lowerBound - 1].trimmingCharacters(in: .whitespaces).isEmpty { range = (range.lowerBound - 1)..<range.upperBound }
        lines.removeSubrange(range)
    }

    private static func format(_ value: String) -> String { value.contains(" ") ? "\"\(value)\"" : value }

    /// Replaces all occurrences of `key` in the block with `values`, in place where possible.
    private mutating func setOption(_ key: String, _ values: [String], in block: inout Block) {
        let header = block.header
        var existing: [Int] = []
        var lastOption = header
        var indent = "    "
        var i = header + 1
        let end = blocks.first(where: { $0.header == header })?.range.upperBound ?? lines.count
        while i < end {
            if let (k, _) = Self.keyValue(lines[i]) {
                lastOption = i
                if k.lowercased() == key.lowercased() { existing.append(i) }
                indent = String(lines[i].prefix { $0 == " " || $0 == "\t" })
            }
            i += 1
        }
        let newLines = values.filter { !$0.isEmpty }.map { "\(indent)\(key) \(Self.format($0))" }
        if existing.isEmpty {
            lines.insert(contentsOf: newLines, at: lastOption + 1)
        } else {
            // Replace the first occurrence, drop the rest.
            for idx in existing.reversed() { lines.remove(at: idx) }
            lines.insert(contentsOf: newLines, at: existing[0])
        }
    }
}
