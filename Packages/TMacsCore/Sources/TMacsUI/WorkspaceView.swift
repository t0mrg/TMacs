import AppKit
import Observation
import SwiftUI
import TMacsCore

/// "Connecting…" / "Session ended" card shown over the canvas. Explicit colours (dark in every appearance).
struct StatusOverlay: View {
    var controller: WorkspaceController

    var body: some View {
        Group {
            switch controller.phase {
            case .connecting:
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Connecting…").font(.callout).foregroundStyle(TabPalette.dim)
                }
                .padding(24).background(card)
            case .disconnected:
                VStack(spacing: 6) {
                    Image(systemName: "bolt.horizontal.circle").font(.system(size: 28)).foregroundStyle(TabPalette.dim)
                    Text(controller.state.exitReason.map { "Session ended: \($0)" } ?? "Disconnected")
                        .font(.callout).foregroundStyle(TabPalette.text)
                    Text("The tmux session keeps running on the server.").font(.caption).foregroundStyle(TabPalette.dim)
                }
                .padding(24).background(card)
            case .ready:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }

    private var card: some View { RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.55)) }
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
        window?.appearance = NSAppearance(named: .darkAqua)
        window?.backgroundColor = Theme.background
    }

    public override func layout() {
        super.layout()
        let h = Self.tabBarHeight
        tabBarHost.frame = CGRect(x: 0, y: 0, width: bounds.width, height: h)
        dragStrip.frame = tabBarHost.frame
        canvas.frame = CGRect(x: 0, y: h, width: bounds.width, height: max(0, bounds.height - h))
        overlayHost.frame = canvas.frame
    }

    /// Pushes model changes into the AppKit canvas (the SwiftUI parts observe the controller themselves).
    private func observe() {
        withObservationTracking {
            canvas.apply(state: controller.state)
            overlayHost.isHidden = controller.phase == .ready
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
