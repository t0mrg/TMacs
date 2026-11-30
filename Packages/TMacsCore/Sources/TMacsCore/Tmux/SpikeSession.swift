import Foundation

/// Spike (#4): minimal tmux control-mode session over system ssh. Single active pane.
/// Throwaway-quality; superseded by the E2 ControlClient actor.
public final class SpikeSession: @unchecked Sendable {
    private let pty = PTYProcess()
    private let lock = NSLock()
    private var parser = ControlParser()
    private var pending: [@Sendable (Bool, [String]) -> Void] = []
    private var pane: PaneID?
    /// tmux emits one unsolicited %begin/%end block for the attach command itself; swallow it.
    private var swallowedInitialReply = false

    /// Raw bytes for the active pane (initial capture, then live output).
    public var onPaneBytes: (@Sendable ([UInt8]) -> Void)?
    public var onEvent: (@Sendable (ControlEvent) -> Void)?
    public var onExit: (@Sendable (Int32) -> Void)?
    public var onReady: (@Sendable (String) -> Void)?

    public init() {}

    public func connect(host: String, sshConfig: String? = nil, session: String = "tmacs-spike",
                        cols: Int = 80, rows: Int = 24) throws {
        var args = ["-tt"]
        if let sshConfig { args += ["-F", sshConfig] }
        args += [host, "tmux", "-CC", "new-session", "-A", "-s", session]
        pty.onData = { [weak self] bytes in self?.handle(bytes) }
        pty.onExit = { [weak self] status in
            if case .exited(let c) = status { self?.onExit?(c) } else { self?.onExit?(-1) }
        }
        try pty.start(executable: "/usr/bin/ssh", arguments: args, cols: cols, rows: rows)
        sendCommand("refresh-client -C \(cols)x\(rows)")
        sendCommand("list-panes -F '#{pane_id}'") { [weak self] ok, lines in
            guard let self, ok, let first = lines.first.flatMap({ PaneID($0) }) else { return }
            self.lock.lock(); self.pane = first; self.lock.unlock()
            self.sendCommand("capture-pane -p -e -J -t \(first.description)") { ok, lines in
                if ok { self.onPaneBytes?(Array(lines.joined(separator: "\r\n").utf8)) }
                self.onReady?(first.description)
            }
        }
    }

    private func handle(_ bytes: [UInt8]) {
        lock.lock()
        let events = parser.feed(bytes)
        lock.unlock()
        for event in events {
            onEvent?(event)
            switch event {
            case .output(let p, let data):
                lock.lock(); let active = pane; lock.unlock()
                if p == active { onPaneBytes?(data) }
            case .reply(let reply):
                let (ok, lines) = (reply.success, reply.lines)
                lock.lock()
                if !swallowedInitialReply { swallowedInitialReply = true; lock.unlock(); break }
                let cb = pending.isEmpty ? nil : pending.removeFirst()
                lock.unlock()
                cb?(ok, lines)
            default: break
            }
        }
    }

    @discardableResult
    public func sendCommand(_ cmd: String, completion: (@Sendable (Bool, [String]) -> Void)? = nil) -> Void {
        lock.lock(); pending.append(completion ?? { _, _ in }); lock.unlock()
        pty.write(cmd + "\n")
    }

    /// Sends user input to the active pane as hex bytes (robust for arbitrary data).
    public func sendInput(_ bytes: [UInt8]) {
        lock.lock(); let p = pane; lock.unlock()
        guard let p, !bytes.isEmpty else { return }
        let hex = bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
        sendCommand("send-keys -H -t \(p.description) \(hex)")
    }

    public func resize(cols: Int, rows: Int) {
        pty.resize(cols: cols, rows: rows)
        sendCommand("refresh-client -C \(cols)x\(rows)")
    }

    public func disconnect() {
        sendCommand("detach-client")
        pty.terminate()
    }
}
