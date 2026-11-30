import AppKit
import Foundation
import SwiftUI
import Testing
import TMacsCore
@testable import TMacsUI

/// Drives a real tmux session through the workspace UI in an offscreen window, asserts on geometry
/// and writes PNG snapshots (to TMACS_SNAPSHOT_DIR, default: temp dir) for visual inspection.
/// Requires `Tests/Integration/sshd.sh start` and TMACS_TEST_SSH_CONFIG.
@MainActor
@Suite(.serialized, .serialUI, .enabled(if: ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] != nil))
struct WorkspaceSnapshotTests {
    nonisolated static let config = ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] ?? ""

    @MainActor final class Harness {
        let controller: WorkspaceController
        let window: NSWindow
        let host: WorkspaceRootView
        let session: String

        init(session: String, size: CGSize = CGSize(width: 1000, height: 640)) throws {
            _ = NSApplication.shared
            self.session = session
            controller = try WorkspaceController.connect(host: "tmacs-test", session: session, sshConfigPath: WorkspaceSnapshotTests.config)
            controller.chromeAlwaysVisible = true
            host = WorkspaceRootView(controller: controller)
            window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.contentView = host
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = Theme.background
            window.setFrameOrigin(NSPoint(x: -30000, y: -30000))   // key (for event routing) but far outside any display
            window.makeKeyAndOrderFront(nil)
        }

        /// Synchronous so it may call RunLoop.run (unavailable in async bodies): lets AppKit layout/draw happen.
        nonisolated static func spin(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

        func pump(_ seconds: Double) async {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                Self.spin(0.02)
                try? await Task.sleep(for: .milliseconds(10))
            }
            host.layoutSubtreeIfNeeded()
        }

        func until(_ what: String, timeout: Double = 12, _ cond: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(timeout)
            while Date() < end { if cond() { return true }; await pump(0.1) }
            return cond()
        }

        var canvas: PaneCanvasView? { host.canvas }

        func find<V: NSView>(_ type: V.Type, in view: NSView) -> V? {
            if let v = view as? V { return v }
            for s in view.subviews { if let f = find(type, in: s) { return f } }
            return nil
        }

        func visiblePanes() -> [PaneContainerView] {
            (canvas?.subviews.compactMap { $0 as? PaneContainerView } ?? []).filter { !$0.isHidden }
        }

        /// Pure-SwiftUI pieces render reliably through ImageRenderer (AppKit-hosted ones go through cacheDisplay).
        func snapshotSwiftUI<V: View>(_ name: String, _ view: V, width: CGFloat) throws {
            let r = ImageRenderer(content: view.frame(width: width).environment(\.colorScheme, .dark).background(Color(nsColor: Theme.background)))
            r.scale = 2
            guard let cg = r.cgImage else { return }
            let rep = NSBitmapImageRep(cgImage: cg)
            let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMACS_SNAPSHOT_DIR"] ?? NSTemporaryDirectory())
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
        }

        func snapshot(_ name: String) throws {
            host.layoutSubtreeIfNeeded()
            // Pre-fill with the theme background: SwiftTerm leaves default-background cells to the layer colour,
            // which cacheDisplay does not render, so they would otherwise capture as white.
            let w = Int(host.bounds.width * 2), hgt = Int(host.bounds.height * 2)
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: hgt, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = host.bounds.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            Theme.background.setFill()
            NSRect(x: 0, y: 0, width: w, height: hgt).fill()
            NSGraphicsContext.restoreGraphicsState()
            host.cacheDisplay(in: host.bounds, to: rep)
            let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMACS_SNAPSHOT_DIR"] ?? NSTemporaryDirectory())
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
        }

        func cleanup() async {
            await controller.client.fire("kill-session -t \(session)")
            controller.disconnect()
        }
    }

    @Test func singlePaneFillsTheGridAndShowsOutput() async throws {
        let h = try Harness(session: "tmacs-ui-1-" + String(UUID().uuidString.prefix(8)).lowercased())
        defer { Task { await h.cleanup() } }
        #expect(await h.until("ready") { h.controller.phase == .ready })
        #expect(await h.until("one pane") { h.visiblePanes().count == 1 })
        await h.pump(0.4)

        let pane = try #require(h.visiblePanes().first)
        let cell = h.controller.cell
        #expect(cell.width > 4 && cell.height > 8)
        // The pane frame is a whole number of cells, tmux's grid.
        #expect(abs(pane.frame.width / cell.width - (pane.frame.width / cell.width).rounded()) < 0.001)
        #expect(abs(pane.frame.height / cell.height - (pane.frame.height / cell.height).rounded()) < 0.001)

        // tmux was told our viewport size.
        // The layout change that follows the resize may still be in flight, so allow the view to catch up.
        var sizeLine: [String] = [], cols = 0, rows = 0
        for _ in 0..<50 {
            sizeLine = try await h.controller.client.send("display-message -p '#{window_width}x#{window_height}'")
            let p = try #require(h.visiblePanes().first)
            cols = Int(p.frame.width / cell.width); rows = Int(p.frame.height / cell.height)
            if sizeLine.first == "\(cols)x\(rows)" { break }
            await h.pump(0.1)
        }
        #expect(sizeLine.first == "\(cols)x\(rows)", "tmux client size \(sizeLine) vs view \(cols)x\(rows)")

        let id = pane.terminal.id
        await h.controller.client.sendInput(Array("printf '\\033[1;32mgreen\\033[0m and \\033[34mblue\\033[0m\\n'; echo $((6*7))\r".utf8), to: id)
        await h.pump(1.2)
        try h.snapshot("1-single-pane")
    }

    @Test func splitsTabsAndZoom() async throws {
        let h = try Harness(session: "tmacs-ui-2-" + String(UUID().uuidString.prefix(8)).lowercased())
        defer { Task { await h.cleanup() } }
        #expect(await h.until("one pane") { h.visiblePanes().count == 1 })

        let first = try #require(h.visiblePanes().first).terminal.id
        h.controller.splitPane(first, sideBySide: true)
        #expect(await h.until("two panes") { h.visiblePanes().count == 2 })
        let second = try #require(h.controller.state.windows.values.first?.activePane)
        h.controller.splitPane(second, sideBySide: false)
        #expect(await h.until("three panes") { h.visiblePanes().count == 3 })

        // No overlapping panes; frames are on the grid.
        let frames = h.visiblePanes().map(\.frame)
        for (i, a) in frames.enumerated() { for b in frames[(i + 1)...] { #expect(!a.intersects(b.insetBy(dx: 0.5, dy: 0.5)), "\(a) overlaps \(b)") } }
        #expect(h.controller.state.orderedWindows.count == 1)

        h.controller.newWindow()
        #expect(await h.until("two windows") { h.controller.state.orderedWindows.count == 2 })
        #expect(await h.until("new window shown") { h.visiblePanes().count == 1 })
        h.controller.renameWindow(h.controller.state.orderedWindows[1].id, to: "it's \"logs\" $HOME #1")
        #expect(await h.until("renamed") { h.controller.state.orderedWindows[1].name == "it's \"logs\" $HOME #1" })

        h.controller.selectWindow(h.controller.state.orderedWindows[0].id)
        #expect(await h.until("back to three") { h.visiblePanes().count == 3 })
        await h.pump(0.6)
        try h.snapshot("2-three-panes-two-tabs")
        try h.snapshotSwiftUI("2b-tab-bar", TabBarView(controller: h.controller), width: 700)

        h.controller.toggleZoom(h.controller.state.windows.values.first { $0.paneIDs.count == 3 }!.activePane!)
        #expect(await h.until("zoomed") { h.visiblePanes().count == 1 })
        await h.pump(0.4)
        try h.snapshot("3-zoomed")
    }

    @Test func closingPanesAndWindows() async throws {
        let h = try Harness(session: "tmacs-ui-3-" + String(UUID().uuidString.prefix(8)).lowercased())
        defer { Task { await h.cleanup() } }
        #expect(await h.until("one pane") { h.visiblePanes().count == 1 })
        let first = try #require(h.visiblePanes().first).terminal.id
        h.controller.splitPane(first, sideBySide: true)
        #expect(await h.until("two panes") { h.visiblePanes().count == 2 })
        h.controller.closePane(first)
        #expect(await h.until("one pane again") { h.visiblePanes().count == 1 })
        h.controller.newWindow()
        #expect(await h.until("two windows") { h.controller.state.orderedWindows.count == 2 })
        h.controller.closeWindow(h.controller.state.orderedWindows[1].id)
        #expect(await h.until("one window") { h.controller.state.orderedWindows.count == 1 })
    }

    /// Window resize as the user does it: only the NSWindow changes size; nothing pokes the views.
    @Test func resizingTheWindowResizesTmux() async throws {
        let h = try Harness(session: "tmacs-ui-4-" + String(UUID().uuidString.prefix(8)).lowercased())
        defer { Task { await h.cleanup() } }
        #expect(await h.until("one pane") { h.visiblePanes().count == 1 })
        // On a slow machine tmux may still be at its initial 80x24 layout; wait for the first resize to land.
        #expect(await h.until("filled the window", timeout: 20) { (h.visiblePanes().first?.frame.width ?? 0) > 900 })
        await h.pump(0.5)
        let before = try #require(h.visiblePanes().first).frame

        h.window.setContentSize(CGSize(width: 700, height: 420))
        h.window.layoutIfNeeded()
        let shrank = await h.until("smaller") { (h.visiblePanes().first?.frame.width ?? before.width) < before.width }
        #expect(shrank, "before \(before), now \(String(describing: h.visiblePanes().first?.frame)), canvas \(String(describing: h.canvas?.frame))")
        let after = try #require(h.visiblePanes().first).frame
        let cell = h.controller.cell
        let wanted = "\(Int(after.width / cell.width))x\(Int(after.height / cell.height))"
        #expect(await h.until("tmux follows") { true })
        var tmuxSize = try await h.controller.client.send("display-message -p '#{window_width}x#{window_height}'")
        let deadline = Date().addingTimeInterval(8)
        while tmuxSize.first != wanted, Date() < deadline {
            await h.pump(0.2)
            tmuxSize = try await h.controller.client.send("display-message -p '#{window_width}x#{window_height}'")
        }
        #expect(tmuxSize.first == wanted, "tmux \(tmuxSize) vs view \(wanted)")

        // And growing again.
        h.window.setContentSize(CGSize(width: 1100, height: 700))
        h.window.layoutIfNeeded()
        #expect(await h.until("bigger") { (h.visiblePanes().first?.frame.width ?? 0) > after.width + 100 })
    }

    /// Typing as the user does it: key events go to the window and must reach the active pane.
    @Test func typingReachesTheActivePane() async throws {
        let h = try Harness(session: "tmacs-ui-5-" + String(UUID().uuidString.prefix(8)).lowercased())
        defer { Task { await h.cleanup() } }
        #expect(await h.until("one pane") { h.visiblePanes().count == 1 })
        await h.pump(0.5)
        let pane = try #require(h.visiblePanes().first)

        #expect(h.window.firstResponder === pane.terminal.view, "active pane's terminal should hold keyboard focus without a click; first responder is \(String(describing: h.window.firstResponder))")

        // Wait for the shell's prompt: input typed before the shell starts can be discarded on a slow machine.
        for _ in 0..<100 {
            let c = try await h.controller.client.capturePane(pane.terminal.id)
            if c.lines.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) { break }
            await h.pump(0.1)
        }
        await h.pump(0.5)
        h.type("echo typed-$((40+2))\r")
        var found = false
        let deadline = Date().addingTimeInterval(8)
        while !found, Date() < deadline {
            await h.pump(0.2)
            let cap = try await h.controller.client.capturePane(pane.terminal.id)
            found = cap.lines.contains { $0.contains("typed-42") && !$0.contains("echo") }
        }
        #expect(found, "typed command output never appeared in the pane")
    }

    /// After a split, keyboard focus must follow tmux's new active pane.
    @Test func focusFollowsNewActivePane() async throws {
        let h = try Harness(session: "tmacs-ui-6-" + String(UUID().uuidString.prefix(8)).lowercased())
        defer { Task { await h.cleanup() } }
        #expect(await h.until("one pane") { h.visiblePanes().count == 1 })
        h.controller.splitPane(try #require(h.visiblePanes().first).terminal.id, sideBySide: true)
        #expect(await h.until("two panes") { h.visiblePanes().count == 2 })
        await h.pump(0.5)
        let active = try #require(h.controller.state.windows.values.first?.activePane)
        let container = try #require(h.visiblePanes().first { $0.terminal.id == active })
        #expect(h.window.firstResponder === container.terminal.view)
    }

    /// The connect form leaves a text field editor as first responder; typing must still reach the pane.
    @Test func typingWorksEvenIfAStaleTextFieldHoldsFocus() async throws {
        let h = try Harness(session: "tmacs-ui-8-" + String(UUID().uuidString.prefix(8)).lowercased())
        defer { Task { await h.cleanup() } }
        let stale = NSTextView(frame: CGRect(x: 0, y: 0, width: 50, height: 20))
        h.window.contentView?.addSubview(stale)
        h.window.makeFirstResponder(stale)
        #expect(h.window.firstResponder === stale)
        #expect(await h.until("one pane") { h.visiblePanes().count == 1 })
        await h.pump(0.5)
        let pane = try #require(h.visiblePanes().first)
        h.type("echo stale-$((50+5))\r")
        var found = false
        let deadline = Date().addingTimeInterval(8)
        while !found, Date() < deadline {
            await h.pump(0.2)
            found = try await h.controller.client.capturePane(pane.terminal.id).lines.contains { $0.contains("stale-55") && !$0.contains("echo") }
        }
        #expect(found, "keystrokes were swallowed by the stale text field")
    }

    /// Layout of the root: tab bar at the very top, canvas directly below, nothing overlapping.
    @Test func rootLayoutPutsTabBarAtTop() async throws {
        let h = try Harness(session: "tmacs-ui-9-" + String(UUID().uuidString.prefix(8)).lowercased())
        defer { Task { await h.cleanup() } }
        #expect(await h.until("pane") { h.visiblePanes().count == 1 })
        let tab = h.host.tabBarHost.frame, canvas = h.host.canvas.frame
        #expect(tab.minY == 0 && tab.height == WorkspaceRootView.tabBarHeight && tab.width == h.host.bounds.width)
        #expect(canvas.minY == tab.maxY && canvas.maxY == h.host.bounds.height)
        #expect(!h.host.overlayHost.isHidden == false, "overlay should be hidden once ready")
        #expect(h.window.appearance?.name == .darkAqua)
    }

    /// The tab bar must be legible whatever the system appearance is (semantic colours resolve per appearance).
    @Test func tabBarIsLegibleInLightAppearance() async throws {
        let h = try Harness(session: "tmacs-ui-7-" + String(UUID().uuidString.prefix(8)).lowercased())
        defer { Task { await h.cleanup() } }
        #expect(await h.until("ready") { h.controller.phase == .ready })
        #expect(await h.until("tab") { !h.controller.state.orderedWindows.isEmpty })
        for scheme in [ColorScheme.light, .dark] {
            let r = ImageRenderer(content: TabBarView(controller: h.controller).frame(width: 600)
                .environment(\.colorScheme, scheme)
                .environment(\.layoutDirection, .leftToRight))
            r.scale = 1
            let cg = try #require(r.cgImage)
            let rep = NSBitmapImageRep(cgImage: cg)
            // Tab bar is dark; legible text/icons must be clearly lighter than that background.
            var bright = 0
            for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide {
                if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.brightnessComponent > 0.55 { bright += 1 }
            } }
            #expect(bright > 40, "\(scheme): only \(bright) light pixels, tab text/controls are not legible on the dark bar")
        }
    }
}

extension WorkspaceSnapshotTests.Harness {
    /// Delivers key events through the window, the way AppKit does for a real keypress.
    func type(_ text: String) {
        for ch in text {
            let s = String(ch)
            let code: UInt16 = ch == "\r" ? 36 : 0
            guard let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s,
                                            isARepeat: false, keyCode: code) else { continue }
            NSApp.sendEvent(ev)   // through local monitors, like a real keypress
        }
    }
}
