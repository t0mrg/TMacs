import AppKit
import SwiftUI
import TMacsCore
import TMacsUI
import WebKit

@main
struct TMacsApp: App {
    @State private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        // The home screen: saved connections. One instance.
        Window("TMacs", id: "home") {
            HomeView(model: model, openWorkspace: { openWindow(value: $0) }, openFiles: { openWindow(value: $0) })
                .task { await autoConnectForDevelopment() }
        }
        .defaultSize(width: 760, height: 520)

        // One window per tmux session. Opening the same host+session again focuses the existing window.
        WindowGroup("tmux", for: WorkspaceRequest.self) { $request in
            if let request {
                WorkspaceWindow(model: model, request: request)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 720)
        .commands { WorkspaceCommands() }

        // Remote file browser/viewer: one window per host+path request.
        WindowGroup("Remote Files", for: RemoteFileRequest.self) { $request in
            if let request {
                RemoteFileView(request: request, probe: model.probe)
            }
        }
        .defaultSize(width: 1000, height: 680)
        .commands { RemoteFileCommands() }

        Settings { PreferencesView() }
    }

    /// Developer hook: TMACS_AUTOCONNECT=1 with TMACS_HOST / TMACS_SESSION opens a workspace straight away.
    private func autoConnectForDevelopment() async {
        let env = ProcessInfo.processInfo.environment
        // TMACS_AUTOFILES=<host>|<path> opens a remote file window and logs the window titles (diagnostics).
        if let spec = env["TMACS_AUTOFILES"], let dump = env["TMACS_DEBUG_DUMP"] {
            let parts = spec.split(separator: "|", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                openWindow(value: RemoteFileRequest(host: parts[0], path: parts[1]))
                try? await Task.sleep(for: .seconds(8))
                // A window nobody can see is "occluded" and WebKit throttles its pages: bring it to the front and give it time.
                if let w = NSApp.windows.first(where: { $0.title.contains("—") }) { NSApp.activate(ignoringOtherApps: true); w.orderFrontRegardless(); w.makeKeyAndOrderFront(nil) }
                try? await Task.sleep(for: .seconds(20))
                func tree(_ v: NSView, _ d: Int, _ out: inout [String]) {
                    let n = String(describing: type(of: v))
                    if d <= 12, !n.hasPrefix("_") || n.contains("Segmented") { let wf = v.convert(v.bounds, to: nil)
                        out.append(String(repeating: " ", count: d) + "\(n) winFrame=(\(Int(wf.minX)),\(Int(wf.minY)),\(Int(wf.width)),\(Int(wf.height))) hidden=\(v.isHidden)" + ((v as? NSTextView).map { " text=\($0.string.count)" } ?? "")) }
                    v.subviews.forEach { tree($0, d + 1, &out) }
                }
                func dumpWindows(_ label: String) -> String {
                    var out = ["=== \(label)"]
                    for w in NSApp.windows where w.title.contains("—") { out.append("window \(w.title) frame=\(w.frame)"); if let cv = w.contentView { tree(cv, 0, &out) } }
                    return out.joined(separator: "\n")
                }
                if env["TMACS_AUTOFILES_SIZE"] != nil, let w = NSApp.windows.first(where: { $0.title.contains("—") }) { w.setFrame(NSRect(x: w.frame.minX, y: w.frame.maxY - 590, width: 1000, height: 590), display: true); try? await Task.sleep(for: .seconds(3)) }
                var report = dumpWindows("after load")
                if let spec = env["TMACS_AUTOFILES_CLICK"], let w = NSApp.windows.first(where: { $0.title.contains("—") }) {
                    // Real mouse events at points measured from the window's top-left, one after another.
                    NSApp.activate(ignoringOtherApps: true)
                    w.makeKeyAndOrderFront(nil)
                    try? await Task.sleep(for: .seconds(1))
                    for item in spec.split(separator: ";") {
                        let xy = item.split(separator: ",").compactMap { Double($0) }
                        guard xy.count == 2 else { continue }
                        let point = NSPoint(x: xy[0], y: w.frame.height - xy[1])
                        func send(_ type: NSEvent.EventType, count: Int) {
                            if let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1) { NSApp.sendEvent(e) }
                        }
                        let before = w.title
                        for _ in 1...3 where w.title == before {
                            send(.mouseMoved, count: 0)
                            try? await Task.sleep(for: .milliseconds(400))
                            send(.leftMouseDown, count: 1)
                            try? await Task.sleep(for: .milliseconds(150))
                            send(.leftMouseUp, count: 1)
                            try? await Task.sleep(for: .seconds(2))
                        }
                        report += "\nCLICK \(item): \(before) -> \(w.title)"
                        report += "\n" + captureOwnWindow(w, to: dump + ".click-\(Int(xy[1])).png")
                    }
                }
                if env["TMACS_AUTOFILES_SOURCE"] != nil {
                    func segmented(_ v: NSView) -> NSSegmentedControl? { (v as? NSSegmentedControl) ?? v.subviews.lazy.compactMap(segmented).first }
                    if let w = NSApp.windows.first(where: { $0.title.contains("—") }), let cv = w.contentView, let seg = segmented(cv) {
                        seg.selectedSegment = 1
                        seg.sendAction(seg.action, to: seg.target)
                        try? await Task.sleep(for: .seconds(4))
                        if env["TMACS_AUTOFILES_EDIT"] != nil {
                            func button(_ v: NSView, _ title: String) -> NSButton? { (v as? NSButton).flatMap { $0.title == title ? $0 : nil } ?? v.subviews.lazy.compactMap { button($0, title) }.first }
                            report += "\nEDIT button: \(button(cv, "Edit") != nil)"
                            button(cv, "Edit")?.performClick(nil)
                            try? await Task.sleep(for: .seconds(3))
                        }
                        report += "\n" + dumpWindows("after choosing Source")
                        func editor(_ v: NSView) -> NSTextView? { (v as? NSTextView).flatMap { $0.isEditable == false && $0.string.count > 100 ? $0 : nil } ?? v.subviews.lazy.compactMap(editor).first }
                        if let tv = editor(cv), let scroll = tv.enclosingScrollView, let storage = tv.textStorage {
                            let fg = storage.attribute(.foregroundColor, at: min(200, storage.length - 1), effectiveRange: nil) as? NSColor
                            var colours = Set<String>()
                            storage.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: min(storage.length, 4000))) { v, _, _ in if let c = v as? NSColor { colours.insert(c.usingColorSpace(.sRGB).map { String(format: "%02x%02x%02x", Int($0.redComponent * 255), Int($0.greenComponent * 255), Int($0.blueComponent * 255)) } ?? "?") } }
                            var differing = 0
                            if let rep = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) {
                                scroll.cacheDisplay(in: scroll.bounds, to: rep)
                                let bg = rep.colorAt(x: rep.pixelsWide - 30, y: rep.pixelsHigh - 30)!.usingColorSpace(.sRGB)!
                                for y in stride(from: 0, to: rep.pixelsHigh, by: 2) { for x in stride(from: 70, to: rep.pixelsWide - 20, by: 2) {
                                    let c = rep.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                                    if abs(c.redComponent - bg.redComponent) + abs(c.greenComponent - bg.greenComponent) + abs(c.blueComponent - bg.blueComponent) > 0.25 { differing += 1 }
                                } }
                            }
                            report += "\nSOURCE: textColor@200=\(String(describing: fg)) colours=\(colours.sorted()) tvBackground=\(tv.backgroundColor) scrollBackground=\(scroll.backgroundColor) drawsBackground=\(tv.drawsBackground) differingPixels=\(differing) appearance=\(w.effectiveAppearance.name.rawValue)"
                        } else { report += "\nSOURCE: no editor text view found" }
                    } else { report += "\nno segmented control found" }
                }
                if let w = NSApp.windows.first(where: { $0.title.contains("—") }) {
                    report += "\n" + captureOwnWindow(w, to: dump + ".window.png")
                    // Web content (Markdown preview, code view) is not part of a window capture: snapshot each web view.
                    func webViews(_ v: NSView, _ out: inout [WKWebView]) { if let w = v as? WKWebView { out.append(w) }; v.subviews.forEach { webViews($0, &out) } }
                    var found: [WKWebView] = []
                    if let cv = w.contentView { webViews(cv, &found) }
                    for (i, web) in found.enumerated() {
                        if let image = try? await web.takeSnapshot(configuration: nil), let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                            try? png.write(to: URL(fileURLWithPath: dump + ".web\(i).png"))
                            report += "\nweb view \(i) snapshot \(Int(image.size.width))x\(Int(image.size.height))"
                        } else { report += "\nweb view \(i) snapshot failed" }
                        let info = try? await web.evaluateJavaScript("(function(){ var c = document.getElementById('code'); var ta = document.getElementById('ta'); if (!c) return 'markdown page: ' + document.body.innerText.length + ' chars'; var r = c.getBoundingClientRect(); return 'code page: text=' + ta.value.length + ' lines=' + tmacs.lineCount() + ' rect=' + Math.round(r.width) + 'x' + Math.round(r.height) + ' color=' + getComputedStyle(c).color + ' bg=' + getComputedStyle(document.body).backgroundColor + ' spans=' + c.querySelectorAll('span').length + ' readOnly=' + ta.readOnly; })()")
                        report += "\nweb view \(i) page: \(String(describing: info))"
                    }
                }
                report += "\nCODE PAGE LOG:\n" + CodePageDebug.log.joined(separator: "\n")
                try? report.write(toFile: dump + ".files", atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            }
        }
        guard env["TMACS_AUTOCONNECT"] != nil, let host = env["TMACS_HOST"], !host.isEmpty else { return }
        openWindow(value: WorkspaceRequest(host: host, session: env["TMACS_SESSION"] ?? "main"))
        if DebugProbe.path != nil {
            for _ in 0..<100 where DebugProbe.controller == nil { try? await Task.sleep(for: .milliseconds(100)) }
            if let c = DebugProbe.controller { await DebugProbe.run(controller: c) }
        }
    }
}


/// Diagnostics: captures one of this app's own windows through CGWindowListCreateImage (looked up at run time because
/// the SDK marks it unavailable) and writes a PNG. Returns a short status string.
@MainActor func captureOwnWindow(_ window: NSWindow, to path: String) -> String {
    typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let handle = dlopen(nil, RTLD_NOW), let sym = dlsym(handle, "CGWindowListCreateImage") else { return "CGWindowListCreateImage not found" }
    let fn = unsafeBitCast(sym, to: Fn.self)
    // kCGWindowListOptionIncludingWindow = 8, kCGWindowImageBoundsIgnoreFraming = 1
    guard let image = fn(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue() else { return "capture returned nil" }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let png = rep.representation(using: .png, properties: [:]) else { return "png failed" }
    try? png.write(to: URL(fileURLWithPath: path))
    return "captured \(image.width)x\(image.height) -> \(path)"
}

/// Hosts one tmux session: connects over ssh when the window appears and disconnects when it goes away.
struct WorkspaceWindow: View {
    @Environment(\.openWindow) private var openWindow
    let model: AppModel
    let request: WorkspaceRequest
    @State private var workspace: WorkspaceController?
    @State private var error: String?

    var body: some View {
        Group {
            if let workspace {
                WorkspaceView(controller: workspace)
                    .ignoresSafeArea()      // tab bar sits in the (hidden) title bar area, beside the traffic lights
                    .navigationTitle("\(request.session) — \(request.host)")
                    .focusedSceneValue(\.workspace, workspace)
                    .onAppear { workspace.openRemoteFile = { openWindow(value: $0) } }
            } else if let error {
                VStack(spacing: 10) {
                    Text("Could not connect").font(.headline)
                    Text(error).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Connecting to \(request.host)…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 520, minHeight: 340)
        .task {
            guard workspace == nil else { return }
            do {
                let c = try WorkspaceController.connect(host: request.host, session: request.session,
                                                        sshConfigPath: model.sshConfigOverride,
                                                        extraSSHOptions: model.probe.controlOptions(master: false),
                                                        environment: model.sshEnvironment(for: request.host))
                workspace = c
                DebugProbe.controller = c
            } catch { self.error = "\(error)" }
        }
        // Close the ssh connection when the window goes away or the app quits (the tmux session keeps running).
        .onDisappear { workspace?.disconnect() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in workspace?.disconnect() }
    }
}
