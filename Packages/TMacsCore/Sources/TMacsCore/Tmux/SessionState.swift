import Foundation

public struct WindowState: Equatable, Sendable, Identifiable {
    public var id: WindowID
    public var index: Int
    public var name: String
    /// tmux `window_flags`, e.g. `*` current, `-` last, `Z` zoomed, `#` activity, `!` bell.
    public var flags: String
    public var layout: Layout?
    /// What is actually shown: differs from `layout` while a pane is zoomed.
    public var visibleLayout: Layout?
    public var activePane: PaneID?

    public init(id: WindowID, index: Int = 0, name: String = "", flags: String = "",
                layout: Layout? = nil, visibleLayout: Layout? = nil, activePane: PaneID? = nil) {
        self.id = id; self.index = index; self.name = name; self.flags = flags
        self.layout = layout; self.visibleLayout = visibleLayout; self.activePane = activePane
    }

    public var isZoomed: Bool { flags.contains("Z") }
    public var hasBell: Bool { flags.contains("!") }
    public var hasActivity: Bool { flags.contains("#") }
    public var paneIDs: [PaneID] { layout?.root.paneIDs ?? [] }
}

/// Pure model of one attached tmux session, updated by control-mode notifications.
public struct SessionState: Equatable, Sendable {
    /// Work the owner must do because a notification did not carry enough information.
    public enum Effect: Equatable, Sendable {
        /// Re-query `list-windows` (window added/closed, session switched, unparsable layout).
        case refreshWindows
    }

    public var sessionID: SessionID?
    public var name: String
    public var windows: [WindowID: WindowState]
    public var activeWindow: WindowID?
    public private(set) var exited = false
    public private(set) var exitReason: String?

    public init(sessionID: SessionID? = nil, name: String = "", windows: [WindowState] = [], activeWindow: WindowID? = nil) {
        self.sessionID = sessionID; self.name = name
        self.windows = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
        self.activeWindow = activeWindow
    }

    /// Windows in tab order.
    public var orderedWindows: [WindowState] {
        windows.values.sorted { ($0.index, $0.id) < ($1.index, $1.id) }
    }

    public func windowID(containing pane: PaneID) -> WindowID? {
        windows.values.first { $0.paneIDs.contains(pane) }?.id
    }

    /// Replaces the window list from a fresh `list-windows`, keeping everything else.
    public mutating func replaceWindows(_ new: [WindowState]) {
        windows = Dictionary(uniqueKeysWithValues: new.map { ($0.id, $0) })
        if let active = new.first(where: { $0.flags.contains("*") })?.id { activeWindow = active }
        else if let a = activeWindow, windows[a] == nil { activeWindow = orderedWindows.first?.id }
    }

    @discardableResult
    public mutating func apply(_ event: ControlEvent) -> [Effect] {
        switch event {
        case .windowAdd(let w):
            // Placeholder so that events racing ahead of the refresh (rename, layout) have somewhere to land.
            if windows[w] == nil { windows[w] = WindowState(id: w, index: (windows.values.map(\.index).max() ?? -1) + 1) }
            return [.refreshWindows]

        case .windowClose(let w):
            windows[w] = nil
            if activeWindow == w { activeWindow = orderedWindows.first?.id }
            return [.refreshWindows]

        case .windowRenamed(let w, let name):
            windows[w]?.name = name

        case .windowPaneChanged(let w, let pane):
            // May arrive before the layout-change that introduces the pane; keep it regardless.
            windows[w]?.activePane = pane

        case .layoutChange(let w, let layoutString, let visibleString, let flags):
            guard let layout = try? Layout.parse(layoutString) else { return [.refreshWindows] }
            var win = windows[w] ?? WindowState(id: w, index: windows.count)
            win.layout = layout
            win.visibleLayout = visibleString.flatMap { try? Layout.parse($0) } ?? layout
            if let flags { win.flags = flags }
            if let a = win.activePane, !layout.root.paneIDs.contains(a) { win.activePane = nil }
            if win.activePane == nil { win.activePane = layout.root.paneIDs.first }
            windows[w] = win
            if windows.count == 1 { activeWindow = activeWindow ?? w }

        case .sessionWindowChanged(let s, let w):
            if sessionID == nil || sessionID == s { activeWindow = w }

        case .sessionChanged(let s, let name):
            let switched = sessionID != nil && sessionID != s
            sessionID = s; self.name = name
            if switched { return [.refreshWindows] }

        case .sessionRenamed(let name):
            self.name = name

        case .exit(let reason):
            exited = true; exitReason = reason

        case .unlinkedWindowClose(let w):
            // tmux 2.x reports a window killed from the command line as `%unlinked-window-close` even when it
            // belonged to this session (it is already unlinked when the notification is built). Window ids are
            // global, so drop it if we hold it and let a refresh settle the truth.
            guard windows[w] != nil else { break }
            windows[w] = nil
            if activeWindow == w { activeWindow = orderedWindows.first?.id }
            return [.refreshWindows]

        case .unlinkedWindowRenamed(let w, let name):
            windows[w]?.name = name

        case .output, .extendedOutput, .reply, .unlinkedWindowAdd,
             .sessionsChanged, .clientSessionChanged, .clientDetached, .paneModeChanged, .pause, .resume,
             .subscriptionChanged, .unknown:
            break
        }
        return []
    }
}
