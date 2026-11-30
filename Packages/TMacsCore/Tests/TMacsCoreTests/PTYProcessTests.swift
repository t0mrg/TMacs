import Foundation
import Testing
@testable import TMacsCore

final class Collector: @unchecked Sendable {
    private let l = NSLock()
    private var bytes: [UInt8] = []
    private var status: PTYExitStatus?
    func add(_ b: [UInt8]) { l.lock(); bytes += b; l.unlock() }
    func finish(_ s: PTYExitStatus) { l.lock(); status = s; l.unlock() }
    var text: String { l.lock(); defer { l.unlock() }; return String(decoding: bytes, as: UTF8.self) }
    var exit: PTYExitStatus? { l.lock(); defer { l.unlock() }; return status }
}

private func run(_ exe: String, _ args: [String], cols: Int = 80, rows: Int = 24,
                 input: String? = nil, until: @Sendable (Collector) -> Bool = { $0.exit != nil }) async throws -> Collector {
    let c = Collector()
    let p = PTYProcess()
    p.onData = { c.add($0) }
    p.onExit = { c.finish($0) }
    try p.start(executable: exe, arguments: args, cols: cols, rows: rows)
    if let input { p.write(input) }
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline, !until(c) { try await Task.sleep(for: .milliseconds(20)) }
    p.terminate()
    return c
}

@Suite struct PTYProcessTests {
    @Test func capturesOutputAndExitCode() async throws {
        let c = try await run("/bin/sh", ["-c", "echo hello; exit 3"])
        #expect(c.text.contains("hello"))
        #expect(c.exit == .exited(3))
    }

    @Test func childHasControllingTTYWithRequestedSize() async throws {
        let c = try await run("/bin/stty", ["size"], cols: 100, rows: 30)
        #expect(c.text.contains("30 100"), "got: \(c.text.debugDescription) exit: \(String(describing: c.exit))")
        #expect(c.exit == .exited(0))
    }

    @Test func writeIsEchoedAndDelivered() async throws {
        let c = try await run("/bin/cat", [], input: "ping\n", until: { $0.text.contains("ping") })
        #expect(c.text.contains("ping"))
    }

    @Test func largeOutputIsFullyDeliveredBeforeExit() async throws {
        let c = try await run("/bin/sh", ["-c", "i=0; while [ $i -lt 5000 ]; do echo line-$i; i=$((i+1)); done"])
        #expect(c.text.contains("line-4999"))
        #expect(c.exit == .exited(0))
    }

    @Test func terminateHangsUpChild() async throws {
        let c = Collector()
        let p = PTYProcess()
        p.onData = { c.add($0) }
        p.onExit = { c.finish($0) }
        try p.start(executable: "/bin/sleep", arguments: ["30"])
        p.terminate()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, c.exit == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(c.exit == .signaled(SIGHUP))
    }

    @Test func spawnFailureThrows() {
        let p = PTYProcess()
        #expect(throws: PTYProcess.PTYError.self) {
            try p.start(executable: "/nonexistent/binary", arguments: [])
        }
    }

    @Test func resizeReachesChild() async throws {
        let c = Collector()
        let p = PTYProcess()
        p.onData = { c.add($0) }
        p.onExit = { c.finish($0) }
        try p.start(executable: "/bin/sh", arguments: ["-c", "read x; stty size"], cols: 80, rows: 24)
        p.resize(cols: 120, rows: 40)
        try await Task.sleep(for: .milliseconds(200))
        p.write("go\n")
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, c.exit == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(c.text.contains("40 120"), "got: \(c.text)")
    }
}
