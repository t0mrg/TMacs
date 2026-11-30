import Foundation
import Testing
@testable import TMacsCore

@Suite struct SessionListerTests {
    @Test func parsesListSessionsOutput() {
        let out = "3|1|1700000100|1700000000|main\n1|0|1700000200|1700000050|we|ird name\nbogus\n"
        let s = SSHProbe.parse(out)
        #expect(s.count == 2)
        #expect(s[0] == RemoteSession(name: "main", windows: 3, attachedClients: 1, lastActivity: Date(timeIntervalSince1970: 1_700_000_100), created: Date(timeIntervalSince1970: 1_700_000_000)))
        #expect(s[0].isAttached && !s[1].isAttached)
        #expect(s[1].name == "we|ird name")
    }

    @Test func interpretsFailures() {
        #expect(SSHProbe.interpret(status: 1, stdout: "", stderr: "no server running on /tmp/tmux-501/default\n") == .noServer)
        #expect(SSHProbe.interpret(status: 1, stdout: "", stderr: "error connecting to /tmp/tmux-0/default (No such file or directory)") == .noServer)
        #expect(SSHProbe.interpret(status: 127, stdout: "", stderr: "bash: tmux: command not found") == .tmuxMissing)
        #expect(SSHProbe.interpret(status: 255, stdout: "", stderr: "Warning: Permanently added 'x'\nssh: connect to host x port 22: Connection refused\n")
                == .connectionFailed("ssh: connect to host x port 22: Connection refused"))
        #expect(SSHProbe.interpret(status: 0, stdout: "1|0|1|1|a\n", stderr: "").sessions.map(\.name) == ["a"])
    }

    @Test func overridesFromEntry() {
        let e = SSHHostEntry(alias: "a", hostName: "h", user: "u", port: 2200, identityFiles: ["~/.ssh/k"], proxyJump: "j")
        #expect(SSHProbe.overrides(for: e) == ["-o", "HostName=h", "-o", "User=u", "-o", "Port=2200", "-o", "IdentityFile=~/.ssh/k", "-o", "ProxyJump=j"])
        #expect(SSHProbe.overrides(for: SSHHostEntry(alias: "a")).isEmpty)
    }

    @Test func rejectsOptionLookingHosts() async {
        let r = await SSHProbe().listSessions(host: "-oProxyCommand=evil")
        #expect(r == .connectionFailed("Invalid host name"))
    }
}
