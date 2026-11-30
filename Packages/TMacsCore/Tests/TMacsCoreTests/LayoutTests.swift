import Testing
@testable import TMacsCore

@Suite struct LayoutTests {
    // Strings captured from tmux 3.8 control mode (see DEVLOG).
    static let twoPanes = "6b8b,100x30,0,0{50x30,0,0,0,49x30,51,0,1}"
    static let single = "d03d,159x48,0,0,0"
    static let nested = "e023,159x48,0,0{39x48,0,0[39x24,0,0,0,39x23,0,25,4],39x48,40,0,3,79x48,80,0[79x24,80,0,1,79x23,80,25,2]}"
    static let resized = "9b92,159x48,0,0{30x48,0,0[30x24,0,0,0,30x23,0,25,4],48x48,31,0,3,79x48,80,0[79x24,80,0,1,79x23,80,25,2]}"
    static let tiled = "e76d,159x48,0,0[159x15,0,0{79x15,0,0,0,79x15,80,0,4},159x15,0,16{79x15,0,16,3,79x15,80,16,1},159x16,0,32,2]"

    @Test func checksumMatchesTmux() {
        #expect(Layout.checksum(of: "100x30,0,0{50x30,0,0,0,49x30,51,0,1}") == 0x6b8b)
        #expect(Layout.checksum(of: "159x48,0,0,0") == 0xd03d)
    }

    @Test func parsesSinglePane() throws {
        let l = try Layout.parse(Self.single)
        #expect(l.root == .pane(PaneID(0), LayoutRect(x: 0, y: 0, cols: 159, rows: 48)))
    }

    @Test func parsesHorizontalSplit() throws {
        let l = try Layout.parse(Self.twoPanes)
        guard case .split(.horizontal, let r, let kids) = l.root else { Issue.record("not a split"); return }
        #expect(r == LayoutRect(x: 0, y: 0, cols: 100, rows: 30))
        #expect(kids.count == 2)
        #expect(l.root.paneIDs == [PaneID(0), PaneID(1)])
        #expect(kids[1].rect == LayoutRect(x: 51, y: 0, cols: 49, rows: 30))
    }

    @Test(arguments: [single, twoPanes, nested, resized, tiled])
    func realTmuxLayoutsParseAndRoundTrip(_ s: String) throws {
        let l = try Layout.parse(s)
        #expect(l.serialized() == s)
    }

    @Test func nestedStructure() throws {
        let l = try Layout.parse(Self.nested)
        #expect(l.root.paneIDs == [PaneID(0), PaneID(4), PaneID(3), PaneID(1), PaneID(2)])
        guard case .split(.horizontal, _, let cols) = l.root, cols.count == 3,
              case .split(.vertical, _, let first) = cols[0] else { Issue.record("shape"); return }
        #expect(first.count == 2)
    }

    @Test func tiledIsVerticalOfRows() throws {
        guard case .split(.vertical, _, let rows) = try Layout.parse(Self.tiled).root else { Issue.record("shape"); return }
        #expect(rows.count == 3)
    }

    @Test func rejectsBadChecksum() {
        #expect(throws: LayoutError.badChecksum(expected: 0xdead, actual: 0xd03d)) {
            try Layout.parse("dead,159x48,0,0,0")
        }
        #expect(throws: Never.self) { try Layout.parse("dead,159x48,0,0,0", validateChecksum: false) }
    }

    @Test func rejectsMalformed() {
        for bad in ["", "b25f", "b25f,", "b25f,80x24", "b25f,80x24,0,0", "b25f,80x24,0,0{", "b25f,80x24,0,0,0x",
                    "zzzz,80x24,0,0,0", "b25f,80x24,0,0{10x24,0,0,0]"] {
            #expect(throws: (any Error).self, "should reject \(bad.debugDescription)") {
                try Layout.parse(bad, validateChecksum: false)
            }
        }
    }

    @Test func rejectsTrailingGarbage() {
        #expect(throws: (any Error).self) { try Layout.parse("b25f,80x24,0,0,0,junk", validateChecksum: false) }
    }

    @Test func toleratesTrailingNewline() throws {
        #expect(try Layout.parse(Self.twoPanes + "\n").root.paneIDs.count == 2)
    }
}
