import Foundation
@testable import TMacsCore

/// In-memory transport: tests push remote bytes with `emit` and inspect what the client wrote.
final class MockTransport: ControlTransport, @unchecked Sendable {
    let incoming: AsyncStream<[UInt8]>
    private let continuation: AsyncStream<[UInt8]>.Continuation
    private let lock = NSLock()
    private var _written: [String] = []
    private var _closed = false
    /// Optional responder: given a written command line, returns bytes to emit.
    var responder: (@Sendable (String) -> String?)?

    init() {
        (incoming, continuation) = AsyncStream<[UInt8]>.makeStream(bufferingPolicy: .unbounded)
    }

    var written: [String] { lock.lock(); defer { lock.unlock() }; return _written }
    var closed: Bool { lock.lock(); defer { lock.unlock() }; return _closed }

    func write(_ bytes: [UInt8]) {
        let text = String(decoding: bytes, as: UTF8.self)
        lock.lock(); _written.append(text.hasSuffix("\n") ? String(text.dropLast()) : text); lock.unlock()
        if let r = responder, let out = r(String(text.dropLast())) { emit(out) }
    }

    func emit(_ text: String) { continuation.yield(Array(text.utf8)) }
    func close() { lock.lock(); _closed = true; lock.unlock(); continuation.finish() }
    func disconnect() { continuation.finish() }

    /// A complete reply block for command number `n`.
    static func block(_ n: Int, _ lines: [String] = [], error: Bool = false) -> String {
        "%begin 100 \(n) 1\n" + lines.map { $0 + "\n" }.joined() + "%\(error ? "error" : "end") 100 \(n) 1\n"
    }
    /// The unsolicited block tmux sends for the attach command.
    static let attachBlock = "\u{1B}P1000p%begin 99 1 0\n%end 99 1 0\n"
}
