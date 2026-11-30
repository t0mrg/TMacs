import Foundation
import Testing
@testable import TMacsCore

private func collect(_ stream: AsyncStream<ControlEvent>, count: Int) async -> [ControlEvent] {
    var out: [ControlEvent] = []
    for await e in stream { out.append(e); if out.count == count { break } }
    return out
}

@Suite struct ControlClientTests {
    @Test func replyIsMatchedAfterAttachBlockIsDiscarded() async throws {
        let t = MockTransport()
        let counter = Counter()
        t.responder = { _ in MockTransport.block(counter.next(), ["ok"]) }
        let c = ControlClient(transport: t)
        await c.start()
        t.emit(MockTransport.attachBlock)
        #expect(try await c.send("list-sessions") == ["ok"])
        #expect(t.written == ["list-sessions"])
    }

    @Test func concurrentCommandsGetTheirOwnReplies() async throws {
        let t = MockTransport()
        t.responder = { cmd in MockTransport.block(1, ["reply-to:" + cmd]) }
        let c = ControlClient(transport: t)
        await c.start()
        t.emit(MockTransport.attachBlock)
        async let a = c.send("one"), b = c.send("two"), d = c.send("three")
        let results = try await [a, b, d]
        #expect(results == [["reply-to:one"], ["reply-to:two"], ["reply-to:three"]])
    }

    @Test func errorReplyThrowsAndLaterCommandsStillWork() async throws {
        let t = MockTransport()
        t.responder = { cmd in cmd == "bad" ? MockTransport.block(1, ["no such thing"], error: true) : MockTransport.block(2, ["fine"]) }
        let c = ControlClient(transport: t)
        await c.start()
        t.emit(MockTransport.attachBlock)
        await #expect(throws: TmuxError.commandFailed(["no such thing"])) { try await c.send("bad") }
        #expect(try await c.send("good") == ["fine"])
    }

    @Test func notificationsAreForwardedAndRepliesAreNot() async throws {
        let t = MockTransport()
        let c = ControlClient(transport: t)
        let events = c.events
        await c.start()
        t.emit(MockTransport.attachBlock + "%window-add @1\n%output %0 hi\n" + MockTransport.block(1, ["x"]) + "%exit\n")
        let got = await collect(events, count: 3)
        #expect(got == [.windowAdd(WindowID(1)), .output(pane: PaneID(0), data: Array("hi".utf8)), .exit(reason: nil)])
    }

    @Test func notificationBetweenCommandAndReplyDoesNotDisturbMatching() async throws {
        let t = MockTransport()
        t.responder = { _ in "%output %0 a\n" + MockTransport.block(1, ["r"]) + "%output %0 b\n" }
        let c = ControlClient(transport: t)
        await c.start()
        t.emit(MockTransport.attachBlock)
        #expect(try await c.send("x") == ["r"])
    }

    @Test func disconnectFailsPendingAndFinishesEvents() async throws {
        let t = MockTransport()
        let c = ControlClient(transport: t)
        let events = c.events
        await c.start()
        t.emit(MockTransport.attachBlock)
        let pending = Task { try await c.send("never-answered") }
        while t.written.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        t.disconnect()
        await #expect(throws: TmuxError.disconnected) { try await pending.value }
        for await _ in events {} // must terminate
        #expect(await c.isConnected == false)
        await #expect(throws: TmuxError.disconnected) { try await c.send("after") }
    }

    @Test func newlinesAreRejected() async throws {
        let t = MockTransport()
        let c = ControlClient(transport: t)
        await c.start()
        await #expect(throws: TmuxError.invalidCommand) { try await c.send("a\nkill-server") }
        #expect(t.written.isEmpty)
    }

    @Test func inputIsHexEncodedAndChunked() async throws {
        let t = MockTransport()
        let c = ControlClient(transport: t)
        await c.start()
        await c.sendInput([0x61, 0x1B, 0x0D, 0xFF], to: PaneID(3))
        #expect(t.written == ["send-keys -H -t %3 61 1b 0d ff"])
        await c.sendInput(Array(repeating: 0x41, count: 600), to: PaneID(3))
        #expect(t.written.count == 4) // 1 + 3 chunks (256+256+88)
        #expect(t.written[3].split(separator: " ").count == 4 + 88)
    }

    @Test func versionQuery() async throws {
        let t = MockTransport()
        t.responder = { _ in MockTransport.block(1, ["3.8"]) }
        let c = ControlClient(transport: t)
        await c.start()
        t.emit(MockTransport.attachBlock)
        #expect(try await c.queryVersion() == TmuxVersion(major: 3, minor: 8))
        #expect(t.written == ["display-message -p '#{version}'"])
    }

    @Test func failedFireCommandsReachTheErrorHandler() async throws {
        let t = MockTransport()
        t.responder = { cmd in cmd.hasPrefix("send-keys") ? MockTransport.block(2, ["command send-keys: unknown flag -H"], error: true) : MockTransport.block(3, ["ok"]) }
        let c = ControlClient(transport: t)
        let seen = Box()
        await c.setErrorHandler { seen.append(Array($0.joined(separator: "|").utf8)) }
        await c.start()
        t.emit(MockTransport.attachBlock)
        await c.sendInput([0x61], to: PaneID(0))
        #expect(try await c.send("list-sessions") == ["ok"])   // ordering guarantees the earlier error was processed
        #expect(seen.text == "command send-keys: unknown flag -H")
    }

    @Test func fireKeepsReplyAlignment() async throws {
        let t = MockTransport()
        let counter = Counter()
        t.responder = { cmd in MockTransport.block(counter.next(), [cmd]) }
        let c = ControlClient(transport: t)
        await c.start()
        t.emit(MockTransport.attachBlock)
        await c.resize(cols: 100, rows: 30)
        #expect(try await c.send("after-fire") == ["after-fire"])
    }
}

final class Counter: @unchecked Sendable {
    private let l = NSLock(); private var n = 1
    func next() -> Int { l.lock(); defer { l.unlock() }; n += 1; return n }
}
