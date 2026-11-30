import Foundation
import Testing
@testable import TMacsCore

/// Requires `Tests/Integration/sshd.sh start` and TMACS_TEST_SSH_CONFIG pointing at its ssh_config.
@Suite struct SpikeIntegrationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] != nil))
    func roundTripThroughTmuxControlMode() async throws {
        let config = ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"]!
        let session = SpikeSession()
        let box = Box()
        session.onPaneBytes = { box.append($0) }
        let ready = AsyncStream<Void>.makeStream()
        session.onReady = { _ in ready.continuation.yield(); ready.continuation.finish() }
        try session.connect(host: "tmacs-test", sshConfig: config, session: "tmacs-it")
        defer { session.sendCommand("kill-session -t tmacs-it"); session.disconnect() }

        let readyTask = Task { for await _ in ready.stream { return true }; return false }
        let timeout = Task { try await Task.sleep(for: .seconds(15)); readyTask.cancel(); ready.continuation.finish() }
        let isReady = await readyTask.value
        timeout.cancel()
        try #require(isReady, "session never became ready")
        session.sendInput(Array("echo spike-$((20+22))\r".utf8))

        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !box.text.contains("spike-42\r\n") {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(box.text.contains("spike-42"), "pane output was: \(box.text)")
    }
}

final class Box: @unchecked Sendable {
    private let l = NSLock(); private var b: [UInt8] = []
    func append(_ x: [UInt8]) { l.lock(); b += x; l.unlock() }
    var text: String { l.lock(); defer { l.unlock() }; return String(decoding: b, as: UTF8.self) }
}
