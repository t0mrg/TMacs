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

    public var exitStatus: PTYExitStatus? { lock.lock(); defer { lock.unlock() }; return _exitStatus }

    public init(executable: String, arguments: [String], environment: [String: String]? = nil,
                cols: Int = 80, rows: Int = 24) throws {
        let (stream, continuation) = AsyncStream<[UInt8]>.makeStream(bufferingPolicy: .unbounded)
        incoming = stream
        pty.onData = { continuation.yield($0) }
        pty.onExit = { [weak self] status in
            self?.lock.lock(); self?._exitStatus = status; self?.lock.unlock()
            continuation.finish()
        }
        try pty.start(executable: executable, arguments: arguments, environment: environment, cols: cols, rows: rows)
    }

    public func write(_ bytes: [UInt8]) { pty.write(bytes) }
    public func resizePTY(cols: Int, rows: Int) { pty.resize(cols: cols, rows: rows) }
    public func close() { pty.terminate() }
}
