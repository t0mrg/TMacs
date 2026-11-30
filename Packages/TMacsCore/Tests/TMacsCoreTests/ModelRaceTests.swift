import Foundation
import Testing
@testable import TMacsCore

/// A `list-windows` answer that was asked before a notification must not roll that notification back.
@MainActor @Suite struct ModelRaceTests {
    private func layout(_ body: String) -> String { String(format: "%04x", Layout.checksum(of: body)) + "," + body }

    private func line(_ id: Int, _ index: Int, _ name: String) -> String {
        let l = layout("80x24,0,0,\(id)")
        return "@\(id)|\(index)|\(index == 0 ? 1 : 0)|\(index == 0 ? "*" : "")|%\(id)|\(l)|\(l)|\(name)"
    }

    private func waitForWrites(_ t: MockTransport, _ n: Int) async throws {
        let deadline = Date().addingTimeInterval(5)
        while t.written.count < n, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(t.written.count >= n, "writes: \(t.written)")
    }

    private func waitUntil(_ cond: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !cond(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func staleRefreshDoesNotRollBackRename() async throws {
        let t = MockTransport()
        let model = TmuxSessionModel(client: ControlClient(transport: t))
        let run = Task { await model.run() }
        defer { run.cancel(); t.close() }

        // Attach block, then the two initial-sync replies.
        t.emit(MockTransport.attachBlock)
        try await waitForWrites(t, 1)
        t.emit(MockTransport.block(2, ["$0|work"]))
        try await waitForWrites(t, 2)
        t.emit(MockTransport.block(3, [line(0, 0, "zero")]))
        try await waitUntil { model.phase == .ready }
        #expect(model.state.orderedWindows.map(\.name) == ["zero"])

        // A window appears: the model asks for a fresh list (write #3)...
        t.emit("%window-add @1\n")
        try await waitForWrites(t, 3)
        // ...but before that answer arrives, the new window is renamed.
        t.emit("%window-renamed @1 fast\n")
        try await waitUntil { model.state.windows[WindowID(1)]?.name == "fast" }
        // The answer was computed before the rename and still says "stale".
        t.emit(MockTransport.block(4, [line(0, 0, "zero"), line(1, 1, "stale")]))
        // The model must discard it and ask again (write #4).
        try await waitForWrites(t, 4)
        #expect(model.state.windows[WindowID(1)]?.name == "fast", "stale list rolled the rename back")
        t.emit(MockTransport.block(5, [line(0, 0, "zero"), line(1, 1, "fast")]))
        try await waitUntil { model.state.windows.count == 2 && model.state.windows[WindowID(1)]?.layout != nil }
        #expect(model.state.orderedWindows.map(\.name) == ["zero", "fast"])
    }
}
