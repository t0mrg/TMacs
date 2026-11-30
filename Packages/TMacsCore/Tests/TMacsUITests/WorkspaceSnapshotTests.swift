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
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] != nil))
struct WorkspaceSnapshotTests {
    nonisolated static let config = ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] ?? ""

    @MainActor final class Harness {
        let controller: WorkspaceController
        let window: NSWindow
        let host: NSHostingView<WorkspaceView>
        let session: String

        init(session: String, size: CGSize = CGSize(width: 1000, height: 640)) throws {
            _ = NSApplication.shared
            self.session = session
            controller = try WorkspaceController.connect(host: "tmacs-test", session: session, sshConfigPath: WorkspaceSnapshotTests.config)
            controller.chromeAlwaysVisible = true
            host = NSHostingView(rootView: WorkspaceView(controller: controller))
            window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.contentView = host
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = Theme.background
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

        var canvas: PaneCanvasView? { find(PaneCanvasView.self, in: host) }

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
        let sizeLine = try await h.controller.client.send("display-message -p '#{window_width}x#{window_height}'")
        let cols = Int(pane.frame.width / cell.width), rows = Int(pane.frame.height / cell.height)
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

    @Test func resizingTheWindowResizesTmux() async throws {
        let h = try Harness(session: "tmacs-ui-4-" + String(UUID().uuidString.prefix(8)).lowercased())
        defer { Task { await h.cleanup() } }
        #expect(await h.until("one pane") { h.visiblePanes().count == 1 })
        let before = try #require(h.visiblePanes().first).frame
        let target = CGSize(width: min(700, before.width + 16 - 200), height: 420)
        h.window.setContentSize(target)
        h.host.frame = CGRect(origin: .zero, size: target)
        h.host.needsLayout = true
        h.host.layoutSubtreeIfNeeded()
        let shrank = await h.until("smaller") { (h.visiblePanes().first?.frame.width ?? before.width) < before.width }
        #expect(shrank, "before \(before), now \(String(describing: h.visiblePanes().first?.frame)), host \(h.host.frame), canvas \(String(describing: h.canvas?.frame)), viewport cells \(h.controller.cell)")
        let after = try #require(h.visiblePanes().first).frame
        let cell = h.controller.cell
        let tmuxSize = try await h.controller.client.send("display-message -p '#{window_width}x#{window_height}'")
        #expect(tmuxSize.first == "\(Int(after.width / cell.width))x\(Int(after.height / cell.height))")
    }
}
