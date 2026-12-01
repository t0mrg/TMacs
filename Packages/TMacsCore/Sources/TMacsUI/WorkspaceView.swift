import AppKit
import Observation
import SwiftUI
import TMacsCore

/// Connection status card shown over the canvas (connecting, reconnecting, ended, failed).
/// Explicit colours: dark in every appearance.
struct StatusOverlay: View {
    var controller: WorkspaceController

    var body: some View {
        let _ = Preferences.shared.themeName
        Group {
            switch controller.connection {
            case .connected:
                EmptyView()
            case .connecting:
                if controller.phase == .ready { EmptyView() } else {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Connecting…").font(.callout).foregroundStyle(TabPalette.dim)
                        Text("Password and host-key questions appear in a separate dialog.").font(.caption).foregroundStyle(TabPalette.dim)
                    }
                    .padding(24).background(card)
                }
            case .reconnecting(let attempt, let retryAt):
                VStack(spacing: 8) {
                    Image(systemName: "wifi.exclamationmark").font(.system(size: 28)).foregroundStyle(Color.orange)
                    Text("Connection lost").font(.callout.weight(.semibold)).foregroundStyle(TabPalette.text)
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let left = max(0, Int(retryAt.timeIntervalSince(ctx.date).rounded(.up)))
                        Text(left > 0 ? "Reconnecting in \(left)s (attempt \(attempt))" : "Reconnecting… (attempt \(attempt))")
                            .font(.caption).foregroundStyle(TabPalette.dim)
                    }
                    Text("Your tmux session keeps running on the server.").font(.caption).foregroundStyle(TabPalette.dim)
                    Button("Reconnect Now") { controller.reconnectNow() }.controlSize(.small)
                }
                .padding(24).background(card)
            case .ended(let reason):
                VStack(spacing: 8) {
                    Image(systemName: "bolt.horizontal.circle").font(.system(size: 28)).foregroundStyle(TabPalette.dim)
                    Text(reason.map { "Session ended: \($0)" } ?? "Session ended").font(.callout.weight(.semibold)).foregroundStyle(TabPalette.text)
                    Text("It was closed or detached. If it still exists on the server you can reconnect to it.").font(.caption)
                        .foregroundStyle(TabPalette.dim).multilineTextAlignment(.center)
                    Button("Reconnect") { controller.reconnectNow() }.controlSize(.small)
                }
                .padding(24).background(card)
            case .failed(let f):
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 28)).foregroundStyle(Color.orange)
                    Text(f.title).font(.callout.weight(.semibold)).foregroundStyle(TabPalette.text)
                    Text(f.detail).font(.caption).foregroundStyle(TabPalette.dim).multilineTextAlignment(.center).textSelection(.enabled)
                    if let hint = f.hint { Text(hint).font(.caption).foregroundStyle(TabPalette.dim).multilineTextAlignment(.center).textSelection(.enabled) }
                    Button("Try Again") { controller.reconnectNow() }.controlSize(.small)
                }
                .padding(24).frame(maxWidth: 420).background(card)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, TabPalette.scheme)
    }

    private var card: some View { RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: Theme.tabBarBackground).opacity(0.92)) }
}

/// The whole workspace as one AppKit view: tab bar on top, pane canvas below, status overlay above the canvas.
/// SwiftUI pieces live in their own `NSHostingView`s (the same pattern as the per-pane controls), so layout and
/// rendering do not depend on how a SwiftUI window root treats safe areas or appearance.
@MainActor
public final class WorkspaceRootView: NSView {
    public static let tabBarHeight: CGFloat = 34
    /// Room for the traffic-light buttons when the title bar is hidden.
    public static let trafficLightInset: CGFloat = 78

    let controller: WorkspaceController
    let tabBarHost: TabBarHostingView
    let dragStrip = WindowDragView()
    /// Blurs what is behind a translucent window.
    let blurView = NSVisualEffectView()
    let canvas: PaneCanvasView
    let overlayHost: NSHostingView<StatusOverlay>

    public override var isFlipped: Bool { true }

    public init(controller: WorkspaceController, leadingInset: CGFloat = trafficLightInset) {
        self.controller = controller
        tabBarHost = TabBarHostingView(rootView: TabBarView(controller: controller, leadingInset: leadingInset))
        tabBarHost.interactiveFrames = { [weak controller] in MainActor.assumeIsolated { controller?.tabBarHitFrames ?? [] } }
        canvas = PaneCanvasView(controller: controller)
        overlayHost = NSHostingView(rootView: StatusOverlay(controller: controller))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.background.cgColor
        // Hosted SwiftUI must not inherit the hidden title bar's safe area (it pushed the tab bar down over the
        // first pane row) nor draw outside its frame.
        for host in [tabBarHost, overlayHost] as [NSView] { host.clipsToBounds = true }
        tabBarHost.safeAreaRegions = []
        overlayHost.safeAreaRegions = []
        blurView.material = .hudWindow
        blurView.blendingMode = .behindWindow
        blurView.state = .active
        blurView.isHidden = true
        addSubview(blurView)
        addSubview(dragStrip)          // behind the tab bar: empty tab-bar space drags the window
        addSubview(canvas)
        addSubview(tabBarHost)
        addSubview(overlayHost)
        observe()
    }

    public required init?(coder: NSCoder) { fatalError() }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The workspace is dark whatever the system appearance, so semantic colours resolve consistently.
        // Tabs must be draggable: the window must not treat a drag on its background as a window move.
        window?.isMovableByWindowBackground = false
        applyTheme()
    }

    public override func layout() {
        super.layout()
        // SwiftUI may turn this back on for its windows; tabs need drags to reach them, not move the window.
        if window?.isMovableByWindowBackground == true { window?.isMovableByWindowBackground = false }
        let h = Self.tabBarHeight
        blurView.frame = bounds
        tabBarHost.frame = CGRect(x: 0, y: 0, width: bounds.width, height: h)
        dragStrip.frame = tabBarHost.frame
        canvas.frame = CGRect(x: 0, y: h, width: bounds.width, height: max(0, bounds.height - h))
        overlayHost.frame = canvas.frame
    }

    /// Window and layer colours for the active theme (the window appearance follows the theme's brightness).
    private func applyTheme() {
        let translucent = Theme.isTranslucent
        layer?.backgroundColor = NSColor.clear.cgColor
        window?.appearance = NSAppearance(named: Theme.scheme.isDark ? .darkAqua : .aqua)
        // A translucent window must not be opaque, and its background is clear (the blur view or the desktop shows through).
        window?.isOpaque = !translucent
        window?.backgroundColor = translucent ? .clear : Theme.scheme.backgroundColor
        blurView.isHidden = !(translucent && Theme.blur)
        // With an opaque window the backdrop is the theme colour itself.
        layer?.backgroundColor = (translucent ? NSColor.clear : Theme.scheme.backgroundColor).cgColor
        canvas.applyTheme()
    }

    /// Pushes model changes into the AppKit canvas (the SwiftUI parts observe the controller themselves).
    private func observe() {
        withObservationTracking {
            _ = (Preferences.shared.themeName, Preferences.shared.fontName, Preferences.shared.fontSize, Preferences.shared.windowOpacity, Preferences.shared.windowBlur, Preferences.shared.paneContrast)
            applyTheme()
            controller.updateCellSize(CellMetrics.measure())
            canvas.apply(state: controller.state)
            overlayHost.isHidden = controller.connection == .connected || (controller.phase == .ready && controller.connection == .connecting)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }
}

/// The bar's background acts as the window's title bar: drag to move, double-click to zoom (or minimise / nothing,
/// following the system setting).
final class WindowDragView: NSView {
    enum DoubleClickAction: Equatable { case zoom, minimize, none }

    static func doubleClickAction(for setting: String?) -> DoubleClickAction {
        switch setting { case "Minimize": .minimize; case "None": .none; default: .zoom }
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            switch Self.doubleClickAction(for: UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")) {
            case .zoom: window?.zoom(nil)
            case .minimize: window?.miniaturize(nil)
            case .none: break
            }
        } else {
            window?.performDrag(with: event)
        }
    }
}

/// Passes clicks outside the tabs through to the drag strip behind it.
final class TabBarHostingView: NSHostingView<TabBarView> {
    var interactiveFrames: () -> [CGRect] = { [] }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        guard interactiveFrames().contains(where: { $0.insetBy(dx: -2, dy: -2).contains(p) }) else { return nil }
        return super.hitTest(point)
    }

    required init(rootView: TabBarView) { super.init(rootView: rootView) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

/// SwiftUI entry point: hosts a whole tmux session.
public struct WorkspaceView: NSViewRepresentable {
    let controller: WorkspaceController

    public init(controller: WorkspaceController) { self.controller = controller }

    public func makeNSView(context: Context) -> WorkspaceRootView {
        MainActor.assumeIsolated { WorkspaceRootView(controller: controller) }
    }

    public func updateNSView(_ view: WorkspaceRootView, context: Context) {}
}
