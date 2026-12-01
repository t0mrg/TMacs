import AppKit
import SwiftUI
import TMacsCore

/// State for a divider drag: only the newest requested size is sent, one command at a time.
struct ResizeDrag {
    var pending: String?
    var running = false
}

/// User-level actions beyond the basics: pane resizing and rearranging, tab ordering, navigation.
extension WorkspaceController {
    // MARK: Divider dragging (#40)

    /// Asks tmux to make `pane` `size` cells wide (side-by-side split) or tall (stacked). Newest request wins.
    func resizePane(_ pane: PaneID, axis: LayoutAxis, to size: Int) {
        guard size >= 1 else { return }
        resizeDrag.pending = "resize-pane -t \(pane) \(axis == .horizontal ? "-x" : "-y") \(size)"
        guard !resizeDrag.running else { return }
        resizeDrag.running = true
        Task { [weak self] in
            while let self, let cmd = self.resizeDrag.pending {
                self.resizeDrag.pending = nil
                _ = try? await self.client.send(cmd)
            }
            self?.resizeDrag.running = false
        }
    }

    /// Current size in cells of a pane along an axis, from the active window's layout.
    func paneSize(_ pane: PaneID, axis: LayoutAxis) -> Int? {
        guard let wid = state.activeWindow, let win = state.windows[wid], let layout = win.visibleLayout ?? win.layout,
              let r = LayoutGeometry.paneFrames(layout.root).first(where: { $0.pane == pane })?.rect else { return nil }
        return axis == .horizontal ? r.cols : r.rows
    }

    // MARK: Rearranging panes (#41)

    typealias DropZone = PaneDropZone

    /// Moves `source` next to `target` (edge zones) or swaps the two (centre). Edge moves are planned on our side
    /// (see `LayoutEdit`) because `join-pane` refuses to move a pane within its own window on older tmux.
    func movePane(_ source: PaneID, onto target: PaneID, zone: DropZone) {
        guard source != target else { return }
        if zone == .center { run("swap-pane -s \(source) -t \(target)"); return }
        guard let wid = state.activeWindow, let win = state.windows[wid], !win.isZoomed,
              let layout = win.layout ?? win.visibleLayout,
              let plan = LayoutEdit.planMove(layout, source: source, target: target, zone: zone) else { return }
        runSequence(plan.commands)
    }

    /// Runs commands one after another, stopping at the first failure and showing tmux's message.
    func runSequence(_ commands: [String]) {
        Task { [weak self] in
            guard let self else { return }
            for c in commands {
                do { _ = try await self.client.send(c) } catch {
                    self.reportError(error)
                    break
                }
            }
            self.model.requestRefresh()
        }
    }

    // MARK: Tab order (#42)

    /// Moves a window so it takes the position of `target`, shifting the ones in between (via adjacent swaps).
    func moveWindow(_ source: WindowID, to target: WindowID) {
        let order = state.orderedWindows.map(\.id)
        guard source != target, let from = order.firstIndex(of: source), let to = order.firstIndex(of: target) else { return }
        let step = from < to ? 1 : -1
        var commands: [String] = []
        var i = from
        while i != to {
            i += step
            commands.append("swap-window -d -s \(source) -t \(order[i])")
        }
        Task { [weak self] in
            guard let self else { return }
            for c in commands { _ = try? await self.client.send(c) }
            self.model.requestRefresh()
        }
    }

    // MARK: Navigation (#44)

    /// Selects the nth window in tab order (1-based).
    public func selectWindow(number n: Int) {
        let order = state.orderedWindows
        guard n >= 1, n <= order.count else { return }
        selectWindow(order[n - 1].id)
    }

    public func nextWindow() { run("next-window") }
    public func previousWindow() { run("previous-window") }
    public func nextPane() { run("select-pane -t :.+") }
    public func previousPane() { run("select-pane -t :.-") }

    public enum Direction: String { case left = "L", right = "R", up = "U", down = "D" }
    public func selectPane(_ d: Direction) { run("select-pane -\(d.rawValue)") }

    private var activePane: PaneID? { state.activeWindow.flatMap { state.windows[$0]?.activePane } }
    public func splitActivePane(sideBySide: Bool) { if let p = activePane { splitPane(p, sideBySide: sideBySide) } }
    public func closeActivePane() { if let p = activePane { closePane(p) } }
    public func closeActiveWindow() { if let w = state.activeWindow { closeWindow(w) } }
    public func toggleActiveZoom() { if let p = activePane { toggleZoom(p) } }
    // MARK: Remote files (E9)

    private func activePaneCwd() async -> String? {
        guard let p = activePane else { return nil }
        let line = (try? await client.send("display-message -p -t \(p) '#{pane_current_path}'"))?.first
        return line.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Opens the remote file window at the active pane's current directory.
    public func browseRemoteFiles() {
        guard let host, let open = openRemoteFile else { return }
        Task { open(RemoteFileRequest(host: host, path: await activePaneCwd() ?? "~")) }
    }

    /// Opens the path selected in the active pane (`file:line:col` is understood; relative paths use the pane's directory).
    public func openSelectedPath() {
        guard let host, let open = openRemoteFile, let p = activePane, let text = terminals[p]?.selectedText, let ref = PathReference.parse(text) else { NSSound.beep(); return }
        Task { open(RemoteFileRequest(host: host, path: ref.resolved(in: await activePaneCwd()), line: ref.line)) }
    }

    /// Asks for a path and opens it.
    public func openRemoteFilePrompt() {
        guard let host, let open = openRemoteFile else { return }
        Task { @MainActor in
            let cwd = await activePaneCwd()
            let alert = NSAlert()
            alert.messageText = "Open remote file or folder"
            alert.informativeText = "On \(host). Relative paths start from the active pane's directory."
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
            field.placeholderString = "~/notes.md or src/main.swift:42"
            alert.accessoryView = field
            alert.addButton(withTitle: "Open"); alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn, let ref = PathReference.parse(field.stringValue) else { return }
            open(RemoteFileRequest(host: host, path: ref.resolved(in: cwd), line: ref.line))
        }
    }

    public func renameActiveWindow() { renamingWindow = state.activeWindow }
}

/// Lets menu commands reach the controller of the key workspace window.
public struct WorkspaceFocusKey: FocusedValueKey { public typealias Value = WorkspaceController }
public extension FocusedValues {
    var workspace: WorkspaceController? {
        get { self[WorkspaceFocusKey.self] }
        set { self[WorkspaceFocusKey.self] = newValue }
    }
}

/// Menu commands for the workspace: tabs (tmux windows) and panes.
public struct WorkspaceCommands: Commands {
    @FocusedValue(\.workspace) private var workspace

    public init() {}

    /// Sends a text-finder action down the responder chain; the focused terminal shows its find bar.
    @MainActor static func find(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: item)
    }

    @MainActor static func showAbout() {
        let credits = NSMutableAttributedString(
            string: "A native macOS client for tmux over SSH, using tmux control mode.\n\nhttps://github.com/t0mrg/TMacs",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    public var body: some Commands {
        // Replaces the system Close item: ⌘W closes the focused pane like a terminal would.
        CommandGroup(replacing: .saveItem) {
            Button("Close Pane") { workspace?.closeActivePane() }.keyboardShortcut("w").disabled(workspace == nil)
            Button("Close Tab") { workspace?.closeActiveWindow() }.keyboardShortcut("w", modifiers: [.command, .shift]).disabled(workspace == nil)
        }
        CommandGroup(after: .textEditing) {
            Button("Find…") { WorkspaceCommands.find(.showFindInterface) }.keyboardShortcut("f")
            Button("Find Next") { WorkspaceCommands.find(.nextMatch) }.keyboardShortcut("g")
            Button("Find Previous") { WorkspaceCommands.find(.previousMatch) }.keyboardShortcut("g", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .appInfo) {
            Button("About TMacs") { WorkspaceCommands.showAbout() }
        }
        CommandMenu("Session") {
            Button("New Tab") { workspace?.newWindow() }.keyboardShortcut("t")
            Button("Rename Tab") { workspace?.renameActiveWindow() }.keyboardShortcut("r", modifiers: [.command, .shift])
            Divider()
            Button("Browse Remote Files Here") { workspace?.browseRemoteFiles() }.keyboardShortcut("b", modifiers: [.command, .option])
            Button("Open Selected Path") { workspace?.openSelectedPath() }.keyboardShortcut("o", modifiers: [.command, .option])
            Button("Open Remote File…") { workspace?.openRemoteFilePrompt() }.keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Button("Next Tab") { workspace?.nextWindow() }.keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Tab") { workspace?.previousWindow() }.keyboardShortcut("[", modifiers: [.command, .shift])
            ForEach(1...9, id: \.self) { n in
                Button("Select Tab \(n)") { workspace?.selectWindow(number: n) }
                    .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .command)
            }
            Divider()
            Button("Split Right") { workspace?.splitActivePane(sideBySide: true) }.keyboardShortcut("d")
            Button("Split Down") { workspace?.splitActivePane(sideBySide: false) }.keyboardShortcut("d", modifiers: [.command, .shift])
            Button("Zoom Pane") { workspace?.toggleActiveZoom() }.keyboardShortcut(.return, modifiers: [.command, .shift])
            Divider()
            Button("Next Pane") { workspace?.nextPane() }.keyboardShortcut("]")
            Button("Previous Pane") { workspace?.previousPane() }.keyboardShortcut("[")
            Button("Pane Left") { workspace?.selectPane(.left) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Pane Right") { workspace?.selectPane(.right) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            Button("Pane Up") { workspace?.selectPane(.up) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Button("Pane Down") { workspace?.selectPane(.down) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
        }
    }
}
