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
        let sess = uniqueSession("tmacs-it-ver")
        let (c, t) = try Self.connect(session: sess)
        await c.start()
        defer { Task { await c.fire("kill-session -t \(sess)"); t.close() } }
        let v = try #require(try await c.queryVersion())
        #expect(v.isSupported, "tmux \(v)")
        let panes = try await c.send("list-panes -F '#{pane_id}'")
        #expect(panes.count == 1 && PaneID(panes[0]) != nil)
    }

    @Test func inputRoundTripAndErrorReply() async throws {
        let sess = uniqueSession("tmacs-it-io")
        let (c, t) = try Self.connect(session: sess)
        let events = c.events
        await c.start()
        defer { Task { await c.fire("kill-session -t \(sess)"); t.close() } }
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

    @Test @MainActor func modelSyncsSplitsAndCapture() async throws {
        let sess = uniqueSession("tmacs-it-model")
        let (c, t) = try Self.connect(session: sess)
        let model = TmuxSessionModel(client: c)
        let runTask = Task { await model.run() }
        defer { Task { await c.fire("kill-session -t \(sess)"); t.close(); runTask.cancel() } }

        func wait(_ what: String, _ cond: @MainActor () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline, !cond() { try await Task.sleep(for: .milliseconds(50)) }
            #expect(cond(), "timed out waiting for \(what)")
        }

        try await wait("ready") { model.phase == .ready }
        #expect(model.state.name == sess)
        #expect(model.state.orderedWindows.count == 1)
        let first = try #require(model.state.orderedWindows.first)
        #expect(first.paneIDs.count == 1 && first.activePane == first.paneIDs.first)

        try await c.send("split-window -h")
        try await wait("two panes") { model.state.windows[first.id]?.paneIDs.count == 2 }
        #expect(model.state.windows[first.id]?.layout?.root.rect.cols == 80)

        try await c.send("new-window -n second")
        try await wait("two windows") { model.state.orderedWindows.count == 2 }
        try await wait("second named") { model.state.orderedWindows.last?.name == "second" }

        try await c.send("rename-window -t \(model.state.orderedWindows.last!.id) renamed")
        try await wait("rename") { model.state.orderedWindows.last?.name == "renamed" }

        let pane = try #require(first.paneIDs.first)
        await c.sendInput(Array("echo capture-$((6*7))\r".utf8), to: pane)
        var cap = PaneCapture(lines: [], cursorX: 0, cursorY: 0, alternateScreen: false)
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !cap.lines.contains(where: { $0.contains("capture-42") }) {
            try await Task.sleep(for: .milliseconds(100))
            cap = try await c.capturePane(pane)
        }
        #expect(cap.lines.contains { $0.contains("capture-42") })
        #expect(cap.cursorY > 0)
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

/// Unique per run so a session left behind by an earlier run can never be re-attached.
func uniqueSession(_ base: String) -> String { base + "-" + String(UUID().uuidString.prefix(8)).lowercased() }

final class Box: @unchecked Sendable {
    private let l = NSLock(); private var b: [UInt8] = []
    func append(_ x: [UInt8]) { l.lock(); b += x; l.unlock() }
    var text: String { l.lock(); defer { l.unlock() }; return String(decoding: b, as: UTF8.self) }
}
