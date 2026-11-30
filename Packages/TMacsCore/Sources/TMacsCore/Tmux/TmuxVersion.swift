/// A tmux version such as `3.8`, `3.3a`, or `next-3.5`.
public struct TmuxVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    public var major: Int
    public var minor: Int
    /// Letter suffix, e.g. the `a` in `3.3a` (0 when absent).
    public var patch: Int
    public var isNext: Bool

    public init(major: Int, minor: Int, patch: Int = 0, isNext: Bool = false) {
        self.major = major; self.minor = minor; self.patch = patch; self.isNext = isNext
    }

    /// Oldest version TMacs supports (older servers get a compatibility mode: `send-keys -l`, `refresh-client -C W,H`)
    /// and newer features (`pause-after`, JSON layouts) are used only when the version allows.
    public static let minimumSupported = TmuxVersion(major: 2, minor: 7)

    public var isSupported: Bool { self >= Self.minimumSupported }

    /// Parses `tmux 3.8`, `3.3a`, `tmux next-3.5`, `tmux 3.4-rc`. Returns nil when no version is found.
    public init?(parsing text: String) {
        var s = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if s.hasPrefix("tmux ") { s = s.dropFirst(5) }
        var next = false
        if s.hasPrefix("next-") { next = true; s = s.dropFirst(5) }
        let digits = s.prefix { $0.isNumber || $0 == "." }
        let parts = digits.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 1, let maj = Int(parts[0]) else { return nil }
        let min = parts.count > 1 ? Int(parts[1]) : 0
        guard let min else { return nil }
        let rest = s.dropFirst(digits.count)
        let patch = (rest.first?.isLetter == true) ? Int(rest.first!.asciiValue ?? 97) - 96 : 0
        self.init(major: maj, minor: min, patch: max(patch, 0), isNext: next)
    }

    public static func < (a: Self, b: Self) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }

    public var description: String {
        let letter = patch > 0 ? String(UnicodeScalar(UInt8(96 + patch))) : ""
        return (isNext ? "next-" : "") + "\(major).\(minor)\(letter)"
    }
}

extension TmuxVersion {
    /// tmux before 3.0 lacks `send-keys -H` and needs the compatibility command forms.
    public var needsLegacyCommands: Bool { self < TmuxVersion(major: 3, minor: 0) }
}
