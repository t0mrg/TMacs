import AppKit
import SwiftUI
import TMacsCore

/// Lays tmux panes out on tmux's own cell grid: pane frames are the layout rects times the cell size,
/// and the one-cell gaps tmux leaves between panes are drawn as dividers.
final class PaneCanvasView: NSView {
    static let inset: CGFloat = 8

    let controller: WorkspaceController
    private var containers: [PaneID: PaneContainerView] = [:]
    private var dividers: [DividerSpec] = []
    private var lastActive: (WindowID?, PaneID?) = (nil, nil)
    private var lastState = SessionState()

    override var isFlipped: Bool { true }

    @MainActor init(controller: WorkspaceController) {
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.background.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    private var origin: CGPoint { CGPoint(x: Self.inset, y: Self.inset) }

    private var usableSize: CGSize {
        CGSize(width: max(0, bounds.width - 2 * Self.inset), height: max(0, bounds.height - 2 * Self.inset))
    }

    private var clickMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
        guard window != nil else { return }
        // Clicking anywhere in a pane selects it in tmux (the terminal view itself handles the click too).
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            let p = self.convert(event.locationInWindow, from: nil)
            if let (id, _) = self.containers.first(where: { !$0.value.isHidden && $0.value.frame.contains(p) }) {
                MainActor.assumeIsolated { self.controller.paneClicked(id) }
            }
            return event
        }
        Task { @MainActor in
            controller.updateCellSize(CellMetrics.measure())
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        let cells = LayoutGeometry.cells(fitting: usableSize, cell: controller.cell)
        MainActor.assumeIsolated { controller.viewportChanged(cols: cells.cols, rows: cells.rows) }
        positionPanes()
    }

    @MainActor func apply(state: SessionState) {
        lastState = state
        controller.pruneTerminals()
        positionPanes()
        focusIfNeeded()
    }

    private func positionPanes() {
        let state = lastState
        let cell = MainActor.assumeIsolated { controller.cell }
        guard let wid = state.activeWindow, let win = state.windows[wid],
              let layout = win.visibleLayout ?? win.layout else {
            containers.values.forEach { $0.isHidden = true }
            dividers = []
            needsDisplay = true
            return
        }

        let frames = LayoutGeometry.paneFrames(layout.root)
        let live = Set(state.windows.values.flatMap(\.paneIDs))
        for (id, c) in containers where !live.contains(id) { c.removeFromSuperview(); containers[id] = nil }

        var shown = Set<PaneID>()
        for (id, rect) in frames {
            let c = MainActor.assumeIsolated { container(for: id) }
            var f = LayoutGeometry.points(rect, cell: cell)
            f.origin.x += origin.x; f.origin.y += origin.y
            if c.frame != f { c.frame = f }
            c.isHidden = false
            c.isActive = win.activePane == id
            c.isZoomed = win.isZoomed
            c.alwaysShowChrome = MainActor.assumeIsolated { controller.chromeAlwaysVisible }
            c.updateOutline()
            shown.insert(id)
        }
        for (id, c) in containers where !shown.contains(id) { c.isHidden = true }

        dividers = win.isZoomed ? [] : LayoutGeometry.dividers(layout.root)
        needsDisplay = true
    }

    @MainActor private func container(for id: PaneID) -> PaneContainerView {
        if let c = containers[id] { return c }
        let term = controller.terminal(for: id)
        let c = PaneContainerView(terminal: term)
        c.title = term.title
        term.onTitle = { [weak c] t in c?.title = t }
        c.onSplitRight = { [weak controller] in controller?.splitPane(id, sideBySide: true) }
        c.onSplitDown = { [weak controller] in controller?.splitPane(id, sideBySide: false) }
        c.onZoom = { [weak controller] in controller?.toggleZoom(id) }
        c.onClose = { [weak controller] in controller?.closePane(id) }
        addSubview(c)
        containers[id] = c
        return c
    }

    /// Keeps keyboard focus on tmux's active pane, unless the user is typing somewhere else (e.g. a tab rename).
    private func focusIfNeeded() {
        let state = lastState
        guard let wid = state.activeWindow, let pane = state.windows[wid]?.activePane else { return }
        guard lastActive.0 != wid || lastActive.1 != pane else { return }
        lastActive = (wid, pane)
        guard let window, let c = containers[pane] else { return }
        if window.firstResponder is NSText { return }
        window.makeFirstResponder(c.terminal.view)
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill()
        dirtyRect.fill()
        let cell = MainActor.assumeIsolated { controller.cell }
        Theme.divider.setFill()
        for d in dividers {
            var r = LayoutGeometry.points(d.rect, cell: cell)
            r.origin.x += origin.x; r.origin.y += origin.y
            // A hairline centred in tmux's one-cell gap.
            let line = d.axis == .horizontal
                ? CGRect(x: r.midX - 0.5, y: r.minY, width: 1, height: r.height)
                : CGRect(x: r.minX, y: r.midY - 0.5, width: r.width, height: 1)
            line.fill()
        }
    }
}

struct PaneCanvas: NSViewRepresentable {
    let controller: WorkspaceController
    /// Passed in (not read from the controller) so SwiftUI re-invokes `updateNSView` when it changes.
    let state: SessionState

    func makeNSView(context: Context) -> PaneCanvasView { MainActor.assumeIsolated { PaneCanvasView(controller: controller) } }

    func updateNSView(_ view: PaneCanvasView, context: Context) {
        MainActor.assumeIsolated { view.apply(state: state) }
    }
}
