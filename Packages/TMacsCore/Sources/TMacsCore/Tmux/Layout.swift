import Foundation

/// A pane/split rectangle in terminal cells.
public struct LayoutRect: Equatable, Sendable {
    public var x: Int, y: Int, cols: Int, rows: Int
    public init(x: Int, y: Int, cols: Int, rows: Int) { self.x = x; self.y = y; self.cols = cols; self.rows = rows }
}

/// Direction children are arranged in.
public enum LayoutAxis: Equatable, Sendable {
    /// `{ … }`: children side by side (tmux "left-right").
    case horizontal
    /// `[ … ]`: children stacked (tmux "top-bottom").
    case vertical
}

public indirect enum LayoutNode: Equatable, Sendable {
    case pane(PaneID, LayoutRect)
    case split(LayoutAxis, LayoutRect, [LayoutNode])

    public var rect: LayoutRect {
        switch self { case .pane(_, let r), .split(_, let r, _): r }
    }

    /// Pane ids in layout order (depth-first, left-to-right / top-to-bottom).
    public var paneIDs: [PaneID] {
        switch self {
        case .pane(let id, _): [id]
        case .split(_, _, let kids): kids.flatMap(\.paneIDs)
        }
    }
}

public enum LayoutError: Error, Equatable {
    case empty
    case badChecksum(expected: UInt16, actual: UInt16)
    case syntax(String, offset: Int)
}

/// A tmux window layout in the classic string format: `csum,WxH,x,y{…}` / `[…]` / `,paneid`.
/// Note: tmux 3.8 can also emit JSON layouts, but only to clients that enable `new-layouts`; we do not.
public struct Layout: Equatable, Sendable {
    public var root: LayoutNode
    public init(root: LayoutNode) { self.root = root }

    /// tmux's layout checksum (rotate-right-by-one-and-add over the bytes of the body).
    public static func checksum(of body: String) -> UInt16 {
        var csum: UInt16 = 0
        for b in body.utf8 {
            csum = (csum >> 1) | ((csum & 1) << 15)
            csum = csum &+ UInt16(b)
        }
        return csum
    }

    /// Parses `checksum,body`. Pass `validateChecksum: false` for hand-written test input.
    public static func parse(_ string: String, validateChecksum: Bool = true) throws -> Layout {
        let s = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw LayoutError.empty }
        guard let comma = s.firstIndex(of: ","), s.distance(from: s.startIndex, to: comma) == 4,
              let expected = UInt16(s[s.startIndex..<comma], radix: 16)
        else { throw LayoutError.syntax("missing 4-digit hex checksum", offset: 0) }
        let body = String(s[s.index(after: comma)...])
        if validateChecksum {
            let actual = checksum(of: body)
            guard actual == expected else { throw LayoutError.badChecksum(expected: expected, actual: actual) }
        }
        var p = Parser(bytes: Array(body.utf8))
        let root = try p.node()
        guard p.atEnd else { throw LayoutError.syntax("trailing characters", offset: p.pos) }
        return Layout(root: root)
    }

    /// Serialises to tmux's string form including the checksum, e.g. for `select-layout`.
    public func serialized() -> String {
        let body = Self.body(of: root)
        return String(format: "%04x", Self.checksum(of: body)) + "," + body
    }

    private static func body(of node: LayoutNode) -> String {
        func head(_ r: LayoutRect) -> String { "\(r.cols)x\(r.rows),\(r.x),\(r.y)" }
        switch node {
        case .pane(let id, let r): return head(r) + ",\(id.rawValue)"
        case .split(let axis, let r, let kids):
            let (open, close) = axis == .horizontal ? ("{", "}") : ("[", "]")
            return head(r) + open + kids.map(body(of:)).joined(separator: ",") + close
        }
    }

    private struct Parser {
        let bytes: [UInt8]
        var pos = 0
        init(bytes: [UInt8]) { self.bytes = bytes }
        var atEnd: Bool { pos >= bytes.count }

        mutating func int() throws -> Int {
            let start = pos
            while pos < bytes.count, bytes[pos] >= 0x30, bytes[pos] <= 0x39 { pos += 1 }
            guard pos > start, let v = Int(String(decoding: bytes[start..<pos], as: UTF8.self))
            else { throw LayoutError.syntax("expected number", offset: start) }
            return v
        }
        mutating func expect(_ c: Character) throws {
            guard pos < bytes.count, bytes[pos] == c.asciiValue! else {
                throw LayoutError.syntax("expected '\(c)'", offset: pos)
            }
            pos += 1
        }

        mutating func node() throws -> LayoutNode {
            let cols = try int(); try expect("x")
            let rows = try int(); try expect(",")
            let x = try int(); try expect(",")
            let y = try int()
            let rect = LayoutRect(x: x, y: y, cols: cols, rows: rows)
            guard pos < bytes.count else { throw LayoutError.syntax("unexpected end", offset: pos) }
            switch bytes[pos] {
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                let horizontal = bytes[pos] == UInt8(ascii: "{")
                pos += 1
                var kids = [try node()]
                while pos < bytes.count, bytes[pos] == UInt8(ascii: ",") { pos += 1; kids.append(try node()) }
                try expect(horizontal ? "}" : "]")
                return .split(horizontal ? .horizontal : .vertical, rect, kids)
            case UInt8(ascii: ","):
                pos += 1
                return .pane(PaneID(try int()), rect)
            default:
                throw LayoutError.syntax("expected '{', '[' or ','", offset: pos)
            }
        }
    }
}
