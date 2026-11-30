import AppKit
import Foundation
import TMacsCore
import TMacsUI

/// Developer diagnostic, active only when TMACS_DEBUG_DUMP=<file> is set: after connecting it dumps the real
/// window/view/focus state, resizes the window, types a command through the real event path, and dumps again.
@MainActor
enum DebugProbe {
    /// Set by the workspace window so the probe can find the controller of the session it opened.
    static var controller: WorkspaceController?

    /// The window that hosts a workspace (the home window also exists now).
    static func workspaceWindow() -> NSWindow? {
        func has(_ v: NSView) -> Bool { v is WorkspaceRootView || v.subviews.contains(where: has) }
        return NSApp.windows.first { $0.contentView.map(has) ?? false }
    }

    static var path: String? { ProcessInfo.processInfo.environment["TMACS_DEBUG_DUMP"] }

    /// Emulates the user's flow: focus the host text field, then press Return (default button).
    static func emulateFormConnect() async {
        try? await Task.sleep(for: .seconds(1))
        guard let w = workspaceWindow() else { return }
        func firstField(_ v: NSView) -> NSTextField? {
            if let f = v as? NSTextField, f.isEditable { return f }
            for s in v.subviews { if let f = firstField(s) { return f } }
            return nil
        }
        if let cv = w.contentView, let f = firstField(cv) { w.makeFirstResponder(f) }
        func button(_ v: NSView) -> NSButton? {
            if let b = v as? NSButton, b.title == "Connect" { return b }
            for s in v.subviews { if let b = button(s) { return b } }
            return nil
        }
        if let cv = w.contentView, let b = button(cv) { b.performClick(nil) }
    }

    static func run(controller: WorkspaceController) async {
        guard let path else { return }
        var out = ""
        func log(_ s: String) { out += s + "\n"; try? out.write(toFile: path, atomically: true, encoding: .utf8) }
        func tmuxSize() async -> String {
            ((try? await controller.client.send("display-message -p '#{window_width}x#{window_height}'"))?.first) ?? "?"
        }
        func dump(_ label: String) async {
            log("=== \(label)")
            log("app active: \(NSApp.isActive), windows: \(NSApp.windows.count), key: \(NSApp.keyWindow != nil), main: \(NSApp.mainWindow != nil)")
            guard let w = workspaceWindow() else { log("no window"); return }
            log("window frame: \(w.frame) content: \(w.contentLayoutRect) appearance: \(w.effectiveAppearance.name.rawValue) isKey: \(w.isKeyWindow)")
            log("movableByBackground: \(w.isMovableByWindowBackground) opaque: \(w.isOpaque) styleMask: \(w.styleMask.rawValue)")
            log("firstResponder: \(String(describing: w.firstResponder.map { type(of: $0) }))")
            log("tmux window size: \(await tmuxSize())  cell: \(controller.cell)  status: \(controller.statusText)  warning: \(controller.warningText ?? "none")")
            func walk(_ v: NSView, _ d: Int) {
                let name = String(describing: type(of: v))
                if d <= 7, !name.hasPrefix("_"), name.contains("Pane") || name.contains("TerminalView") || name.contains("HostingView") || name.contains("Canvas") || d <= 2 {
                    log(String(repeating: "  ", count: d) + "\(name) frame=\(v.frame) hidden=\(v.isHidden) safe=\(v.safeAreaInsets.top)")
                }
                v.subviews.forEach { walk($0, d + 1) }
            }
            if let cv = w.contentView { walk(cv, 0) }
        }

        func snapshot(_ name: String) {
            guard let w = workspaceWindow(), let v = w.contentView else { return }
            // Render the real, on-screen view tree (own-process content needs no screen-recording permission).
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            let url = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("\(name).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            log("snapshot -> \(url.path)")
            // Second method: render the layer tree (includes SwiftUI's layers).
            let scale = 2
            let wpx = Int(v.bounds.width) * scale, hpx = Int(v.bounds.height) * scale
            if let ctx = CGContext(data: nil, width: wpx, height: hpx, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue), let layer = v.layer {
                ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                layer.render(in: ctx)
                if let img = ctx.makeImage() {
                    let r2 = NSBitmapImageRep(cgImage: img)
                    let u2 = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("\(name)-layer.png")
                    try? r2.representation(using: .png, properties: [:])?.write(to: u2)
                    log("layer snapshot -> \(u2.path)")
                }
            }
            // Third method: ask the system to capture this app's own window (no permission needed for own windows).
            let url3 = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("\(name)-screen.png")
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = ["-x", "-o", "-l", "\(w.windowNumber)", url3.path]
            let errPipe = Pipe(); proc.standardError = errPipe
            try? proc.run(); proc.waitUntilExit()
            let err = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            log("screencapture exit \(proc.terminationStatus) \(err) -> \(url3.path)")
            func texts(_ el: Any?, _ d: Int) {
                guard d < 12, let e = el as? NSAccessibilityProtocol else { return }
                let role = e.accessibilityRole()?.rawValue ?? "?"
                let label = e.accessibilityLabel() ?? ""
                let value = String(describing: e.accessibilityValue() ?? "")
                if role == "AXStaticText" || role == "AXButton" || role == "AXRadioButton" || role == "AXTextField" { log("  AX \(role) label=\(label) value=\(value) frame=\(e.accessibilityFrame())") }
                for c in e.accessibilityChildren() ?? [] { texts(c, d + 1) }
            }
            texts(w, 0)
        }
        try? await Task.sleep(for: .seconds(3))
        controller.newWindow(); controller.newWindow()
        try? await Task.sleep(for: .seconds(2))
        snapshot("real-window-1")
        await dump("after connect")
        guard let w = workspaceWindow() else { return }
        w.setContentSize(CGSize(width: 760, height: 460))
        try? await Task.sleep(for: .seconds(2))
        await dump("after shrinking window to 760x460")
        w.setContentSize(CGSize(width: 1200, height: 800))
        try? await Task.sleep(for: .seconds(2))
        await dump("after growing window to 1200x800")

        // Type through the real event path.
        for ch in "echo probe-$((40+2))\r" {
            let s = String(ch)
            if let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: w.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s,
                                         isARepeat: false, keyCode: ch == "\r" ? 36 : 0) {
                NSApp.sendEvent(ev)
            }
        }
        try? await Task.sleep(for: .seconds(2))
        if let pane = controller.state.activeWindow.flatMap({ controller.state.windows[$0]?.activePane }),
           let cap = try? await controller.client.capturePane(pane) {
            log("=== pane capture after typing:\n" + cap.lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n"))
        }
        // Prefix key: Ctrl-B then c must create a window (via the server's key table), not type into the shell.
        let before = controller.state.windows.count
        func press(_ chars: String, ignoring: String, flags: NSEvent.ModifierFlags, code: UInt16) {
            if let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: ignoring,
                                         isARepeat: false, keyCode: code) { NSApp.sendEvent(ev) }
        }
        press("\u{02}", ignoring: "b", flags: [.control], code: 11)
        press("c", ignoring: "c", flags: [], code: 8)
        try? await Task.sleep(for: .seconds(2))
        log("=== prefix test: windows \(before) -> \(controller.state.windows.count) status: \(controller.statusText)")
        log("=== done")
        NSApp.terminate(nil)
    }
}
