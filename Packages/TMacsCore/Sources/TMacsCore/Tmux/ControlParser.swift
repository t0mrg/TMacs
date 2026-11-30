import Foundation

/// A command reply block (`%begin` … `%end`/`%error`).
public struct CommandReply: Equatable, Sendable {
    public var time: Int
    public var number: Int
    /// `%begin` flags: 1 when the reply answers a command sent by this client, 0 for tmux-originated
    /// blocks (e.g. the one emitted for the attach command itself).
    public var flags: Int
    public var success: Bool
    public var lines: [String]
}

/// Events decoded from the tmux control-mode (`-CC`) stream.
public enum ControlEvent: Equatable, Sendable {
    /// `%output %pane data`, octal escapes already decoded.
    case output(pane: PaneID, data: [UInt8])
    /// `%extended-output %pane age : data` (used with `pause-after`).
    case extendedOutput(pane: PaneID, ageMs: Int, data: [UInt8])
    case reply(CommandReply)

    case windowAdd(WindowID)
    case windowClose(WindowID)
    case windowRenamed(WindowID, name: String)
    case windowPaneChanged(WindowID, pane: PaneID)
    case unlinkedWindowAdd(WindowID)
    case unlinkedWindowClose(WindowID)
    case unlinkedWindowRenamed(WindowID, name: String)
    /// `%layout-change @w layout visible-layout flags`
    case layoutChange(WindowID, layout: String, visibleLayout: String?, flags: String?)
    case sessionChanged(SessionID, name: String)
    case sessionRenamed(name: String)
    case sessionWindowChanged(SessionID, WindowID)
    case sessionsChanged
    case clientSessionChanged(client: String, SessionID, name: String)
    case clientDetached(client: String)
    case paneModeChanged(PaneID)
    case pause(PaneID)
    case resume(PaneID)
    case subscriptionChanged(name: String, value: String)
    case exit(reason: String?)
    /// Any `%name args` this parser does not know (or could not parse).
    case unknown(name: String, args: String)
}

/// Incremental line parser for the control-mode stream. Feed arbitrary byte chunks.
public struct ControlParser: Sendable {
    private var buffer: [UInt8] = []
    private var block: (time: Int, number: Int, flags: Int, lines: [String])?

    public init() {}

    public mutating func feed(_ bytes: [UInt8]) -> [ControlEvent] {
        buffer.append(contentsOf: bytes)
        var events: [ControlEvent] = []
        var start = buffer.startIndex
        while let nl = buffer[start...].firstIndex(of: 0x0A) {
            var line = buffer[start..<nl]
            if line.last == 0x0D { line = line.dropLast() }
            if let e = parse(line: line) { events.append(e) }
            start = buffer.index(after: nl)
        }
        buffer.removeSubrange(buffer.startIndex..<start)
        return events
    }

    private static let dcs: [UInt8] = [0x1B, 0x50, 0x31, 0x30, 0x30, 0x30, 0x70] // ESC P 1000p

    private mutating func parse(line raw: ArraySlice<UInt8>) -> ControlEvent? {
        var line = raw
        // -CC wraps the stream in a DCS: ESC P 1000p … ESC \
        if line.starts(with: Self.dcs) { line = line.dropFirst(Self.dcs.count) }

        if let b = block {
            if line.starts(with: Array("%end ".utf8)) || line.starts(with: Array("%error ".utf8)) {
                block = nil
                return .reply(CommandReply(time: b.time, number: b.number, flags: b.flags,
                                           success: line.starts(with: Array("%end ".utf8)), lines: b.lines))
            }
            block!.lines.append(String(decoding: line, as: UTF8.self))
            return nil
        }
        guard line.first == UInt8(ascii: "%") else { return nil }

        // Split "%name rest" on the first space.
        let body = line.dropFirst()
        let sp = body.firstIndex(of: 0x20)
        let name = String(decoding: sp.map { body[body.startIndex..<$0] } ?? body, as: UTF8.self)
        let restBytes = sp.map { body[body.index(after: $0)...] } ?? ArraySlice<UInt8>()

        switch name {
        case "output":
            guard let s2 = restBytes.firstIndex(of: 0x20), let pane = PaneID(String(decoding: restBytes[restBytes.startIndex..<s2], as: UTF8.self))
            else { return .unknown(name: name, args: String(decoding: restBytes, as: UTF8.self)) }
            return .output(pane: pane, data: Self.decodeOctal(Array(restBytes[restBytes.index(after: s2)...])))
        case "extended-output":
            // "%pane age [more...] : data"
            let marker = Array(" : ".utf8)
            guard let r = Self.find(marker, in: restBytes) else { break }
            let head = String(decoding: restBytes[restBytes.startIndex..<r.lowerBound], as: UTF8.self).split(separator: " ")
            guard head.count >= 2, let pane = PaneID(head[0]), let age = Int(head[1]) else { break }
            return .extendedOutput(pane: pane, ageMs: age, data: Self.decodeOctal(Array(restBytes[r.upperBound...])))
        case "begin":
            let p = String(decoding: restBytes, as: UTF8.self).split(separator: " ")
            block = (time: p.first.flatMap { Int($0) } ?? 0, number: p.count > 1 ? Int(p[1]) ?? -1 : -1,
                     flags: p.count > 2 ? Int(p[2]) ?? 0 : 0, lines: [])
            return nil
        default: break
        }

        let args = String(decoding: restBytes, as: UTF8.self)
        return Self.parseNotification(name: name, args: args) ?? .unknown(name: name, args: args)
    }

    private static func parseNotification(name: String, args: String) -> ControlEvent? {
        let parts = args.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        func rest(after n: Int) -> String {
            var s = Substring(args)
            for _ in 0..<n { guard let i = s.firstIndex(of: " ") else { return "" }; s = s[s.index(after: i)...] }
            return String(s)
        }
        switch name {
        case "window-add": return WindowID(args).map(ControlEvent.windowAdd)
        case "window-close": return WindowID(args).map(ControlEvent.windowClose)
        case "unlinked-window-add": return WindowID(args).map(ControlEvent.unlinkedWindowAdd)
        case "unlinked-window-close": return WindowID(args).map(ControlEvent.unlinkedWindowClose)
        case "window-renamed":
            guard let w = parts.first.flatMap({ WindowID($0) }) else { return nil }
            return .windowRenamed(w, name: rest(after: 1))
        case "unlinked-window-renamed":
            guard let w = parts.first.flatMap({ WindowID($0) }) else { return nil }
            return .unlinkedWindowRenamed(w, name: rest(after: 1))
        case "window-pane-changed":
            let p = args.split(separator: " ")
            guard p.count == 2, let w = WindowID(p[0]), let pane = PaneID(p[1]) else { return nil }
            return .windowPaneChanged(w, pane: pane)
        case "layout-change":
            let p = args.split(separator: " ", omittingEmptySubsequences: true)
            guard p.count >= 2, let w = WindowID(p[0]) else { return nil }
            return .layoutChange(w, layout: String(p[1]),
                                 visibleLayout: p.count > 2 ? String(p[2]) : nil,
                                 flags: p.count > 3 ? String(p[3]) : nil)
        case "session-changed":
            guard let s = parts.first.flatMap({ SessionID($0) }) else { return nil }
            return .sessionChanged(s, name: rest(after: 1))
        case "session-renamed": return .sessionRenamed(name: args)
        case "session-window-changed":
            let p = args.split(separator: " ")
            guard p.count == 2, let s = SessionID(p[0]), let w = WindowID(p[1]) else { return nil }
            return .sessionWindowChanged(s, w)
        case "sessions-changed": return .sessionsChanged
        case "client-session-changed":
            let p = args.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
            guard p.count == 3, let s = SessionID(p[1]) else { return nil }
            return .clientSessionChanged(client: String(p[0]), s, name: String(p[2]))
        case "client-detached": return .clientDetached(client: args)
        case "pane-mode-changed": return PaneID(args).map(ControlEvent.paneModeChanged)
        case "pause": return PaneID(args).map(ControlEvent.pause)
        case "continue": return PaneID(args).map(ControlEvent.resume)
        case "subscription-changed":
            // "%subscription-changed name session window pane : value" (ids may be '-')
            guard let r = args.range(of: " : ") else { return nil }
            let head = args[args.startIndex..<r.lowerBound].split(separator: " ")
            guard let n = head.first else { return nil }
            return .subscriptionChanged(name: String(n), value: String(args[r.upperBound...]))
        case "exit": return .exit(reason: args.isEmpty ? nil : args)
        default: return nil
        }
    }

    private static func find(_ needle: [UInt8], in hay: ArraySlice<UInt8>) -> Range<Int>? {
        guard needle.count <= hay.count else { return nil }
        var i = hay.startIndex
        while i + needle.count <= hay.endIndex {
            if hay[i] == needle[0], hay[i..<(i + needle.count)].elementsEqual(needle) { return i..<(i + needle.count) }
            i += 1
        }
        return nil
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
