import Testing
@testable import TMacsCore

private let listKeys = [
    #"bind-key    -T prefix \"      split-window"#,
    #"bind-key    -T prefix &       confirm-before -p "kill-window #W? (y/n)" kill-window"#,
    #"bind-key    -T prefix \'      command-prompt -p index { select-window -t ":%%" }"#,
    "bind-key    -T prefix c       new-window",
    "bind-key    -T prefix %       split-window -h",
    "bind-key -r -T prefix Up      select-pane -U",
    "bind-key    -T prefix C-b     send-prefix",
    "bind-key    -T prefix M-1     select-layout even-horizontal",
    "bind-key -T root WheelUpPane  copy-mode",
]

@Suite struct PrefixKeysTests {
    private func handler(prefix: String? = nil) -> PrefixKeyHandler {
        var h = PrefixKeyHandler(); h.configure(prefixName: prefix, listKeysOutput: listKeys); return h
    }

    @Test func parsesRealListKeysOutput() {
        let t = PrefixKeyHandler.parseBindings(listKeys)
        #expect(t["c"] == "new-window")
        #expect(t["\""] == "split-window")
        #expect(t["'"] == #"command-prompt -p index { select-window -t ":%%" }"#)
        #expect(t["Up"] == "select-pane -U")
        #expect(t["C-b"] == "send-prefix")
        #expect(t["WheelUpPane"] == nil)
        #expect(t.count == 8)
    }

    @Test func prefixThenKeyRunsBoundCommand() {
        var h = handler()
        #expect(h.process([0x02]) == [])
        #expect(h.isWaiting)
        #expect(h.process(Array("c".utf8)) == [.command("new-window")])
        #expect(!h.isWaiting)
    }

    @Test func prefixAndKeyInOneChunkAndSurroundingText() {
        var h = handler()
        #expect(h.process(Array("ab".utf8) + [0x02] + Array("%x".utf8)) == [.send(Array("ab".utf8)), .command("split-window -h"), .send(Array("x".utf8))])
    }

    @Test func doublePrefixSendsPrefixToPane() {
        var h = handler()
        #expect(h.process([0x02, 0x02]) == [.send([0x02])])
    }

    @Test func arrowsAndMeta() {
        var h = handler()
        #expect(h.process([0x02, 0x1b, 0x5b, 0x41]) == [.command("select-pane -U")])
        #expect(h.process([0x02, 0x1b, 0x31]) == [.command("select-layout even-horizontal")])
    }

    @Test func unboundKeyIsDropped() {
        var h = handler()
        #expect(h.process([0x02] + Array("Q".utf8)) == [])
        #expect(!h.isWaiting)
    }

    @Test func customPrefix() {
        var h = PrefixKeyHandler()
        h.configure(prefixName: "C-a", listKeysOutput: ["bind-key -T prefix c new-window", "bind-key -T prefix C-a send-prefix"])
        #expect(h.process([0x02]) == [.send([0x02])])   // C-b is now ordinary input
        #expect(h.process([0x01, 0x63]) == [.command("new-window")])
        #expect(h.process([0x01, 0x01]) == [.send([0x01])])
    }

    @Test func fallsBackToDefaultsWhenTableUnreadable() {
        var h = PrefixKeyHandler(); h.configure(prefixName: nil, listKeysOutput: [])
        #expect(h.process([0x02, 0x63]) == [.command("new-window")])
    }
}
