import Foundation

/// Events decoded from the tmux control-mode (`-CC`) stream.
public enum ControlEvent: Equatable, Sendable {
    /// `%output %pane data` with octal escapes already decoded.
    case output(pane: String, data: [UInt8])
    /// A command reply block (`%begin` … `%end`/`%error`).
    case reply(number: Int, success: Bool, lines: [String])
    /// Any other `%notification args`.
    case notification(name: String, args: String)
}

/// Incremental line parser for the control-mode stream. Feed arbitrary byte chunks.
public struct ControlParser: Sendable {
    private var buffer: [UInt8] = []
    private var block: (number: Int, lines: [String])?

    public init() {}

    public mutating func feed(_ bytes: [UInt8]) -> [ControlEvent] {
        buffer.append(contentsOf: bytes)
        var events: [ControlEvent] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            var line = Array(buffer[buffer.startIndex..<nl])
            buffer.removeSubrange(buffer.startIndex...nl)
            if line.last == 0x0D { line.removeLast() }
            if let e = parse(line: line) { events.append(e) }
        }
        return events
    }

    private mutating func parse(line raw: [UInt8]) -> ControlEvent? {
        var line = raw
        // -CC wraps the stream in a DCS: ESC P 1000p … ESC \
        let dcs: [UInt8] = [0x1B, 0x50, 0x31, 0x30, 0x30, 0x30, 0x70]
        if line.starts(with: dcs) { line.removeFirst(dcs.count) }

        if block != nil {
            if line.starts(with: Array("%end ".utf8)) || line.starts(with: Array("%error ".utf8)) {
                let ok = line.starts(with: Array("%end ".utf8))
                let b = block!; block = nil
                return .reply(number: b.number, success: ok, lines: b.lines)
            }
            block!.lines.append(String(decoding: line, as: UTF8.self))
            return nil
        }
        guard line.first == UInt8(ascii: "%") else { return nil }

        if line.starts(with: Array("%begin ".utf8)) {
            // %begin <time> <number> <flags>
            let parts = String(decoding: line, as: UTF8.self).split(separator: " ")
            block = (number: parts.count > 2 ? Int(parts[2]) ?? -1 : -1, lines: [])
            return nil
        }
        if line.starts(with: Array("%output ".utf8)) {
            let rest = line.dropFirst("%output ".count)
            guard let sp = rest.firstIndex(of: 0x20) else { return nil }
            let pane = String(decoding: rest[rest.startIndex..<sp], as: UTF8.self)
            let payload = Array(rest[rest.index(after: sp)...])
            return .output(pane: pane, data: Self.decodeOctal(payload))
        }
        let text = String(decoding: line.dropFirst(), as: UTF8.self)
        let name = text.prefix { $0 != " " }
        let args = text.dropFirst(name.count).drop { $0 == " " }
        return .notification(name: String(name), args: String(args))
    }

    /// Decodes tmux's `\ooo` octal escapes (used for bytes < 0x20 and backslash).
    public static func decodeOctal(_ input: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(input.count)
        func isOct(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x37 }
        var i = 0
        while i < input.count {
            if input[i] == 0x5C, i + 3 < input.count,
               isOct(input[i + 1]), isOct(input[i + 2]), isOct(input[i + 3]) {
                let v = Int(input[i + 1] - 0x30) << 6 | Int(input[i + 2] - 0x30) << 3 | Int(input[i + 3] - 0x30)
                out.append(UInt8(truncatingIfNeeded: v))
                i += 4
            } else {
                out.append(input[i]); i += 1
            }
        }
        return out
    }
}
