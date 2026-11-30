import Testing
@testable import TMacsCore

@Suite struct ControlParserTests {
    private func parse(_ s: String) -> [ControlEvent] {
        var p = ControlParser()
        return p.feed(Array(s.utf8))
    }

    @Test func decodesOctalEscapes() {
        let out = ControlParser.decodeOctal(Array(#"a\033[0mb\134c\015\012"#.utf8))
        #expect(out == Array("a\u{1B}[0mb\\c\r\n".utf8))
    }

    @Test func octalAtEndOfInputAndMalformed() {
        #expect(ControlParser.decodeOctal(Array(#"x\033"#.utf8)) == [0x78, 0x1B])
        #expect(ControlParser.decodeOctal(Array(#"\03"#.utf8)) == Array(#"\03"#.utf8))
        #expect(ControlParser.decodeOctal(Array(#"\089"#.utf8)) == Array(#"\089"#.utf8))
    }

    @Test func parsesOutputAcrossChunks() {
        var p = ControlParser()
        #expect(p.feed(Array("%output %1 he".utf8)).isEmpty)
        let ev = p.feed(Array("llo\\015\\012\r\n".utf8))
        #expect(ev == [.output(pane: PaneID(1), data: Array("hello\r\n".utf8))])
    }

    @Test func byteAtATimeEqualsWholeStream() {
        let stream = "%begin 1 2 1\nx\n%end 1 2 1\n%output %3 a\\040b\n%window-add @4\n"
        var whole = ControlParser()
        let expected = whole.feed(Array(stream.utf8))
        var drip = ControlParser()
        var got: [ControlEvent] = []
        for b in stream.utf8 { got += drip.feed([b]) }
        #expect(got == expected)
        #expect(expected.count == 3)
    }

    @Test func parsesReplyBlock() {
        let ev = parse("%begin 1700000000 7 1\n%0\n%1\n%end 1700000000 7 1\n")
        #expect(ev == [.reply(CommandReply(time: 1700000000, number: 7, flags: 1, success: true, lines: ["%0", "%1"]))])
    }

    @Test func parsesErrorReply() {
        let ev = parse("%begin 1 2 1\nbad thing\n%error 1 2 1\n")
        #expect(ev == [.reply(CommandReply(time: 1, number: 2, flags: 1, success: false, lines: ["bad thing"]))])
    }

    @Test func emptyReplyBlock() {
        #expect(parse("%begin 5 1 0\n%end 5 1 0\n") == [.reply(CommandReply(time: 5, number: 1, flags: 0, success: true, lines: []))])
    }

    @Test func stripsDCSPrefixAndIgnoresTerminator() {
        let ev = parse("\u{1B}P1000p%window-add @3\n%exit\n\u{1B}\\\n")
        #expect(ev == [.windowAdd(WindowID(3)), .exit(reason: nil)])
    }

    @Test func outputPayloadWithSpacesAndBinary() {
        #expect(parse("%output %2 a b  c\\000\n") == [.output(pane: PaneID(2), data: Array("a b  c".utf8) + [0])])
    }

    @Test func extendedOutput() {
        let ev = parse("%extended-output %5 120 : hi\\015\\012\n")
        #expect(ev == [.extendedOutput(pane: PaneID(5), ageMs: 120, data: Array("hi\r\n".utf8))])
    }

    @Test func windowNotifications() {
        let ev = parse("""
        %window-add @1
        %window-close @2
        %window-renamed @3 my window name
        %window-pane-changed @3 %9
        %unlinked-window-add @7
        %unlinked-window-close @7
        %unlinked-window-renamed @8 x y

        """)
        #expect(ev == [
            .windowAdd(WindowID(1)), .windowClose(WindowID(2)),
            .windowRenamed(WindowID(3), name: "my window name"),
            .windowPaneChanged(WindowID(3), pane: PaneID(9)),
            .unlinkedWindowAdd(WindowID(7)), .unlinkedWindowClose(WindowID(7)),
            .unlinkedWindowRenamed(WindowID(8), name: "x y"),
        ])
    }

    @Test func layoutChange() {
        let ev = parse("%layout-change @1 b25f,80x24,0,0,0 b25f,80x24,0,0,0 *\n%layout-change @2 aaaa,1x1,0,0,1\n")
        #expect(ev == [
            .layoutChange(WindowID(1), layout: "b25f,80x24,0,0,0", visibleLayout: "b25f,80x24,0,0,0", flags: "*"),
            .layoutChange(WindowID(2), layout: "aaaa,1x1,0,0,1", visibleLayout: nil, flags: nil),
        ])
    }

    @Test func sessionNotifications() {
        let ev = parse("""
        %session-changed $1 my session
        %session-renamed new name
        %session-window-changed $1 @4
        %sessions-changed
        %client-session-changed /dev/ttys001 $2 other
        %client-detached /dev/ttys002

        """)
        #expect(ev == [
            .sessionChanged(SessionID(1), name: "my session"), .sessionRenamed(name: "new name"),
            .sessionWindowChanged(SessionID(1), WindowID(4)), .sessionsChanged,
            .clientSessionChanged(client: "/dev/ttys001", SessionID(2), name: "other"),
            .clientDetached(client: "/dev/ttys002"),
        ])
    }

    @Test func paneModeAndPauseAndExit() {
        let ev = parse("%pane-mode-changed %1\n%pause %2\n%continue %2\n%exit server exited\n")
        #expect(ev == [.paneModeChanged(PaneID(1)), .pause(PaneID(2)), .resume(PaneID(2)), .exit(reason: "server exited")])
    }

    @Test func unknownAndMalformedBecomeUnknown() {
        let ev = parse("%future-thing a b\n%window-add notanid\nplain text line\n")
        #expect(ev == [.unknown(name: "future-thing", args: "a b"), .unknown(name: "window-add", args: "notanid")])
    }

    @Test func identifiers() {
        #expect(PaneID("%12") == PaneID(12))
        #expect(PaneID("@12") == nil)
        #expect(WindowID("@0")?.description == "@0")
        #expect(SessionID("$x") == nil)
    }
}
