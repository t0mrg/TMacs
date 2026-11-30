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
    let tabBarHost: NSHostingView<TabBarView>
    let dragStrip = WindowDragView()
    let canvas: PaneCanvasView
    let overlayHost: NSHostingView<StatusOverlay>

    public override var isFlipped: Bool { true }

    public init(controller: WorkspaceController, leadingInset: CGFloat = trafficLightInset) {
        self.controller = controller
        tabBarHost = NSHostingView(rootView: TabBarView(controller: controller, leadingInset: leadingInset))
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
        applyTheme()
    }

    public override func layout() {
        super.layout()
        let h = Self.tabBarHeight
        tabBarHost.frame = CGRect(x: 0, y: 0, width: bounds.width, height: h)
        dragStrip.frame = tabBarHost.frame
        canvas.frame = CGRect(x: 0, y: h, width: bounds.width, height: max(0, bounds.height - h))
        overlayHost.frame = canvas.frame
    }

    /// Window and layer colours for the active theme (the window appearance follows the theme's brightness).
    private func applyTheme() {
        layer?.backgroundColor = Theme.background.cgColor
        window?.appearance = NSAppearance(named: Theme.scheme.isDark ? .darkAqua : .aqua)
        window?.backgroundColor = Theme.background
        canvas.applyTheme()
    }

    /// Pushes model changes into the AppKit canvas (the SwiftUI parts observe the controller themselves).
    private func observe() {
        withObservationTracking {
            _ = (Preferences.shared.themeName, Preferences.shared.fontName, Preferences.shared.fontSize)
            applyTheme()
            controller.updateCellSize(CellMetrics.measure())
            canvas.apply(state: controller.state)
            overlayHost.isHidden = controller.connection == .connected || (controller.phase == .ready && controller.connection == .connecting)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }
}

/// Plain view that lets a mouse-down move the window (drag area behind the tab bar).
final class WindowDragView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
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
