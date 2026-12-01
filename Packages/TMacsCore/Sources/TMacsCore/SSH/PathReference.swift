import Foundation

/// A file path as it appears in terminal output or a selection: `src/main.swift:42:7`, `"~/notes.md"`, `./a b.txt`.
public struct PathReference: Equatable, Sendable {
    public var path: String
    public var line: Int?
    public var column: Int?

    public init(path: String, line: Int? = nil, column: Int? = nil) { self.path = path; self.line = line; self.column = column }

    /// Parses a selection. Returns nil for text that cannot be a single path.
    public static func parse(_ text: String) -> PathReference? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Selections are often wrapped in quotes or brackets, or end with punctuation from prose.
        let wrappers: [(Character, Character)] = [("\"", "\""), ("'", "'"), ("`", "`"), ("(", ")"), ("[", "]"), ("<", ">")]
        for (open, close) in wrappers where s.count >= 2 && s.first == open && s.last == close { s = String(s.dropFirst().dropLast()) }
        while let last = s.last, ",;.".contains(last), s.count > 1, !s.hasSuffix("..") { s.removeLast() }
        guard !s.isEmpty, !s.contains("\n"), s.count < 4096 else { return nil }
        // file:line[:col] -- only when the numeric suffix is really numeric, so `a:b` stays a path.
        var path = s
        var numbers: [Int] = []
        while numbers.count < 2, let colon = path.lastIndex(of: ":"), let n = Int(path[path.index(after: colon)...]), !path[..<colon].isEmpty {
            numbers.insert(n, at: 0)
            path = String(path[..<colon])
        }
        guard !path.isEmpty else { return nil }
        return PathReference(path: path, line: numbers.first, column: numbers.count > 1 ? numbers[1] : nil)
    }

    /// Resolves against a working directory: absolute and `~` paths stay as they are, others are joined and normalised.
    public func resolved(in cwd: String?) -> String {
        if path.hasPrefix("/") || path.hasPrefix("~") { return Self.normalize(path) }
        guard let cwd, !cwd.isEmpty else { return Self.normalize(path) }
        return Self.normalize(cwd + (cwd.hasSuffix("/") ? "" : "/") + path)
    }

    /// Collapses `.` and `..` and duplicate slashes (without touching the remote filesystem).
    static func normalize(_ p: String) -> String {
        let absolute = p.hasPrefix("/")
        var out: [Substring] = []
        for part in p.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == "..", let last = out.last, last != ".." , last != "~" { out.removeLast(); continue }
            if part == "..", absolute { continue }
            out.append(part)
        }
        return (absolute ? "/" : "") + out.joined(separator: "/")
    }

    /// Parent directory of a path (`/` stays `/`; `~/x` gives `~`).
    public static func parentPath(of path: String) -> String {
        if path == "/" || path == "~" || path.isEmpty { return path.isEmpty ? "~" : path }
        var parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty else { return "/" }
        parts.removeLast()
        if path.hasPrefix("/") { return "/" + parts.joined(separator: "/") }
        return parts.isEmpty ? "." : parts.joined(separator: "/")
    }

    /// Lower-cased extension without the dot ("" if none).
    public static func fileExtension(of path: String) -> String {
        let name = (path as NSString).lastPathComponent
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name == "Dockerfile" ? "dockerfile" : "" }
        return String(name[name.index(after: dot)...]).lowercased()
    }
}
