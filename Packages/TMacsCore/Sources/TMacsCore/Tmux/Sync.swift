import Foundation

/// Visible content of a pane, used to restore a terminal view after attaching.
public struct PaneCapture: Equatable, Sendable {
    public var lines: [String]
    public var cursorX: Int
    public var cursorY: Int
    public var alternateScreen: Bool

    /// Bytes that, fed to a fresh terminal of the pane's size, reproduce the capture and cursor.
    public var terminalBytes: [UInt8] {
        var s = "\u{1B}[H\u{1B}[2J" + lines.joined(separator: "\r\n")
        s += "\u{1B}[\(cursorY + 1);\(cursorX + 1)H"
        return Array(s.utf8)
    }
}

extension WindowState {
    /// Format for `list-windows`. tmux replaces control characters (including tab) in format output
    /// with `_`, so fields are `|`-separated with the free-text name last.
    public static let listFormat =
        "#{window_id}|#{window_index}|#{window_active}|#{window_flags}|#{pane_id}|#{window_layout}|#{window_visible_layout}|#{window_name}"

    /// Parses one line produced with `listFormat`.
    public init?(listLine line: String) {
        let f = line.split(separator: "|", maxSplits: 7, omittingEmptySubsequences: false)
        guard f.count == 8, let id = WindowID(f[0]), let index = Int(f[1]) else { return nil }
        guard let layout = try? Layout.parse(String(f[5])) else { return nil }
        self.init(id: id, index: index, name: String(f[7]), flags: String(f[3]),
                  layout: layout, visibleLayout: (try? Layout.parse(String(f[6]))) ?? layout,
                  activePane: PaneID(f[4]))
    }
}

extension ControlClient {
    public func fetchWindows() async throws -> [WindowState] {
        try await send("list-windows -F '\(WindowState.listFormat)'").compactMap { WindowState(listLine: $0) }
    }

    /// Reads session identity and all windows (with layouts and active panes).
    public func fetchSessionState() async throws -> SessionState {
        let info = try await send("display-message -p '#{session_id}|#{session_name}'").first ?? ""
        let parts = info.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        let windows = try await fetchWindows()
        var state = SessionState(sessionID: parts.first.flatMap { SessionID($0) },
                                 name: parts.count > 1 ? String(parts[1]) : "", windows: windows)
        state.replaceWindows(windows)
        return state
    }

    /// Captures a pane's visible screen (with escape sequences) and cursor position.
    /// With `history` > 0 the pane's scrollback (up to that many lines) is included before the visible screen,
    /// so feeding the result into a terminal seeds its scrollback too. Alternate-screen apps have no history.
    public func capturePane(_ pane: PaneID, history: Int = 0) async throws -> PaneCapture {
        let meta = try await send("display-message -p -t \(pane) '#{cursor_x}|#{cursor_y}|#{alternate_on}'").first ?? "0|0|0"
        let m = meta.split(separator: "|")
        let alternate = m.count > 2 && m[2] == "1"
        let start = history > 0 && !alternate ? " -S -\(history)" : ""
        let lines = try await send("capture-pane -p -e -J\(start) -t \(pane)")
        return PaneCapture(lines: lines, cursorX: m.count > 0 ? Int(m[0]) ?? 0 : 0,
                           cursorY: m.count > 1 ? Int(m[1]) ?? 0 : 0, alternateScreen: m.count > 2 && m[2] == "1")
    }
}
