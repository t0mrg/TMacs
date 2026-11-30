import Testing
@testable import TMacsCore

@Suite struct SSHCommandTests {
    @Test func buildsAttachOrCreate() throws {
        let c = SSHCommand(host: "myserver", sshConfigPath: "/tmp/cfg", mode: .attachOrCreate(session: "work"))
        #expect(try c.arguments() == ["-tt", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
                                      "-F", "/tmp/cfg", "--", "myserver", "'tmux' -CC new-session -A -s 'work'"])
    }

    @Test func attachUsesExactMatch() throws {
        let c = SSHCommand(host: "h", mode: .attach(session: "dev"))
        #expect(try c.arguments().last == "'tmux' -CC attach-session -t '=dev'")
    }

    @Test func quotesHostileSessionNames() throws {
        let c = SSHCommand(host: "h", mode: .attachOrCreate(session: "a'; rm -rf ~; echo '"))
        #expect(try c.arguments().last == #"'tmux' -CC new-session -A -s 'a'\''; rm -rf ~; echo '\'''"#)
    }

    @Test func customTmuxPath() throws {
        let c = SSHCommand(host: "h", tmuxPath: "/opt/homebrew/bin/tmux", mode: .attach(session: "x"))
        #expect(try c.arguments().last?.hasPrefix("'/opt/homebrew/bin/tmux' -CC") == true)
    }

    @Test func rejectsOptionLikeAndEmptyHosts() {
        for h in ["-oProxyCommand=evil", "", "a b"] {
            #expect(throws: SSHCommand.BuildError.invalidHost) { try SSHCommand(host: h, mode: .attach(session: "x")).arguments() }
        }
        #expect(throws: SSHCommand.BuildError.emptySession) { try SSHCommand(host: "h", mode: .attach(session: "")).arguments() }
    }
}

@Suite struct TmuxVersionTests {
    @Test(arguments: [("tmux 3.8", 3, 8, 0, false), ("3.3a", 3, 3, 1, false), ("tmux next-3.5", 3, 5, 0, true),
                      ("tmux 3.4-rc", 3, 4, 0, false), ("2.9\n", 2, 9, 0, false), ("tmux 3", 3, 0, 0, false)])
    func parses(_ s: String, _ maj: Int, _ min: Int, _ patch: Int, _ next: Bool) {
        #expect(TmuxVersion(parsing: s) == TmuxVersion(major: maj, minor: min, patch: patch, isNext: next))
    }

    @Test func rejectsGarbage() {
        #expect(TmuxVersion(parsing: "command not found") == nil)
        #expect(TmuxVersion(parsing: "") == nil)
    }

    @Test func orderingAndSupport() {
        #expect(TmuxVersion(parsing: "3.3a")! > TmuxVersion(parsing: "3.3")!)
        #expect(TmuxVersion(parsing: "3.10")! > TmuxVersion(parsing: "3.9")!)
        #expect(TmuxVersion(parsing: "3.2")!.isSupported)
        #expect(!TmuxVersion(parsing: "3.1c")!.isSupported)
        #expect(!TmuxVersion(parsing: "2.9")!.isSupported)
        #expect(TmuxVersion(parsing: "3.3a")!.description == "3.3a")
    }
}
