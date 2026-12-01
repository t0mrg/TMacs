import AppKit
import Foundation
import Testing
import TMacsCore
@testable import TMacsUI

private typealias Harness = WorkspaceSnapshotTests.Harness

@MainActor
@Suite(.serialized, .serialUI, .enabled(if: ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] != nil))
struct LifecycleTests {
    private func session(_ tag: String) -> String { "tmacs-life-\(tag)-" + String(UUID().uuidString.prefix(8)).lowercased() }

    private func externalTmux(_ args: String) async throws {
        _ = await SSHKeys.runAsync("/usr/bin/ssh", ["-F", WorkspaceSnapshotTests.config, "tmacs-test", "tmux " + args])
    }

    private func capture(_ h: Harness) async -> String {
        guard let w = h.controller.state.activeWindow, let p = h.controller.state.windows[w]?.activePane,
              let c = try? await h.controller.client.capturePane(p) else { return "" }
        return c.lines.joined(separator: "\n")
    }

    @Test func reconnectsAfterConnectionLossAndRestoresScreen() async throws {
        let h = try Harness(session: session("re"))
        defer { Task { await h.cleanup() } }
        h.controller.backoff = [0.3]
        #expect(await h.until("connected") { h.controller.connection == .connected })
        #expect(await h.until("pane") { h.visiblePanes().count == 1 })
        let pane = try #require(h.visiblePanes().first?.terminal.id)
        // Wait for the shell's prompt: input typed before the shell starts can be lost on a slow machine.
        for _ in 0..<100 { if await !capture(h).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }; await h.pump(0.1) }
        await h.pump(0.5)
        await h.controller.client.sendInput(Array("echo before-$((20+22))\r".utf8), to: pane)
        for _ in 0..<50 { if await capture(h).contains("before-42") { break }; await h.pump(0.1) }
        #expect(await capture(h).contains("before-42"))

        h.controller.simulateConnectionLoss()
        #expect(await h.until("reconnecting") { if case .reconnecting = h.controller.connection { true } else { false } })
        #expect(await h.until("connected again", timeout: 20) { h.controller.connection == .connected && h.controller.generation == 1 && h.visiblePanes().count == 1 })
        for _ in 0..<50 { if await capture(h).contains("before-42") { break }; await h.pump(0.1) }
        #expect(await capture(h).contains("before-42"))
        // Typing works on the new connection.
        let pane2 = try #require(h.visiblePanes().first?.terminal.id)
        await h.controller.client.sendInput(Array("echo after-$((1+1))\r".utf8), to: pane2)
        for _ in 0..<50 { if await capture(h).contains("after-2") { break }; await h.pump(0.1) }
        #expect(await capture(h).contains("after-2"))
    }

    @Test func killedSessionShowsEndedAndCanBeRecreated() async throws {
        let name = session("kill")
        let h = try Harness(session: name)
        defer { Task { await h.cleanup() } }
        #expect(await h.until("connected") { h.controller.connection == .connected })
        try await externalTmux("kill-session -t \(name)")
        #expect(await h.until("ended") { if case .ended = h.controller.connection { true } else { false } })
        h.controller.reconnectNow()
        #expect(await h.until("recreated", timeout: 20) { h.controller.connection == .connected && h.visiblePanes().count == 1 })
    }

    @Test func unreachableHostFailsWithExplanation() async throws {
        let c = try WorkspaceController.connect(host: "no-such-host.invalid", session: "x", sshConfigPath: WorkspaceSnapshotTests.config)
        defer { c.disconnect() }
        for _ in 0..<150 { if case .failed = c.connection { break }; try await Task.sleep(for: .milliseconds(100)) }
        guard case .failed(let f) = c.connection else { Issue.record("connection was \(c.connection)"); return }
        #expect(f.kind == .unreachable && f.title == "Host not found", "\(f)")
    }

    @Test func floodOfOutputKeepsUIResponsiveAndNeverLosesData() async throws {
        let h = try Harness(session: session("flood"))
        defer { Task { await h.cleanup() } }
        #expect(await h.until("connected") { h.controller.connection == .connected })
        #expect(await h.until("version") { h.controller.tmuxVersion != nil })
        let pane = try #require(h.visiblePanes().first?.terminal.id)
        await h.controller.client.sendInput(Array("seq 1 300000; echo flood-$((1+1))-done\r".utf8), to: pane)
        for _ in 0..<150 { if await capture(h).contains("flood-2-done") { break }; await h.pump(0.1) }
        #expect(await capture(h).contains("flood-2-done"))
        #expect(h.controller.lastError == nil, "tmux error: \(h.controller.lastError ?? "")")
        // The terminal view itself shows the end of the output once the backlog is drained.
        let term = try #require(h.visiblePanes().first?.terminal)
        #expect(await h.until("drained", timeout: 30) { term.backlog == 0 })
    }
}

@MainActor
@Suite(.serialUI) struct BackpressureTests {
    @Test func slicesLargeInputAndSignalsPauseAndResume() async throws {
        _ = NSApplication.shared
        let t = PaneTerminal(id: PaneID(1))
        t.finishRestore(with: nil)
        var events: [Bool] = []
        t.onBackpressure = { events.append($0) }
        t.highWater = 100_000; t.lowWater = 20_000
        let chunk = [UInt8](repeating: 0x61, count: 50_000)
        for _ in 0..<6 { t.receive(chunk) }            // 300 KB queued at once
        #expect(t.backlog > t.highWater)
        #expect(events == [true])
        // The first slice is small: the main thread is not blocked by the whole backlog.
        for _ in 0..<3000 where t.backlog > 0 { Harness.spin(0.005); try await Task.sleep(for: .milliseconds(2)) }
        #expect(t.backlog == 0)
        #expect(events == [true, false])
    }
}
