import Foundation

/// A bidirectional byte pipe to a `tmux -CC` process (ssh in a pty in production, a mock in tests).
public protocol ControlTransport: Sendable {
    /// Bytes from the remote. The stream finishes when the connection ends.
    var incoming: AsyncStream<[UInt8]> { get }
    func write(_ bytes: [UInt8])
    func close()
}

/// `ControlTransport` backed by a child process on a pty.
public final class PTYTransport: ControlTransport, @unchecked Sendable {
    public let incoming: AsyncStream<[UInt8]>
    private let pty = PTYProcess()
    private let lock = NSLock()
    private var _exitStatus: PTYExitStatus?
    private var _tail: [UInt8] = []
    private var _preamble: [UInt8] = []
    private var _sawProtocol = false

    public var exitStatus: PTYExitStatus? { lock.lock(); defer { lock.unlock() }; return _exitStatus }

    public init(executable: String, arguments: [String], environment: [String: String]? = nil,
                cols: Int = 80, rows: Int = 24) throws {
        let (stream, continuation) = AsyncStream<[UInt8]>.makeStream(bufferingPolicy: .unbounded)
        incoming = stream
        pty.onData = { [weak self] bytes in
            self?.remember(bytes)
            continuation.yield(bytes)
        }
        pty.onExit = { [weak self] status in
            self?.lock.lock(); self?._exitStatus = status; self?.lock.unlock()
            continuation.finish()
        }
        try pty.start(executable: executable, arguments: arguments, environment: environment, cols: cols, rows: rows)
    }

    /// Everything printed before tmux's control protocol began (ssh prints its errors and prompts there).
    public var preamble: String { lock.lock(); defer { lock.unlock() }; return String(decoding: _preamble, as: UTF8.self) }
    /// The last bytes of output, for explaining why an established connection ended.
    public var trailer: String { lock.lock(); defer { lock.unlock() }; return String(decoding: _tail, as: UTF8.self) }

    private static let dcs: [UInt8] = [0x1b, 0x50, 0x31, 0x30, 0x30, 0x30, 0x70] // ESC P 1000p

    private func remember(_ bytes: [UInt8]) {
        lock.lock(); defer { lock.unlock() }
        if !_sawProtocol {
            _preamble += bytes
            if let r = _preamble.firstRange(of: Self.dcs) { _preamble.removeSubrange(r.lowerBound...); _sawProtocol = true }
            if _preamble.count > 8192 { _preamble.removeFirst(_preamble.count - 8192) }
        }
        _tail += bytes
        if _tail.count > 1024 { _tail.removeFirst(_tail.count - 1024) }
    }

    public func write(_ bytes: [UInt8]) { pty.write(bytes) }
    public func resizePTY(cols: Int, rows: Int) { pty.resize(cols: cols, rows: rows) }
    public func close() { pty.terminate() }
}
