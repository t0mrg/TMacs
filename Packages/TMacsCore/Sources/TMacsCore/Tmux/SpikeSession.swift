import Foundation

/// Spike glue (#4) kept alive until the real workspace UI (E3, #16) replaces it:
/// one ssh+tmux connection showing a single active pane, built on `ControlClient`.
public final class SpikeSession: @unchecked Sendable {
    private let lock = NSLock()
    private var client: ControlClient?
    private var transport: PTYTransport?
    private var pane: PaneID?

    /// Raw bytes for the active pane (initial capture, then live output).
    public var onPaneBytes: (@Sendable ([UInt8]) -> Void)?
    public var onExit: (@Sendable (Int32) -> Void)?
    public var onReady: (@Sendable (String) -> Void)?

    public init() {}

    public func connect(host: String, sshConfig: String? = nil, session: String = "tmacs-spike",
                        cols: Int = 80, rows: Int = 24) throws {
        let cmd = SSHCommand(host: host, sshConfigPath: sshConfig, mode: .attachOrCreate(session: session))
        let transport = try PTYTransport(executable: SSHCommand.executable, arguments: cmd.arguments(), cols: cols, rows: rows)
        let client = ControlClient(transport: transport)
        lock.lock(); self.transport = transport; self.client = client; lock.unlock()

        Task { [weak self] in
            await client.start()
            await client.resize(cols: cols, rows: rows)
            if let first = try? await client.send("list-panes -F '#{pane_id}'").first.flatMap({ PaneID($0) }),
               let capture = try? await client.send("capture-pane -p -e -J -t \(first)") {
                self?.setPane(first)
                self?.onPaneBytes?(Array(capture.joined(separator: "\r\n").utf8))
                self?.onReady?(first.description)
            }
        }
        Task { [weak self] in
            for await event in client.events {
                guard case .output(let p, let data) = event else { continue }
                if p == self?.activePane { self?.onPaneBytes?(data) }
            }
            if case .exited(let code)? = transport.exitStatus { self?.onExit?(code) } else { self?.onExit?(-1) }
        }
    }

    private func setPane(_ p: PaneID) { lock.withLock { pane = p } }
    private var activePane: PaneID? { lock.withLock { pane } }

    /// Sends user input to the active pane.
    public func sendInput(_ bytes: [UInt8]) {
        lock.lock(); let (c, p) = (client, pane); lock.unlock()
        guard let c, let p else { return }
        Task { await c.sendInput(bytes, to: p) }
    }

    public func resize(cols: Int, rows: Int) {
        lock.lock(); let (c, t) = (client, transport); lock.unlock()
        t?.resizePTY(cols: cols, rows: rows)
        if let c { Task { await c.resize(cols: cols, rows: rows) } }
    }

    public func disconnect() {
        lock.lock(); let (c, t) = (client, transport); lock.unlock()
        if let c { Task { await c.fire("detach-client") } }
        t?.close()
    }

    public func sendCommand(_ cmd: String) {
        lock.lock(); let c = client; lock.unlock()
        if let c { Task { await c.fire(cmd) } }
    }
}
