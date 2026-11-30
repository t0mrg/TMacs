import AppKit
import Observation
import TMacsCore

/// Owns everything the workspace window needs: the tmux model, one `PaneTerminal` per pane, viewport
/// size sync and the user-level commands (split, close, new window, …).
@MainActor @Observable
public final class WorkspaceController {
    public let model: TmuxSessionModel
    public var state: SessionState { model.state }
    public var phase: TmuxSessionModel.Phase { model.phase }

    /// Terminal cell size in points (measured once; see `CellMetrics`).
    public private(set) var cell: CGSize
    /// Window currently being renamed inline in the tab bar.
    public var renamingWindow: WindowID?
    /// Version of the server's tmux, once known (nil until the first query answers, or if it could not be parsed).
    public private(set) var tmuxVersion: TmuxVersion?
    /// Raw text from `tmux -V`-style query when it could not be parsed (older tmux lacks `#{version}`).
    public private(set) var versionUnknown = false
    /// The last error tmux reported for a command we did not wait on (resize, typing, ...).
    public private(set) var lastError: String?
    /// Size last sent to tmux, in cells.
    public private(set) var sentCells: (cols: Int, rows: Int)?
    /// Keep pane controls visible even without hover (used for snapshots; may become a preference).
    public var chromeAlwaysVisible = false

    /// True between the tmux prefix key and the key after it.
    public internal(set) var prefixPending = false
    @ObservationIgnored var prefixHandler = PrefixKeyHandler()

    @ObservationIgnored private var terminals: [PaneID: PaneTerminal] = [:]
    @ObservationIgnored private var viewport: (cols: Int, rows: Int)?
    @ObservationIgnored private var sentViewport: (cols: Int, rows: Int)?
    @ObservationIgnored private var resizeTask: Task<Void, Never>?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var transport: (any ControlTransport)?

    public var client: ControlClient { model.client }

    public init(client: ControlClient, transport: (any ControlTransport)? = nil) {
        self.transport = transport
        model = TmuxSessionModel(client: client)
        cell = CellMetrics.measure()
        model.onPaneOutput = { [weak self] pane, bytes in self?.terminal(for: pane).receive(bytes) }
    }

    /// Opens an ssh + `tmux -CC` connection using system ssh and starts the workspace.
    public static func connect(host: String, session: String, sshConfigPath: String? = nil,
                               tmuxPath: String = "tmux", extraSSHOptions: [String] = []) throws -> WorkspaceController {
        let cmd = SSHCommand(host: host, sshConfigPath: sshConfigPath, tmuxPath: tmuxPath, mode: .attachOrCreate(session: session),
                             extraSSHOptions: extraSSHOptions)
        let transport = try PTYTransport(executable: SSHCommand.executable, arguments: cmd.arguments())
        let controller = WorkspaceController(client: ControlClient(transport: transport), transport: transport)
        controller.start()
        return controller
    }

    public func start() {
        guard runTask == nil else { return }
        runTask = Task { [model] in await model.run() }
        Task { [weak self] in
            guard let self else { return }
            await self.client.setErrorHandler { [weak self] lines in
                let text = lines.joined(separator: " ")
                Task { @MainActor in self?.lastError = text }
            }
            for _ in 0..<300 where self.model.phase == .connecting { try? await Task.sleep(for: .milliseconds(100)) }
            guard self.model.phase == .ready else { return }
            // `#{version}` does not exist in older tmux and expands to an empty string.
            if let v = try? await self.client.queryVersion() {
                self.tmuxVersion = v
                await self.client.setCompatibility(legacy: v.needsLegacyCommands)
            } else {
                // Empty `#{version}`: tmux older than 3.2 (2.7 and similar). Use the compatibility command forms.
                self.versionUnknown = true
                await self.client.setCompatibility(legacy: true)
            }
            await self.loadPrefixBindings()
        }
    }

    /// One-line status for the tab bar: tmux version, size, problems.
    public var statusText: String {
        var parts: [String] = []
        if let v = tmuxVersion { parts.append("tmux \(v)") } else if versionUnknown { parts.append("tmux <3.2 (compat mode)") }
        if let c = sentCells { parts.append("\(c.cols)×\(c.rows)") }
        if prefixPending { parts.insert("prefix…", at: 0) }
        return parts.joined(separator: " · ")
    }

    /// A problem worth showing prominently (unsupported tmux, failed commands).
    public var warningText: String? {
        if let v = tmuxVersion, !v.isSupported { return "tmux \(v) is older than \(TmuxVersion.minimumSupported) and may not work" }
        return lastError.map { "tmux: \($0)" }
    }

    public func disconnect() {
        Task { await client.fire("detach-client") }
        transport?.close()
    }

    // MARK: Terminals

    /// The terminal for a pane, created (and its screen restored from tmux) on first use.
    func terminal(for pane: PaneID) -> PaneTerminal {
        if let t = terminals[pane] { return t }
        let t = PaneTerminal(id: pane)
        t.onInput = { [weak self] bytes in
            guard let self else { return }
            self.handleInput(bytes, pane: pane)
        }
        terminals[pane] = t
        Task { [client] in
            let capture = try? await client.capturePane(pane)
            t.finishRestore(with: capture)
        }
        return t
    }

    /// Drops terminals for panes that no longer exist in any window.
    func pruneTerminals() {
        let live = Set(state.windows.values.flatMap(\.paneIDs))
        guard model.phase == .ready else { return }
        for id in terminals.keys where !live.contains(id) { terminals[id] = nil }
    }

    /// The user clicked inside a pane: make it tmux's active pane if it is not already.
    func paneClicked(_ pane: PaneID) {
        guard let w = state.windowID(containing: pane), state.windows[w]?.activePane != pane else { return }
        selectPane(pane)
    }

    // MARK: Viewport (size sync, #20)

    /// Called by the canvas whenever its usable area (in whole cells) changes.
    func viewportChanged(cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return }
        viewport = (cols, rows)
        resizeTask?.cancel()
        resizeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))   // coalesce live-resize drags
            guard !Task.isCancelled, let self, let v = self.viewport else { return }
            if let s = self.sentViewport, s == v { return }
            self.sentViewport = v
            self.sentCells = v
            await self.client.resize(cols: v.cols, rows: v.rows)
        }
    }

    func updateCellSize(_ size: CGSize) {
        if size.width > 0, size.height > 0, size != cell { cell = size }
    }

    // MARK: Commands

    private func run(_ command: String) {
        Task { [client] in try? await client.send(command) }
    }

    public func selectWindow(_ id: WindowID) { run("select-window -t \(id)") }
    public func selectPane(_ id: PaneID) { run("select-pane -t \(id)") }
    public func newWindow() { run("new-window -c '#{pane_current_path}'") }
    public func closeWindow(_ id: WindowID) { run("kill-window -t \(id)") }
    public func closePane(_ id: PaneID) { run("kill-pane -t \(id)") }
    public func toggleZoom(_ id: PaneID) { run("resize-pane -Z -t \(id)") }

    /// `sideBySide`: new pane to the right (tmux `-h`); otherwise below (`-v`).
    public func splitPane(_ id: PaneID, sideBySide: Bool) {
        run("split-window \(sideBySide ? "-h" : "-v") -t \(id) -c '#{pane_current_path}'")
    }

    public func renameWindow(_ id: WindowID, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        guard !clean.isEmpty else { return }
        run("rename-window -t \(id) \(TmuxQuote.argument(clean))")
    }
}
