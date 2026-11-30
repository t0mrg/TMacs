import Foundation
import Testing
@testable import TMacsCore

private func layout(_ body: String) -> String { String(format: "%04x", Layout.checksum(of: body)) + "," + body }
private let one = layout("80x24,0,0,0")
private let two = layout("80x24,0,0{40x24,0,0,0,39x24,41,0,1}")

@Suite struct SessionStateTests {
    @Test func layoutChangeCreatesWindowAndPanes() {
        var s = SessionState(sessionID: SessionID(0), name: "a")
        let fx = s.apply(.layoutChange(WindowID(0), layout: two, visibleLayout: two, flags: "*"))
        #expect(fx.isEmpty)
        #expect(s.windows[WindowID(0)]?.paneIDs == [PaneID(0), PaneID(1)])
        #expect(s.windows[WindowID(0)]?.activePane == PaneID(0))
        #expect(s.windowID(containing: PaneID(1)) == WindowID(0))
    }

    @Test func paneChangedBeforeLayoutIsKept() {
        var s = SessionState()
        s.apply(.layoutChange(WindowID(0), layout: one, visibleLayout: nil, flags: nil))
        s.apply(.windowPaneChanged(WindowID(0), pane: PaneID(1)))   // tmux sends this before the layout that adds %1
        s.apply(.layoutChange(WindowID(0), layout: two, visibleLayout: two, flags: "*"))
        #expect(s.windows[WindowID(0)]?.activePane == PaneID(1))
    }

    @Test func closedActivePaneFallsBack() {
        var s = SessionState()
        s.apply(.layoutChange(WindowID(0), layout: two, visibleLayout: two, flags: "*"))
        s.apply(.windowPaneChanged(WindowID(0), pane: PaneID(1)))
        s.apply(.layoutChange(WindowID(0), layout: one, visibleLayout: one, flags: "*"))
        #expect(s.windows[WindowID(0)]?.activePane == PaneID(0))
    }

    @Test func zoomFlagAndVisibleLayout() {
        var s = SessionState()
        s.apply(.layoutChange(WindowID(0), layout: two, visibleLayout: one, flags: "*Z"))
        #expect(s.windows[WindowID(0)]?.isZoomed == true)
        #expect(s.windows[WindowID(0)]?.visibleLayout?.root.paneIDs == [PaneID(0)])
        #expect(s.windows[WindowID(0)]?.paneIDs.count == 2)
    }

    @Test func windowAddRequestsRefreshAndCloseRemoves() {
        var s = SessionState(windows: [WindowState(id: WindowID(0), index: 0), WindowState(id: WindowID(1), index: 1)], activeWindow: WindowID(1))
        #expect(s.apply(.windowAdd(WindowID(2))) == [.refreshWindows])
        #expect(s.apply(.windowClose(WindowID(1))) == [.refreshWindows])
        #expect(s.windows[WindowID(1)] == nil)
        #expect(s.activeWindow == WindowID(0))
    }

    @Test func renameBeforeRefreshLandsOnPlaceholder() {
        var s = SessionState(windows: [WindowState(id: WindowID(0), index: 0)])
        s.apply(.windowAdd(WindowID(1)))
        s.apply(.windowRenamed(WindowID(1), name: "fast"))
        #expect(s.windows[WindowID(1)]?.name == "fast")
        #expect(s.windows[WindowID(1)]?.index == 1)
    }

    @Test func renameAndSessionEvents() {
        var s = SessionState(sessionID: SessionID(1), name: "old", windows: [WindowState(id: WindowID(0), name: "x")])
        s.apply(.windowRenamed(WindowID(0), name: "new name"))
        s.apply(.sessionRenamed(name: "renamed"))
        s.apply(.sessionWindowChanged(SessionID(1), WindowID(0)))
        #expect(s.windows[WindowID(0)]?.name == "new name")
        #expect(s.name == "renamed")
        #expect(s.activeWindow == WindowID(0))
        #expect(s.apply(.sessionChanged(SessionID(2), name: "other")) == [.refreshWindows])
    }

    @Test func badLayoutRequestsRefreshAndKeepsOld() {
        var s = SessionState()
        s.apply(.layoutChange(WindowID(0), layout: one, visibleLayout: nil, flags: nil))
        #expect(s.apply(.layoutChange(WindowID(0), layout: "garbage", visibleLayout: nil, flags: nil)) == [.refreshWindows])
        #expect(s.windows[WindowID(0)]?.paneIDs == [PaneID(0)])
    }

    @Test func exitIsRecorded() {
        var s = SessionState()
        s.apply(.exit(reason: "server exited"))
        #expect(s.exited && s.exitReason == "server exited")
    }

    @Test func orderedWindowsFollowIndex() {
        let s = SessionState(windows: [WindowState(id: WindowID(5), index: 2), WindowState(id: WindowID(3), index: 0), WindowState(id: WindowID(9), index: 1)])
        #expect(s.orderedWindows.map(\.id) == [WindowID(3), WindowID(9), WindowID(5)])
    }

    @Test func listLineParsing() throws {
        let line = "@4|2|1|*Z|%7|\(two)|\(one)|my|odd|name"
        let w = try #require(WindowState(listLine: line))
        #expect(w.id == WindowID(4) && w.index == 2 && w.isZoomed && w.activePane == PaneID(7))
        #expect(w.name == "my|odd|name")
        #expect(w.visibleLayout?.root.paneIDs == [PaneID(0)])
        #expect(WindowState(listLine: "garbage") == nil)
    }

    @Test func captureBytesPositionCursor() {
        let c = PaneCapture(lines: ["$ ls", "file"], cursorX: 4, cursorY: 1, alternateScreen: false)
        #expect(String(decoding: c.terminalBytes, as: UTF8.self) == "\u{1B}[H\u{1B}[2J$ ls\r\nfile\u{1B}[2;5H")
    }

    @Test func unlinkedWindowCloseRemovesOurWindow() {
        // tmux 2.x: a window killed from the shell arrives as %unlinked-window-close.
        var s = SessionState(sessionID: SessionID(0), name: "a")
        s.apply(.layoutChange(WindowID(0), layout: one, visibleLayout: one, flags: "*"))
        s.apply(.layoutChange(WindowID(1), layout: one, visibleLayout: one, flags: ""))
        #expect(s.apply(.unlinkedWindowClose(WindowID(1))) == [.refreshWindows])
        #expect(s.windows[WindowID(1)] == nil)
        // A window we never had changes nothing.
        #expect(s.apply(.unlinkedWindowClose(WindowID(9))).isEmpty)
    }
}
