import Foundation
import Testing
@testable import TMacsCore

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [AskpassRequest] = []
    var requests: [AskpassRequest] { lock.withLock { _requests } }
    func add(_ r: AskpassRequest) { lock.withLock { _requests.append(r) } }
}

private func shortDir() -> String {
    let d = "/tmp/tmacs-ap-" + String(UUID().uuidString.prefix(6))
    try! FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
    return d
}

@Suite struct AskpassTests {
    @Test func scriptRoundTripsThroughServer() async throws {
        let rec = Recorder()
        let server = AskpassServer(directory: shortDir()) { req in
            rec.add(req)
            return req.kind == .secret ? .answer("s3cr3t ünï €") : .cancel
        }
        try server.start()
        defer { server.stop() }

        func run(prompt: String, mode: String?) async -> (Int32, String) {
            var env = server.environment(context: "myhost")
            if let mode { env["SSH_ASKPASS_PROMPT"] = mode }
            let r = await SSHKeys.runAsync(server.scriptPath, [prompt], environment: env)
            return (r.status, r.out)
        }
        let (status, out) = await run(prompt: "Enter passphrase for key '/x/id': ", mode: nil)
        #expect(status == 0 && out == "s3cr3t ünï €\n")
        let (cs, _) = await run(prompt: "Are you sure you want to continue connecting (yes/no/[fingerprint])? ", mode: nil)
        #expect(cs != 0)   // handler cancelled
        #expect(rec.requests.map(\.kind) == [.secret, .confirm])
        #expect(rec.requests[0].context == "myhost" && rec.requests[0].prompt == "Enter passphrase for key '/x/id': ")
        let (ms, _) = await run(prompt: "continue?", mode: "confirm")
        #expect(ms != 0 && rec.requests.last?.kind == .confirm)
    }

    @Test func parsesRequests() {
        func b(_ s: String) -> String { Data(s.utf8).base64EncodedString() }
        #expect(AskpassServer.parseRequest("secret\n\(b("c"))\n\(b("Password:"))\n") == AskpassRequest(kind: .secret, prompt: "Password:", context: "c"))
        #expect(AskpassServer.parseRequest("none\n\(b(""))\n\(b("hi"))\n")?.kind == .info)
        #expect(AskpassServer.parseRequest("garbage") == nil)
    }

    /// Real ssh asks for a key passphrase through the helper instead of the pty.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] != nil))
    func sshAsksPassphraseThroughAskpass() async throws {
        let cfg = ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"]!
        let rec = Recorder()
        let server = AskpassServer(directory: shortDir()) { req in
            rec.add(req)
            return .answer("tmacs-test-pass")
        }
        try server.start()
        defer { server.stop() }
        let r = await SSHKeys.runAsync("/usr/bin/ssh", ["-F", cfg, "tmacs-test-pass", "echo", "hello-askpass"], environment: server.environment(context: "tmacs-test-pass"))
        #expect(r.status == 0 && r.out.contains("hello-askpass"), "stderr: \(r.err)")
        #expect(rec.requests.first?.kind == .secret && rec.requests.first?.prompt.contains("passphrase") == true)

        // A wrong passphrase fails cleanly, and cancelling fails too.
        let bad = AskpassServer(directory: shortDir()) { _ in .cancel }
        try bad.start(); defer { bad.stop() }
        let r2 = await SSHKeys.runAsync("/usr/bin/ssh", ["-F", cfg, "-o", "NumberOfPasswordPrompts=1", "tmacs-test-pass", "true"], environment: bad.environment(context: "x"))
        #expect(r2.status != 0)
    }

    /// An unknown host key becomes a yes/no question for the app.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] != nil))
    func unknownHostKeyIsAskedThroughAskpass() async throws {
        let cfg = ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"]!
        let known = (cfg as NSString).deletingLastPathComponent + "/known_hosts_ask"
        try? FileManager.default.removeItem(atPath: known)
        let rec = Recorder()
        let server = AskpassServer(directory: shortDir()) { req in rec.add(req); return .answer("yes") }
        try server.start(); defer { server.stop() }
        let r = await SSHKeys.runAsync("/usr/bin/ssh", ["-F", cfg, "tmacs-test-ask", "echo", "trusted"], environment: server.environment(context: "tmacs-test-ask"))
        #expect(r.status == 0 && r.out.contains("trusted"), "stderr: \(r.err)")
        let q = try #require(rec.requests.first)
        #expect(q.kind == .confirm && q.prompt.contains("authenticity of host") && q.prompt.contains("SHA256:"))
        // Remembered now: no second question.
        let before = rec.requests.count
        _ = await SSHKeys.runAsync("/usr/bin/ssh", ["-F", cfg, "tmacs-test-ask", "true"], environment: server.environment(context: "tmacs-test-ask"))
        #expect(rec.requests.count == before)

        // Declining refuses to connect.
        try? FileManager.default.removeItem(atPath: known)
        let no = AskpassServer(directory: shortDir()) { _ in .cancel }
        try no.start(); defer { no.stop() }
        let declined = await SSHKeys.runAsync("/usr/bin/ssh", ["-F", cfg, "tmacs-test-ask", "true"], environment: no.environment(context: "x"))
        #expect(declined.status != 0)
        try? FileManager.default.removeItem(atPath: known)
    }
}

@Suite struct ConnectionFailureTests {
    @Test func classifies() {
        func k(_ s: String, _ code: Int32? = 255) -> ConnectionFailure.Kind { ConnectionFailure.classify(output: s, exitCode: code).kind }
        #expect(k("@@@@@\r\n@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @\r\nHost key verification failed.\r\n") == .hostKeyChanged)
        #expect(k("Host key verification failed.\r\n") == .cancelled)
        #expect(k("me@host: Permission denied (publickey,password).\r\n") == .permissionDenied)
        #expect(k("ssh: connect to host h port 22: Connection refused\r\n") == .unreachable)
        #expect(k("ssh: Could not resolve hostname nope: nodename nor servname provided\r\n") == .unreachable)
        #expect(k("bash: tmux: command not found\r\n", 127) == .tmuxMissing)
        #expect(k("can't find session: work\r\n", 1) == .sessionMissing)
        #expect(k("", 255) == .other)
        #expect(ConnectionFailure.classify(output: "", exitCode: 255).detail.contains("255"))
        #expect(ConnectionFailure.classify(output: "ssh: connect to host h port 22: Connection refused", exitCode: 255).isTransient)
    }

    @Test func stripsEscapes() {
        #expect(ConnectionFailure.clean("\u{1b}[31mred\u{1b}[0m text\r\n") == "red text")
    }
}

@Suite struct KeychainTests {
    @Test func storesAndRemoves() throws {
        let store = KeychainStore(service: "TMacs-test-" + UUID().uuidString)
        // A headless runner may refuse Keychain access; skip rather than fail then.
        guard store.set("pw", for: "acct") else { return }
        defer { store.remove("acct") }
        #expect(store.secret(for: "acct") == "pw")
        store.set("pw2", for: "acct")
        #expect(store.secret(for: "acct") == "pw2")
        store.remove("acct")
        #expect(store.secret(for: "acct") == nil)
    }
}
