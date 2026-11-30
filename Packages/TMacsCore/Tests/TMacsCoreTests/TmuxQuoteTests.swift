import Testing
@testable import TMacsCore

@Suite struct TmuxQuoteTests {
    @Test func escapes() {
        #expect(TmuxQuote.argument("plain") == "\"plain\"")
        #expect(TmuxQuote.argument(#"a"b\c$d#e"#) == #""a\"b\\c\$d##e""#)
        #expect(TmuxQuote.argument("x;y 'z'") == "\"x;y 'z'\"")
        #expect(TmuxQuote.argument("two\nlines") == "\"two lines\"")
    }

    @Test func wordSplitting() {
        #expect(TmuxWords.split(##"command-prompt -I "#W" 'a b' c\ d"##) == ["command-prompt", "-I", "#W", "a b", "c d"])
    }
}
