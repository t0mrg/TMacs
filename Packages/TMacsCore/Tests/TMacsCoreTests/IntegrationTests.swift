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

    /// Runs a tmux command from a separate ssh connection, like a user at a shell prompt.
    static func externalTmux(_ args: String) async throws {
        _ = await SSHKeys.runAsync("/usr/bin/ssh", ["-F", config, "tmacs-test", "tmux " + args])
    }

    @Test @MainActor func windowKilledFromAnotherClientDisappears() async throws {
        let sess = uniqueSession("tmacs-it-kill")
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
        try await c.send("new-window -n two")
        try await c.send("new-window -n three")
        try await wait("three windows") { model.state.orderedWindows.count == 3 }
        try await wait("names") { model.state.orderedWindows.contains { $0.name == "two" } }
        let two = try #require(model.state.orderedWindows.first { $0.name == "two" })

        try await Self.externalTmux("kill-window -t \(two.id)")
        try await wait("window two gone") { model.state.windows[two.id] == nil && model.state.orderedWindows.count == 2 }

        // Killing the active window must also leave a valid active window.
        let active = try #require(model.state.activeWindow)
        try await Self.externalTmux("kill-window -t \(active)")
        try await wait("active gone") { model.state.windows[active] == nil && model.state.orderedWindows.count == 1 }
        #expect(model.state.activeWindow == model.state.orderedWindows.first?.id)
    }

    @Test func captureIncludesScrollbackWhenAsked() async throws {
        let sess = uniqueSession("tmacs-it-hist")
        let (c, t) = try Self.connect(session: sess)
        let events = c.events
        await c.start()
        defer { Task { await c.fire("kill-session -t \(sess)"); t.close() } }
        let pane = try #require(try await c.send("list-panes -F '#{pane_id}'").first.flatMap { PaneID($0) })
        let seen = Box()
        let reader = Task { for await e in events { if case .output(_, let d) = e { seen.append(d) } } }
        defer { reader.cancel() }
        await c.sendInput(Array("seq 1 150; echo hist-done\r".utf8), to: pane)
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !seen.text.contains("\r\nhist-done\r\n") { try await Task.sleep(for: .milliseconds(100)) }

        // The shell may still be redrawing its prompt: take both captures again until the screen has settled.
        var screen = try await c.capturePane(pane)
        var full = try await c.capturePane(pane, history: 1000)
        for _ in 0..<30 where Array(full.lines.suffix(screen.lines.count)) != screen.lines || full.cursorY != screen.cursorY {
            try await Task.sleep(for: .milliseconds(100))
            screen = try await c.capturePane(pane)
            full = try await c.capturePane(pane, history: 1000)
        }
        #expect(screen.lines.count <= 50 && !screen.lines.contains("1"))
        #expect(full.lines.count > screen.lines.count)
        #expect(full.lines.contains("1") && full.lines.contains("150"))
        // The visible screen is the tail of the full capture, and the cursor still refers to it.
        #expect(Array(full.lines.suffix(screen.lines.count)) == screen.lines)
        #expect(full.cursorY == screen.cursorY)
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

@Suite(.enabled(if: ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] != nil))
struct ProbeIntegrationTests {
    @Test func listsRealSessionsOverSharedConnection() async throws {
        let cfg = ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"]!
        let dir = "/tmp/tmacs-cm-" + String(UUID().uuidString.prefix(6))
        let probe = SSHProbe(sshConfigPath: cfg, controlDirectory: dir)
        let name = uniqueSession("tmacs-it-list")
        try await IntegrationTests.externalTmux("new-session -d -s \(name)")
        defer { Task { try? await IntegrationTests.externalTmux("kill-session -t \(name)") } }
        let result = await probe.listSessions(host: "tmacs-test")
        let found = try #require(result.sessions.first { $0.name == name })
        #expect(found.windows == 1 && !found.isAttached)
        // Second call reuses the master connection.
        #expect((await probe.listSessions(host: "tmacs-test")).sessions.contains { $0.name == name })
        let bad = await SSHProbe(sshConfigPath: cfg, controlDirectory: dir, connectTimeout: 3).listSessions(host: "tmacs-test", overrides: ["-o", "Port=1"])
        #expect(!bad.isReachable)
        _ = await SSHKeys.runAsync("/usr/bin/ssh", ["-F", cfg, "-o", "ControlPath=\(dir)/%C", "-O", "exit", "tmacs-test"])
    }
}
