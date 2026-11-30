import Foundation

public enum TmuxError: Error, Equatable, Sendable {
    /// tmux answered with `%error`; the payload is the error text lines.
    case commandFailed([String])
    case disconnected
    /// The command contained a newline, which would desynchronise reply matching.
    case invalidCommand
}

/// Speaks tmux control mode over a `ControlTransport`.
///
/// Replies are matched to commands strictly in FIFO order. tmux answers the attach command
/// itself with an unsolicited `%begin`/`%end` block, so the queue starts with one discard slot.
public actor ControlClient {
    private enum Pending {
        case waiter(CheckedContinuation<[String], Error>)
        case discard
    }

    private let transport: any ControlTransport
    private var parser = ControlParser()
    private var pending: [Pending] = [.discard] // the attach command's own reply
    private var readTask: Task<Void, Never>?
    private(set) public var isConnected = true
    private var errorHandler: (@Sendable ([String]) -> Void)?

    /// All notifications except command replies (those complete `send`). Finishes on disconnect.
    public nonisolated let events: AsyncStream<ControlEvent>
    private let eventContinuation: AsyncStream<ControlEvent>.Continuation

    public init(transport: any ControlTransport) {
        self.transport = transport
        (events, eventContinuation) = AsyncStream<ControlEvent>.makeStream(bufferingPolicy: .unbounded)
    }

    /// Begins reading from the transport. Call once, after subscribing to `events`.
    public func start() {
        guard readTask == nil else { return }
        let incoming = transport.incoming
        readTask = Task { [weak self] in
            for await chunk in incoming { await self?.ingest(chunk) }
            await self?.streamEnded()
        }
    }

    public func close() { transport.close() }

    /// Called with tmux's error text when a command sent with `fire`/`sendInput`/`resize` (no caller waiting) fails,
    /// e.g. because the server's tmux is too old for `send-keys -H`.
    public func setErrorHandler(_ handler: (@Sendable ([String]) -> Void)?) { errorHandler = handler }

    // MARK: Commands

    /// Sends one tmux command and returns the reply lines. Throws `TmuxError.commandFailed` on `%error`.
    @discardableResult
    public func send(_ command: String) async throws -> [String] {
        guard isConnected else { throw TmuxError.disconnected }
        guard !command.contains("\n"), !command.contains("\r") else { throw TmuxError.invalidCommand }
        return try await withCheckedThrowingContinuation { continuation in
            pending.append(.waiter(continuation))
            transport.write(Array((command + "\n").utf8))
        }
    }

    /// Sends a command without waiting for (or reporting) its result.
    public func fire(_ command: String) {
        guard isConnected, !command.contains("\n"), !command.contains("\r") else { return }
        pending.append(.discard)
        transport.write(Array((command + "\n").utf8))
    }

    /// Types bytes into a pane via `send-keys -H` (safe for arbitrary data, including control bytes).
    public func sendInput(_ bytes: [UInt8], to pane: PaneID) {
        var i = 0
        while i < bytes.count {
            let chunk = bytes[i..<min(i + Self.inputChunk, bytes.count)]
            fire("send-keys -H -t \(pane) " + chunk.map { String(format: "%02x", $0) }.joined(separator: " "))
            i += Self.inputChunk
        }
    }

    public func resize(cols: Int, rows: Int) {
        fire("refresh-client -C \(cols)x\(rows)")
    }

    public func queryVersion() async throws -> TmuxVersion? {
        let lines = try await send("display-message -p '#{version}'")
        return lines.first.flatMap { TmuxVersion(parsing: $0) }
    }

    static let inputChunk = 256

    // MARK: Reading

    private func ingest(_ chunk: [UInt8]) {
        for event in parser.feed(chunk) {
            if case .reply(let reply) = event {
                complete(with: reply)
            } else {
                eventContinuation.yield(event)
            }
        }
    }

    private func complete(with reply: CommandReply) {
        guard !pending.isEmpty else { return } // unexpected block; nothing waits on it
        switch pending.removeFirst() {
        case .discard:
            if !reply.success { errorHandler?(reply.lines) }
        case .waiter(let c):
            if reply.success { c.resume(returning: reply.lines) } else { c.resume(throwing: TmuxError.commandFailed(reply.lines)) }
        }
    }

    private func streamEnded() {
        isConnected = false
        for p in pending { if case .waiter(let c) = p { c.resume(throwing: TmuxError.disconnected) } }
        pending.removeAll()
        eventContinuation.finish()
    }
}
