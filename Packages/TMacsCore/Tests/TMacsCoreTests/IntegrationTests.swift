import Foundation
import Testing
@testable import TMacsCore

/// Requires `Tests/Integration/sshd.sh start` and TMACS_TEST_SSH_CONFIG pointing at its ssh_config.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] != nil))
struct IntegrationTests {
    static var config: String { ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"]! }

    static func connect(session: String) throws -> (ControlClient, PTYTransport) {
        let cmd = SSHCommand(host: "tmacs-test", sshConfigPath: config, mode: .attachOrCreate(session: session))
        let t = try PTYTransport(executable: SSHCommand.executable, arguments: cmd.arguments())
        return (ControlClient(transport: t), t)
    }

    @Test func versionAndListPanes() async throws {
        let (c, t) = try Self.connect(session: "tmacs-it-ver")
        await c.start()
        defer { Task { await c.fire("kill-session -t tmacs-it-ver"); t.close() } }
        let v = try #require(try await c.queryVersion())
        #expect(v.isSupported, "tmux \(v)")
        let panes = try await c.send("list-panes -F '#{pane_id}'")
        #expect(panes.count == 1 && PaneID(panes[0]) != nil)
    }

    @Test func inputRoundTripAndErrorReply() async throws {
        let (c, t) = try Self.connect(session: "tmacs-it-io")
        let events = c.events
        await c.start()
        defer { Task { await c.fire("kill-session -t tmacs-it-io"); t.close() } }
        let pane = try #require(try await c.send("list-panes -F '#{pane_id}'").first.flatMap { PaneID($0) })

        await #expect(throws: TmuxError.self) { try await c.send("no-such-command") }

        let seen = Box()
        let reader = Task { for await e in events { if case .output(_, let d) = e { seen.append(d) } } }
        defer { reader.cancel() }
        await c.sendInput(Array("echo spike-$((20+22))\r".utf8), to: pane)
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !seen.text.contains("spike-42\r\n") { try await Task.sleep(for: .milliseconds(100)) }
        #expect(seen.text.contains("spike-42"), "pane output was: \(seen.text)")
    }

    @Test func attachToMissingSessionEndsStream() async throws {
        let cmd = SSHCommand(host: "tmacs-test", sshConfigPath: Self.config, mode: .attach(session: "does-not-exist"))
        let t = try PTYTransport(executable: SSHCommand.executable, arguments: cmd.arguments())
        let c = ControlClient(transport: t)
        let events = c.events
        await c.start()
        for await _ in events {}   // finishes when ssh/tmux exits
        #expect(await c.isConnected == false)
    }
}

final class Box: @unchecked Sendable {
    private let l = NSLock(); private var b: [UInt8] = []
    func append(_ x: [UInt8]) { l.lock(); b += x; l.unlock() }
    var text: String { l.lock(); defer { l.unlock() }; return String(decoding: b, as: UTF8.self) }
}
