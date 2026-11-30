/// tmux object identifiers as they appear in control mode: `$session`, `@window`, `%pane`.
public struct SessionID: Hashable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: Int
    public init(_ rawValue: Int) { self.rawValue = rawValue }
    public init?<S: StringProtocol>(_ text: S) { guard let v = parseTmuxID(text, prefix: "$") else { return nil }; rawValue = v }
    public var description: String { "$\(rawValue)" }
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public struct WindowID: Hashable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: Int
    public init(_ rawValue: Int) { self.rawValue = rawValue }
    public init?<S: StringProtocol>(_ text: S) { guard let v = parseTmuxID(text, prefix: "@") else { return nil }; rawValue = v }
    public var description: String { "@\(rawValue)" }
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public struct PaneID: Hashable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: Int
    public init(_ rawValue: Int) { self.rawValue = rawValue }
    public init?<S: StringProtocol>(_ text: S) { guard let v = parseTmuxID(text, prefix: "%") else { return nil }; rawValue = v }
    public var description: String { "%\(rawValue)" }
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

private func parseTmuxID<S: StringProtocol>(_ text: S, prefix: Character) -> Int? {
    guard text.first == prefix else { return nil }
    return Int(text.dropFirst())
}
