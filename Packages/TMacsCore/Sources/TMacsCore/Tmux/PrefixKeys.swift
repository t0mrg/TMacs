import Foundation

/// Emulates tmux's prefix key for a control-mode client. `send-keys` bypasses tmux's key tables, so a typed
/// `C-b c` would just reach the shell. This watches the input stream: the prefix byte arms the handler, the next key
/// is looked up in the server's `prefix` table (from `list-keys -T prefix`) and the bound command is run instead.
public struct PrefixKeyHandler: Sendable {
    public enum Action: Equatable, Sendable {
        /// Bytes for the pane as typed.
        case send([UInt8])
        /// A tmux command from the prefix table.
        case command(String)
    }

    public private(set) var prefix: UInt8 = 0x02
    public private(set) var bindings: [String: String] = PrefixKeyHandler.defaultBindings
    /// True between the prefix key and the key that follows it.
    public private(set) var isWaiting = false

    public init() {}

    public mutating func configure(prefixName: String?, listKeysOutput: [String]) {
        if let name = prefixName, let byte = Self.controlByte(forKeyName: name) { prefix = byte }
        let parsed = Self.parseBindings(listKeysOutput)
        if !parsed.isEmpty { bindings = parsed }
    }

    public mutating func cancel() { isWaiting = false }

    public mutating func process(_ bytes: [UInt8]) -> [Action] {
        var actions: [Action] = []
        var passthrough: [UInt8] = []
        func flush() { if !passthrough.isEmpty { actions.append(.send(passthrough)); passthrough = [] } }
        var i = 0
        while i < bytes.count {
            if !isWaiting {
                if bytes[i] == prefix { flush(); isWaiting = true; i += 1 } else { passthrough.append(bytes[i]); i += 1 }
                continue
            }
            isWaiting = false
            guard let (name, used) = Self.keyName(bytes[i...]) else { i += 1; continue }
            i += used
            if let command = bindings[name] {
                if command == "send-prefix" { actions.append(.send([prefix])) } else { actions.append(.command(command)) }
            } else if bytes[i - used] == prefix {
                actions.append(.send([prefix]))
            }
        }
        flush()
        return actions
    }

    // MARK: Parsing

    /// `C-b` -> 0x02. Only control-letter prefixes are supported.
    public static func controlByte(forKeyName name: String) -> UInt8? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard n.count == 3, n.hasPrefix("C-"), let c = n.last?.asciiValue else { return nil }
        let lower = c | 0x20
        guard (0x61...0x7a).contains(lower) else { return nil }
        return lower - 0x60
    }

    /// Parses `bind-key [-r] -T prefix <key> <command...>` lines into key name -> command text.
    public static func parseBindings(_ lines: [String]) -> [String: String] {
        var table: [String: String] = [:]
        for line in lines {
            var rest = Substring(line)
            func word() -> Substring? {
                rest = rest.drop { $0 == " " }
                guard !rest.isEmpty else { return nil }
                var end = rest.startIndex
                var quote: Character?
                while end < rest.endIndex {
                    let ch = rest[end]
                    if let q = quote { if ch == q { quote = nil } }
                    else if ch == "'" || ch == "\"" { quote = ch }
                    else if ch == "\\" { end = rest.index(after: end); if end >= rest.endIndex { break } }
                    else if ch == " " { break }
                    end = rest.index(after: end)
                }
                let w = rest[rest.startIndex..<end]
                rest = rest[end...]
                return w
            }
            guard word() == "bind-key" else { continue }
            var tableName = "prefix"
            var key: String?
            while let w = word() {
                if w == "-r" || w == "-n" { continue }
                if w == "-T" { tableName = word().map(String.init) ?? ""; continue }
                key = unquoteKey(String(w)); break
            }
            guard tableName == "prefix", let key else { continue }
            let command = rest.trimmingCharacters(in: .whitespaces)
            if !command.isEmpty { table[key] = command }
        }
        return table
    }

    static func unquoteKey(_ raw: String) -> String {
        var s = Substring(raw)
        if s.count >= 2, let f = s.first, f == "'" || f == "\"", s.last == f { s = s.dropFirst().dropLast() }
        var out = ""
        var escaped = false
        for ch in s {
            if escaped { out.append(ch); escaped = false } else if ch == "\\" { escaped = true } else { out.append(ch) }
        }
        return out
    }

    /// Names the key at the start of `bytes` the way tmux does (`c`, `C-c`, `Up`, `M-x`, `Enter`...).
    static func keyName(_ bytes: ArraySlice<UInt8>) -> (name: String, used: Int)? {
        guard let b = bytes.first else { return nil }
        let rest = bytes.dropFirst()
        switch b {
        case 0x1b:
            if let n = rest.first, n == 0x5b || n == 0x4f { // CSI / SS3
                let seq = Array(rest.dropFirst())
                let simple: [UInt8: String] = [0x41: "Up", 0x42: "Down", 0x43: "Right", 0x44: "Left", 0x48: "Home", 0x46: "End"]
                if let f = seq.first, let name = simple[f] { return (name, 3) }
                let tilde: [UInt8: String] = [0x32: "IC", 0x33: "DC", 0x35: "PPage", 0x36: "NPage", 0x31: "Home", 0x34: "End"]
                if seq.count >= 2, seq[1] == 0x7e, let name = tilde[seq[0]] { return (name, 4) }
                return ("Escape", 1)
            }
            if let (inner, used) = keyName(rest) { return ("M-" + inner, 1 + used) }
            return ("Escape", 1)
        case 0x0d, 0x0a: return ("Enter", 1)
        case 0x09: return ("Tab", 1)
        case 0x7f: return ("BSpace", 1)
        case 0x20: return ("Space", 1)
        case 0x00: return ("C-Space", 1)
        case 0x01...0x1a: return ("C-" + String(UnicodeScalar(b + 0x60)), 1)
        case 0x1c: return ("C-\\", 1)
        case 0x1d: return ("C-]", 1)
        case 0x1e: return ("C-^", 1)
        case 0x1f: return ("C-_", 1)
        case 0x21...0x7e: return (String(UnicodeScalar(b)), 1)
        default:
            let len = b >= 0xf0 ? 4 : b >= 0xe0 ? 3 : 2
            let chunk = Array(bytes.prefix(len))
            guard chunk.count == len, let s = String(bytes: chunk, encoding: .utf8) else { return nil }
            return (s, len)
        }
    }

    /// tmux's default prefix table, used when `list-keys` cannot be read.
    public static let defaultBindings: [String: String] = [
        "C-b": "send-prefix", "c": "new-window", "n": "next-window", "p": "previous-window", "l": "last-window",
        "%": "split-window -h", "\"": "split-window", "x": "kill-pane", "&": "kill-window", "z": "resize-pane -Z",
        "o": "select-pane -t :.+", ";": "last-pane", "d": "detach-client", "w": "choose-tree -Zw",
        ",": "command-prompt -I \"#W\" \"rename-window -- '%%'\"",
        "Up": "select-pane -U", "Down": "select-pane -D", "Left": "select-pane -L", "Right": "select-pane -R",
        "{": "swap-pane -U", "}": "swap-pane -D", "!": "break-pane", "$": "command-prompt -I \"#S\" \"rename-session -- '%%'\"",
    ].merging((0...9).map { (String($0), "select-window -t :=\($0)") }, uniquingKeysWith: { a, _ in a })
}
