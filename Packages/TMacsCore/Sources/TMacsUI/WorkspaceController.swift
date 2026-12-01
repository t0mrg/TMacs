import AppKit
import Observation
import TMacsCore

/// Owns everything the workspace window needs: the tmux model, one `PaneTerminal` per pane, viewport
/// size sync and the user-level commands (split, close, new window, …).
@MainActor @Observable
public final class WorkspaceController {
    public private(set) var model: TmuxSessionModel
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

    @ObservationIgnored var terminals: [PaneID: PaneTerminal] = [:]
    @ObservationIgnored private var viewport: (cols: Int, rows: Int)?
    @ObservationIgnored private var sentViewport: (cols: Int, rows: Int)?
    @ObservationIgnored private var resizeTask: Task<Void, Never>?
    /// Window being dragged in the tab bar (drag payload is just a marker).
    public var draggingWindow: WindowID?
    @ObservationIgnored var resizeDrag = ResizeDrag()
    /// Clickable regions of the tab bar (tabs, + button), so the rest of the bar can act as the window's title bar.
    @ObservationIgnored var tabBarHitFrames: [CGRect] = []
    @ObservationIgnored private var superviseTask: Task<Void, Never>?
    @ObservationIgnored private var transport: (any ControlTransport)?
    @ObservationIgnored private var factory: ConnectionFactory?
    @ObservationIgnored private var closing = false
    @ObservationIgnored private var wake: CheckedContinuation<Void, Never>?
    /// Delays between reconnect attempts (the last one repeats).
    @ObservationIgnored public var backoff: [TimeInterval] = [1, 2, 4, 8, 16, 30]

    public typealias ConnectionFactory = @Sendable () throws -> (client: ControlClient, transport: any ControlTransport)

    /// Where the connection stands, for the overlay.
    public enum ConnectionState: Equatable, Sendable {
        case connecting
        case connected
        /// The link dropped; the next attempt starts at `retryAt`.
        case reconnecting(attempt: Int, retryAt: Date)
        /// tmux ended the session (detached, killed, server exit). Not retried automatically.
        case ended(String?)
        /// The connection could not be made (or cannot be remade without the user's help).
        case failed(ConnectionFailure)
    }
    public private(set) var connection: ConnectionState = .connecting
    /// Bumped whenever a new tmux connection replaces the old one, so views drop stale per-pane state.
    public private(set) var generation = 0
    /// The ssh host (alias) this workspace is connected to, when it was created by `connect`.
    public private(set) var host: String?
    /// Set by the app to open a remote file window.
    @ObservationIgnored public var openRemoteFile: ((RemoteFileRequest) -> Void)?

    public var client: ControlClient { model.client }

    public init(client: ControlClient, transport: (any ControlTransport)? = nil, factory: ConnectionFactory? = nil) {
        self.transport = transport
        self.factory = factory
        model = TmuxSessionModel(client: client)
        cell = CellMetrics.measure()
        attach(model)
    }

    private func attach(_ model: TmuxSessionModel) {
        model.onPaneOutput = { [weak self] pane, bytes in self?.terminal(for: pane).receive(bytes) }
    }

    /// Opens an ssh + `tmux -CC` connection using system ssh and starts the workspace.
    /// `environment` is added to ssh's environment (see `AskpassServer.environment(context:)`).
    public static func connect(host: String, session: String, sshConfigPath: String? = nil,
                               tmuxPath: String = "tmux", extraSSHOptions: [String] = [],
                               environment: [String: String] = [:]) throws -> WorkspaceController {
        let cmd = SSHCommand(host: host, sshConfigPath: sshConfigPath, tmuxPath: tmuxPath, mode: .attachOrCreate(session: session),
                             extraSSHOptions: extraSSHOptions)
        let arguments = try cmd.arguments()
        let factory: ConnectionFactory = {
            let transport = try PTYTransport(executable: SSHCommand.executable, arguments: arguments, environment: environment)
            return (ControlClient(transport: transport), transport)
        }
        let first = try factory()
        let controller = WorkspaceController(client: first.client, transport: first.transport, factory: factory)
        controller.host = host
        controller.start()
        return controller
    }

    // MARK: Connection supervision (#36, #38)

    public func start() {
        guard superviseTask == nil else { return }
        superviseTask = Task { [weak self] in await self?.supervise() }
    }

    private enum Outcome { case lost, exited(String?), failed(ConnectionFailure) }

    private func supervise() async {
        var attempt = 0
        var everReady = false
        while !closing && !Task.isCancelled {
            connection = attempt == 0 && !everReady ? .connecting : connection
            let outcome = await runSession()
            if closing { return }
            if model.didSync { everReady = true; attempt = 0 }
            switch outcome {
            case .exited(let reason):
                connection = .ended(reason); return
            case .failed(let f) where !(everReady && f.isTransient):
                connection = .failed(f); return
            case .failed, .lost:
                break
            }
            // Link dropped after we had a working session (or a transient failure while reconnecting): back off, retry.
            guard factory != nil else { connection = .ended(nil); return }
            while !closing && !Task.isCancelled {
                attempt += 1
                let delay = backoff[min(attempt - 1, backoff.count - 1)]
                connection = .reconnecting(attempt: attempt, retryAt: Date().addingTimeInterval(delay))
                await sleepUnlessWoken(delay)
                if closing { return }
                do { try installNewConnection(); break }
                catch { connection = .failed(ConnectionFailure(kind: .other, title: "Could not reconnect", detail: "\(error)", hint: nil)); return }
            }
        }
    }

    /// Runs the current connection until it ends and says how.
    private func runSession() async -> Outcome {
        let m = model
        let setup = Task { [weak self] in
            for _ in 0..<600 where m.phase == .connecting { try? await Task.sleep(for: .milliseconds(100)) }
            guard let self, m.phase == .ready, !Task.isCancelled else { return }
            self.connection = .connected
            await self.afterConnect()
        }
        await m.run()
        setup.cancel()
        if m.state.exited { return .exited(m.state.exitReason.flatMap { $0.isEmpty ? nil : $0 }) }
        let pty = transport as? PTYTransport
        if m.didSync {
            // Established connection dropped: ssh's last words (e.g. "Connection to x closed") are in the trailer.
            _ = pty
            return .lost
        }
        let failure = ConnectionFailure.classify(output: pty?.preamble ?? "", exitCode: pty?.exitStatus.flatMap { if case .exited(let c) = $0 { c } else { nil } })
        return .failed(failure)
    }

    private func installNewConnection() throws {
        guard let factory else { return }
        let (client, transport) = try factory()
        self.transport = transport
        let m = TmuxSessionModel(client: client)
        attach(m)
        resetTerminals()
        tmuxVersion = nil; versionUnknown = false; lastError = nil
        sentViewport = nil
        model = m
        generation += 1
        connection = .connecting
    }

    private func sleepUnlessWoken(_ seconds: TimeInterval) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            wake = c
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.resumeWake()
            }
        }
    }

    private func resumeWake() {
        guard let c = wake else { return }
        wake = nil
        c.resume()
    }

    /// Reconnect immediately (skips the countdown, or restarts after an ended/failed state).
    public func reconnectNow() {
        switch connection {
        case .reconnecting: resumeWake()
        case .ended, .failed:
            guard factory != nil, !closing else { return }
            superviseTask?.cancel()
            superviseTask = nil
            do { try installNewConnection() } catch { connection = .failed(ConnectionFailure(kind: .other, title: "Could not connect", detail: "\(error)", hint: nil)); return }
            start()
        default: break
        }
    }

    /// Test hook: drops the link the way a network failure would (without the user closing the window).
    func simulateConnectionLoss() { transport?.close() }

    private func afterConnect() async {
        await client.setErrorHandler { [weak self] lines in
            let text = lines.joined(separator: " ")
            Task { @MainActor in self?.lastError = text }
        }
        // `#{version}` does not exist in older tmux and expands to an empty string.
        if let v = try? await client.queryVersion() {
            tmuxVersion = v
            await client.setCompatibility(legacy: v.needsLegacyCommands)
        } else {
            // Empty `#{version}`: tmux older than 3.2 (2.7 and similar). Use the compatibility command forms.
            versionUnknown = true
            await client.setCompatibility(legacy: true)
        }
        await loadPrefixBindings()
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
        closing = true
        superviseTask?.cancel()
        resumeWake()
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
        t.onBackpressure = { [weak self] pause in self?.setOutputPaused(pause, pane: pane) }
        terminals[pane] = t
        Task { [client] in
            let capture = try? await client.capturePane(pane, history: min(Preferences.shared.scrollbackLines, 5000))
            t.finishRestore(with: capture)
        }
        return t
    }

    /// Asks tmux (3.2+) to hold back or resume a pane's output while the UI catches up.
    private func setOutputPaused(_ paused: Bool, pane: PaneID) {
        guard let v = tmuxVersion, v >= TmuxVersion(major: 3, minor: 2) else { return }
        Task { [client] in await client.fire("refresh-client -A \"\(pane):\(paused ? "pause" : "continue")\"") }
    }

    /// Forgets every terminal (a new connection restores each pane's screen from tmux).
    func resetTerminals() { terminals.removeAll() }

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

    func run(_ command: String) {
        Task { [weak self, client] in
            do { _ = try await client.send(command) } catch { self?.reportError(error) }
        }
    }

    /// Shows a tmux error in the tab bar's warning area.
    func reportError(_ error: Error) {
        if case TmuxError.commandFailed(let lines) = error { lastError = lines.joined(separator: " ") } else { lastError = "\(error)" }
    }

    public func selectWindow(_ id: WindowID) { run("select-window -t \(id)") }
    public func selectPane(_ id: PaneID) { run("select-pane -t \(id)") }
    public func newWindow() { run("new-window -c '#{pane_current_path}'") }
    public func closeWindow(_ id: WindowID) { if confirmClose("Close this tab?", "Its panes and running programs will be closed.") { run("kill-window -t \(id)") } }
    public func closePane(_ id: PaneID) { if confirmClose("Close this pane?", "The program running in it will be closed.") { run("kill-pane -t \(id)") } }

    /// Asks first when the "confirm before closing" preference is on.
    private func confirmClose(_ title: String, _ detail: String) -> Bool {
        guard Preferences.shared.confirmClose else { return true }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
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
