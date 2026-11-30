import AppKit
import Foundation
import Testing
import TMacsCore
@testable import TMacsUI

private typealias Harness = WorkspaceSnapshotTests.Harness

@MainActor
@Suite(.serialized, .serialUI, .enabled(if: ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] != nil))
struct InteractionTests {
    private func session(_ tag: String) -> String { "tmacs-int-\(tag)-" + String(UUID().uuidString.prefix(8)).lowercased() }

    private func frames(_ h: Harness) -> [(pane: PaneID, rect: LayoutRect)] {
        guard let w = h.controller.state.activeWindow, let win = h.controller.state.windows[w], let l = win.visibleLayout ?? win.layout else { return [] }
        return LayoutGeometry.paneFrames(l.root)
    }

    private func mouse(_ h: Harness, _ type: NSEvent.EventType, canvasPoint p: CGPoint) -> NSEvent {
        let inWindow = h.canvas!.convert(p, to: nil)
        return NSEvent.mouseEvent(with: type, location: inWindow, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: h.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    @Test func draggingADividerResizesPanesInTmux() async throws {
        let h = try Harness(session: session("div"))
        defer { Task { await h.cleanup() } }
        #expect(await h.until("pane") { h.visiblePanes().count == 1 })
        let first = try #require(h.visiblePanes().first?.terminal.id)
        h.controller.splitPane(first, sideBySide: true)
        #expect(await h.until("two panes") { h.visiblePanes().count == 2 && self.frames(h).count == 2 })
        await h.pump(0.5)

        let before = try #require(frames(h).first { $0.pane == first }?.rect.cols)
        let cell = h.controller.cell
        let canvas = try #require(h.canvas)
        // The divider is the one-cell gap right of the first pane.
        let pane = try #require(h.visiblePanes().first { $0.terminal.id == first })
        let start = CGPoint(x: pane.frame.maxX + cell.width / 2, y: pane.frame.midY)
        canvas.mouseDown(with: mouse(h, .leftMouseDown, canvasPoint: start))
        for step in 1...6 {
            canvas.mouseDragged(with: mouse(h, .leftMouseDragged, canvasPoint: CGPoint(x: start.x + cell.width * CGFloat(step * 2), y: start.y)))
            await h.pump(0.05)
        }
        canvas.mouseUp(with: mouse(h, .leftMouseUp, canvasPoint: CGPoint(x: start.x + cell.width * 12, y: start.y)))
        #expect(await h.until("resized") { self.frames(h).first { $0.pane == first }?.rect.cols == before + 12 },
                "first pane was \(before) cols, now \(String(describing: frames(h).first { $0.pane == first }?.rect.cols))")
        // And dragging back left shrinks it again.
        let after = try #require(h.visiblePanes().first { $0.terminal.id == first })
        let s2 = CGPoint(x: after.frame.maxX + cell.width / 2, y: after.frame.midY)
        canvas.mouseDown(with: mouse(h, .leftMouseDown, canvasPoint: s2))
        canvas.mouseDragged(with: mouse(h, .leftMouseDragged, canvasPoint: CGPoint(x: s2.x - cell.width * 20, y: s2.y)))
        canvas.mouseUp(with: mouse(h, .leftMouseUp, canvasPoint: s2))
        #expect(await h.until("shrunk") { (self.frames(h).first { $0.pane == first }?.rect.cols ?? 0) == before - 8 })
    }

    @Test func dropZonesAndPaneMoves() async throws {
        let h = try Harness(session: session("drop"))
        defer { Task { await h.cleanup() } }
        #expect(await h.until("pane") { h.visiblePanes().count == 1 })
        let a = try #require(h.visiblePanes().first?.terminal.id)
        h.controller.splitPane(a, sideBySide: true)
        #expect(await h.until("two panes") { self.frames(h).count == 2 && h.visiblePanes().count == 2 })
        await h.pump(0.4)
        let b = try #require(frames(h).map(\.pane).first { $0 != a })
        let canvas = try #require(h.canvas)
        let cb = try #require(h.visiblePanes().first { $0.terminal.id == b })

        // Zones of pane b, from a point inside it.
        func zone(_ u: CGFloat, _ v: CGFloat) -> WorkspaceController.DropZone? {
            canvas.dropTarget(at: CGPoint(x: cb.frame.minX + cb.frame.width * u, y: cb.frame.minY + cb.frame.height * v), excluding: a)?.zone
        }
        #expect(zone(0.5, 0.5) == .center && zone(0.05, 0.5) == .left && zone(0.95, 0.5) == .right && zone(0.5, 0.05) == .top && zone(0.5, 0.95) == .bottom)

        // Drag a's grip onto the bottom edge of b: a ends up stacked under b, (a above/below -> vertical split).
        h.controller.movePane(a, onto: b, zone: .bottom)
        #expect(await h.until("stacked") {
            let f = self.frames(h)
            guard f.count == 2, let ra = f.first(where: { $0.pane == a })?.rect, let rb = f.first(where: { $0.pane == b })?.rect else { return false }
            return ra.y > rb.y && ra.x == rb.x
        })
        // Swap by dropping on the centre.
        let yBefore = try #require(frames(h).first { $0.pane == a }?.rect.y)
        h.controller.movePane(a, onto: b, zone: .center)
        #expect(await h.until("swapped") { (self.frames(h).first { $0.pane == a }?.rect.y ?? yBefore) < yBefore })
    }

    @Test func reordersTabsAndNavigates() async throws {
        let h = try Harness(session: session("tabs"))
        defer { Task { await h.cleanup() } }
        #expect(await h.until("ready") { h.controller.connection == .connected })
        h.controller.newWindow(); h.controller.newWindow()
        #expect(await h.until("three tabs") { h.controller.state.orderedWindows.count == 3 })
        let ids = h.controller.state.orderedWindows.map(\.id)

        h.controller.moveWindow(ids[0], to: ids[2])
        #expect(await h.until("reordered") { h.controller.state.orderedWindows.map(\.id) == [ids[1], ids[2], ids[0]] })
        h.controller.moveWindow(ids[0], to: ids[1])
        #expect(await h.until("reordered back") { h.controller.state.orderedWindows.map(\.id) == [ids[0], ids[1], ids[2]] })

        h.controller.selectWindow(number: 2)
        #expect(await h.until("tab 2") { h.controller.state.activeWindow == ids[1] })
        h.controller.nextWindow()
        #expect(await h.until("next") { h.controller.state.activeWindow == ids[2] })
        h.controller.previousWindow()
        #expect(await h.until("prev") { h.controller.state.activeWindow == ids[1] })
        h.controller.selectWindow(number: 9)   // out of range: ignored
    }

    @Test func menuActionsSplitZoomAndClosePanes() async throws {
        let h = try Harness(session: session("menu"))
        defer { Task { await h.cleanup() } }
        #expect(await h.until("pane") { h.visiblePanes().count == 1 })
        h.controller.splitActivePane(sideBySide: false)
        #expect(await h.until("split") { self.frames(h).count == 2 })
        h.controller.toggleActiveZoom()
        #expect(await h.until("zoomed") { h.controller.state.windows.values.contains { $0.isZoomed } })
        h.controller.toggleActiveZoom()
        #expect(await h.until("unzoomed") { !h.controller.state.windows.values.contains { $0.isZoomed } })
        let active = try #require(h.controller.state.activeWindow.flatMap { h.controller.state.windows[$0]?.activePane })
        h.controller.nextPane()
        #expect(await h.until("pane switched") { h.controller.state.activeWindow.flatMap { h.controller.state.windows[$0]?.activePane } != active })
        h.controller.closeActivePane()
        #expect(await h.until("closed") { self.frames(h).count == 1 })
    }

    @Test func changingThemeAndFontUpdatesTheOpenWorkspace() async throws {
        let p = Preferences.shared
        let saved = (p.themeName, p.fontSize)
        defer { p.themeName = saved.0; p.fontSize = saved.1 }
        let h = try Harness(session: session("theme"))
        defer { Task { await h.cleanup() } }
        #expect(await h.until("pane") { h.visiblePanes().count == 1 })
        let oldCell = h.controller.cell

        p.themeName = "Solarized Light"
        let want = TerminalTheme.named("Solarized Light")
        #expect(await h.until("recoloured") { h.window.backgroundColor == want.backgroundColor && h.window.appearance?.name == .aqua })
        #expect(NSColor(cgColor: h.host.layer!.backgroundColor!)?.usingColorSpace(.sRGB)?.isEqual(to: want.backgroundColor.usingColorSpace(.sRGB)!) == true)
        #expect(h.visiblePanes().first?.terminal.view.nativeBackgroundColor == want.backgroundColor)

        p.fontSize = 18
        #expect(await h.until("cell size follows the font") { h.controller.cell.height > oldCell.height })
        // The pane relaid out on the new grid and tmux was told the new size (allow for slow machines).
        var matched = false, size: [String] = [], cols = 0, rows = 0
        for _ in 0..<80 {
            await h.pump(0.1)
            guard let pane = h.visiblePanes().first else { continue }
            cols = Int(pane.frame.width / h.controller.cell.width); rows = Int(pane.frame.height / h.controller.cell.height)
            size = try await h.controller.client.send("display-message -p '#{window_width}x#{window_height}'")
            if size.first == "\(cols)x\(rows)" { matched = true; break }
        }
        #expect(matched, "tmux \(size) vs view \(cols)x\(rows)")
    }

    /// Drags a pane by its grip with real mouse events (down on the grip, moves, up over the target zone).
    @Test func gripDragMovesThePane() async throws {
        let h = try Harness(session: session("grip"))
        defer { Task { await h.cleanup() } }
        #expect(await h.until("pane") { h.visiblePanes().count == 1 })
        let a = try #require(h.visiblePanes().first?.terminal.id)
        h.controller.splitPane(a, sideBySide: true)
        #expect(await h.until("two panes") { self.frames(h).count == 2 && h.visiblePanes().count == 2 })
        await h.pump(0.5)
        let b = try #require(frames(h).map(\.pane).first { $0 != a })
        let canvas = try #require(h.canvas)
        let ca = try #require(h.visiblePanes().first { $0.terminal.id == a })
        let cb = try #require(h.visiblePanes().first { $0.terminal.id == b })
        #expect(frames(h).first { $0.pane == a }!.rect.x < frames(h).first { $0.pane == b }!.rect.x)   // a is left of b

        // (The harness keeps pane controls visible.) Find the grip view.
        let grip = try #require(h.find(PaneGripView.self, in: ca))
        let gripCenter = canvas.convert(CGPoint(x: grip.bounds.midX, y: grip.bounds.midY), from: grip)
        func ev(_ t: NSEvent.EventType, _ p: CGPoint) -> NSEvent { mouse(h, t, canvasPoint: p) }

        // Drop on the right edge of b: a should now be to the right of b.
        let drop = CGPoint(x: cb.frame.minX + cb.frame.width * 0.93, y: cb.frame.midY)
        grip.mouseDown(with: ev(.leftMouseDown, gripCenter))
        grip.mouseDragged(with: ev(.leftMouseDragged, CGPoint(x: (gripCenter.x + drop.x) / 2, y: drop.y)))
        grip.mouseDragged(with: ev(.leftMouseDragged, drop))
        grip.mouseUp(with: ev(.leftMouseUp, drop))
        #expect(await h.until("a moved right of b") {
            let f = self.frames(h)
            guard let ra = f.first(where: { $0.pane == a })?.rect, let rb = f.first(where: { $0.pane == b })?.rect else { return false }
            return ra.x > rb.x
        }, "layout is \(frames(h))")
    }

    /// Every edge move applied to a real tmux produces the geometry the plan predicted, with the right panes in the right cells.
    @Test func edgeMovesMatchThePlannedLayout() async throws {
        let h = try Harness(session: session("plan"))
        defer { Task { await h.cleanup() } }
        #expect(await h.until("pane") { h.visiblePanes().count == 1 })
        #expect(await h.until("full size", timeout: 20) { (h.visiblePanes().first?.frame.width ?? 0) > 900 })
        let a = try #require(h.visiblePanes().first?.terminal.id)
        h.controller.splitPane(a, sideBySide: true)
        #expect(await h.until("two") { self.frames(h).count == 2 })
        let right = try #require(frames(h).map(\.pane).first { $0 != a })
        h.controller.splitPane(right, sideBySide: false)
        #expect(await h.until("three") { self.frames(h).count == 3 })
        await h.pump(0.5)

        for (src, dst, zone) in [(a, right, PaneDropZone.bottom), (right, a, .left), (a, right, .top), (right, a, .right)] {
            guard let wid = h.controller.state.activeWindow, let win = h.controller.state.windows[wid], let layout = win.layout else { Issue.record("no layout"); return }
            guard let plan = LayoutEdit.planMove(layout, source: src, target: dst, zone: zone) else { continue }
            let predicted = Dictionary(uniqueKeysWithValues: LayoutGeometry.paneFrames(plan.layout.root).map { ($0.pane, $0.rect) })
            h.controller.movePane(src, onto: dst, zone: zone)
            #expect(await h.until("applied \(src)->\(dst) \(zone)") {
                let now = Dictionary(uniqueKeysWithValues: self.frames(h).map { ($0.pane, $0.rect) })
                return now == predicted
            }, "wanted \(predicted), have \(frames(h)), error \(h.controller.lastError ?? "none")")
            #expect(h.controller.lastError == nil, "tmux said: \(h.controller.lastError ?? "")")
        }
    }

    @Test func translucentWindowAndBlur() async throws {
        let p = Preferences.shared
        let saved = (p.windowOpacity, p.windowBlur)
        defer { p.windowOpacity = saved.0; p.windowBlur = saved.1 }
        let h = try Harness(session: session("alpha"))
        defer { Task { await h.cleanup() } }
        #expect(await h.until("pane") { h.visiblePanes().count == 1 })
        p.windowOpacity = 1; p.windowBlur = true
        #expect(await h.until("opaque") { h.window.isOpaque && h.host.blurView.isHidden })

        p.windowOpacity = 0.6
        #expect(await h.until("translucent") { !h.window.isOpaque && !h.host.blurView.isHidden })
        #expect(h.window.backgroundColor == .clear)
        #expect(await h.until("terminal alpha") { abs((h.visiblePanes().first?.terminal.view.nativeBackgroundColor.alphaComponent ?? 1) - 0.6) < 0.01 })
        #expect(abs(Theme.tabBarBackground.alphaComponent - 0.6) < 0.01)
        // The panes paint the background themselves; the containers and canvas must not paint it a second time.
        #expect(h.visiblePanes().first?.layer?.backgroundColor.flatMap { NSColor(cgColor: $0)?.alphaComponent } == 0)

        p.windowBlur = false
        #expect(await h.until("no blur") { h.host.blurView.isHidden && !h.window.isOpaque })
        p.windowOpacity = 1
        #expect(await h.until("opaque again") { h.window.isOpaque })
    }

    @Test func tabBarClicksGoToTabsAndEmptySpaceBelongsToTheWindow() async throws {
        let h = try Harness(session: session("hit"))
        defer { Task { await h.cleanup() } }
        #expect(await h.until("tabs") { !h.controller.state.orderedWindows.isEmpty && !h.controller.tabBarHitFrames.isEmpty })
        await h.pump(0.3)
        #expect(!h.window.isMovableByWindowBackground)   // otherwise dragging a tab drags the window
        let root = h.host
        let barY = WorkspaceRootView.tabBarHeight / 2
        // Centre of the first tab (frames are in the tab bar's coordinates, which share the root's origin).
        let tab = try #require(h.controller.tabBarHitFrames.first)
        let onTab = root.hitTest(root.convert(CGPoint(x: tab.midX, y: barY), to: root.superview))
        #expect(onTab != nil && onTab !== root.dragStrip && onTab?.isDescendant(of: root.tabBarHost) == true)
        // Empty space: past the last tab and the + button, before the status text.
        let lastEdge = h.controller.tabBarHitFrames.map(\.maxX).max() ?? 0
        let empty = root.hitTest(root.convert(CGPoint(x: lastEdge + 40, y: barY), to: root.superview))
        #expect(empty === root.dragStrip, "empty tab bar space should hit the drag strip, got \(String(describing: empty))")
    }

    @Test func doubleClickActionFollowsSystemSetting() {
        #expect(WindowDragView.doubleClickAction(for: nil) == .zoom)
        #expect(WindowDragView.doubleClickAction(for: "Maximize") == .zoom)
        #expect(WindowDragView.doubleClickAction(for: "Minimize") == .minimize)
        #expect(WindowDragView.doubleClickAction(for: "None") == .none)
    }
}
