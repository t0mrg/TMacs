import Testing
@testable import TMacsCore

@Suite struct ControlParserTests {
    @Test func decodesOctalEscapes() {
        let input = Array(#"a\033[0m\\b\015\012"#.utf8)
        // note: "\\" in raw string is two chars: backslash backslash (not a 3-digit octal) stays as-is
        let out = ControlParser.decodeOctal(Array(#"a\033[0mb\134c\015\012"#.utf8))
        #expect(out == Array("a\u{1B}[0mb\\c\r\n".utf8))
        _ = input
    }

    @Test func parsesOutputAcrossChunks() {
        var p = ControlParser()
        #expect(p.feed(Array("%output %1 he".utf8)).isEmpty)
        let ev = p.feed(Array("llo\\015\\012\r\n".utf8))
        #expect(ev == [.output(pane: "%1", data: Array("hello\r\n".utf8))])
    }

    @Test func parsesReplyBlock() {
        var p = ControlParser()
        let ev = p.feed(Array("%begin 1700000000 7 1\n%0\n%1\n%end 1700000000 7 1\n".utf8))
        #expect(ev == [.reply(number: 7, success: true, lines: ["%0", "%1"])])
    }

    @Test func parsesErrorReply() {
        var p = ControlParser()
        let ev = p.feed(Array("%begin 1 2 1\nbad thing\n%error 1 2 1\n".utf8))
        #expect(ev == [.reply(number: 2, success: false, lines: ["bad thing"])])
    }

    @Test func stripsDCSPrefixAndParsesNotifications() {
        var p = ControlParser()
        let ev = p.feed(Array("\u{1B}P1000p%window-add @3\n%exit\n".utf8))
        #expect(ev == [.notification(name: "window-add", args: "@3"),
                       .notification(name: "exit", args: "")])
    }

    @Test func outputPayloadWithSpacesAndBinary() {
        var p = ControlParser()
        let ev = p.feed(Array("%output %2 a b  c\\000\n".utf8))
        #expect(ev == [.output(pane: "%2", data: Array("a b  c".utf8) + [0])])
    }
}
