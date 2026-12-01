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
    private var lastState = SessionState()

    override var isFlipped: Bool { true }

    @MainActor init(controller: WorkspaceController) {
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        // Gaps between panes are painted in draw(); the panes paint themselves (so translucency is not applied twice).
    }

    required init?(coder: NSCoder) { fatalError() }

    private var origin: CGPoint { CGPoint(x: Self.inset, y: Self.inset) }

    private var usableSize: CGSize {
        CGSize(width: max(0, bounds.width - 2 * Self.inset), height: max(0, bounds.height - 2 * Self.inset))
    }

    private var clickMonitor: Any?
    private var keyMonitor: Any?
    private var keyObserver: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
        if let o = keyObserver { NotificationCenter.default.removeObserver(o); keyObserver = nil }
        guard window != nil else { return }
        installKeyRouting()
        // Clicking anywhere in a pane selects it in tmux (the terminal view itself handles the click too).
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            let p = self.convert(event.locationInWindow, from: nil)
            if let (id, c) = self.containers.first(where: { !$0.value.isHidden && $0.value.frame.contains(p) }) {
                MainActor.assumeIsolated {
                    self.controller.paneClicked(id)
                    if self.window?.firstResponder !== c.terminal.view { self.window?.makeFirstResponder(c.terminal.view) }
                }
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

    private var seenGeneration = 0

    /// Re-colours the canvas and every pane container for the active theme.
    @MainActor func applyTheme() {
        for c in containers.values { c.applyTheme() }
        needsDisplay = true
    }

    @MainActor func apply(state: SessionState) {
        // A new tmux connection replaced the old one: its terminals are gone, so drop their views too.
        if controller.generation != seenGeneration {
            seenGeneration = controller.generation
            for c in containers.values { c.removeFromSuperview() }
            containers.removeAll()
        }
        lastState = state
        controller.pruneTerminals()
        positionPanes()
        ensureFocus()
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
            c.alwaysShowChrome = MainActor.assumeIsolated { controller.chromeAlwaysVisible } || (win.isZoomed && id == win.activePane)
            c.updateOutline()
            shown.insert(id)
        }
        for (id, c) in containers where !shown.contains(id) { c.isHidden = true }

        dividers = win.isZoomed ? [] : LayoutGeometry.dividers(layout.root)
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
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
        c.onDrag = { [weak self] phase, event in self?.paneDrag(id, phase, event) }
        addSubview(c)
        containers[id] = c
        return c
    }

    /// The terminal view of tmux's active pane in the active window, if shown.
    @MainActor private var activeTerminalView: NSView? {
        let state = lastState
        guard let wid = state.activeWindow, let win = state.windows[wid], let pane = win.activePane,
              let c = containers[pane], !c.isHidden else { return nil }
        return c.terminal.view
    }

    /// True while the user is typing into something that is not a terminal (the inline tab rename field).
    @MainActor private var userIsEditingElsewhere: Bool {
        if controller.renamingWindow != nil { return true }
        if let tv = window?.firstResponder as? NSTextView, !(tv.isDescendant(of: self)) {
            // A field editor outside the canvas: only the tab rename can legitimately own it.
            return tv.superview != nil && tv.window != nil && controller.renamingWindow != nil
        }
        return false
    }

    /// Keeps keyboard focus on tmux's active pane. Unlike a one-shot focus on change, this repairs focus whenever
    /// it is somewhere useless (nothing, the window, a stale text-field editor left over from the connect form).
    @MainActor func ensureFocus() {
        guard let window, !userIsEditingElsewhere, let term = activeTerminalView, window.firstResponder !== term else { return }
        let state = lastState
        let activeKey = state.activeWindow.flatMap { w in state.windows[w]?.activePane.map { "\(w)/\($0)" } }
        let activeChanged = activeKey != lastFocusKey
        lastFocusKey = activeKey
        // If tmux's active pane did not change, leave focus alone when the user already put it in some terminal
        // (e.g. just clicked another pane); otherwise (active pane changed, or focus is somewhere useless) move it.
        if !activeChanged, let current = window.firstResponder as? NSView, current.isDescendant(of: self), current !== self { return }
        window.makeFirstResponder(term)
    }
    private var lastFocusKey: String?

    /// Keystrokes always reach the active pane: if focus is anywhere other than a terminal (and the user is not
    /// editing a tab name), refocus and deliver the event to the terminal. Command-key shortcuts are left alone.
    private func installKeyRouting() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, !event.modifierFlags.contains(.command) else { return event }
            nonisolated(unsafe) var result: NSEvent? = event
            MainActor.assumeIsolated {
                if self.userIsEditingElsewhere { return }
                guard let term = self.activeTerminalView, self.window?.firstResponder !== term else { return }
                self.window?.makeFirstResponder(term)
                term.keyDown(with: event)
                result = nil
            }
            return result
        }
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ensureFocus() }
        }
        Task { @MainActor in self.ensureFocus() }
    }

    // MARK: Dragging dividers (#40)

    private var dividerDrag: (spec: DividerSpec, start: CGPoint, baseSize: Int)?

    private func dividerFrame(_ d: DividerSpec) -> CGRect {
        let cell = MainActor.assumeIsolated { controller.cell }
        var r = LayoutGeometry.points(d.rect, cell: cell)
        r.origin.x += origin.x; r.origin.y += origin.y
        return r.insetBy(dx: d.axis == .horizontal ? -2 : 0, dy: d.axis == .vertical ? -2 : 0)
    }

    private func divider(at p: CGPoint) -> DividerSpec? { dividers.first { dividerFrame($0).contains(p) } }

    override func resetCursorRects() {
        for d in dividers { addCursorRect(dividerFrame(d), cursor: d.axis == .horizontal ? .resizeLeftRight : .resizeUpDown) }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let d = divider(at: p), let base = MainActor.assumeIsolated({ controller.paneSize(d.before, axis: d.axis) }) {
            dividerDrag = (d, p, base)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag = dividerDrag else { return super.mouseDragged(with: event) }
        let p = convert(event.locationInWindow, from: nil)
        let cell = MainActor.assumeIsolated { controller.cell }
        let horizontal = drag.spec.axis == .horizontal
        let delta = Int(((horizontal ? p.x - drag.start.x : p.y - drag.start.y) / (horizontal ? cell.width : cell.height)).rounded())
        MainActor.assumeIsolated { controller.resizePane(drag.spec.before, axis: drag.spec.axis, to: max(1, drag.baseSize + delta)) }
    }

    override func mouseUp(with event: NSEvent) {
        if dividerDrag != nil { dividerDrag = nil } else { super.mouseUp(with: event) }
    }

    // MARK: Dragging panes (#41)

    private var draggedPane: PaneID?
    private let dropLayer = CALayer()

    /// Which pane is under `p` (other than the dragged one) and which part of it.
    func dropTarget(at p: CGPoint, excluding source: PaneID) -> (pane: PaneID, zone: WorkspaceController.DropZone, rect: CGRect)? {
        guard let (id, c) = containers.first(where: { $0.key != source && !$0.value.isHidden && $0.value.frame.contains(p) }) else { return nil }
        let f = c.frame
        let u = (p.x - f.minX) / f.width, v = (p.y - f.minY) / f.height
        if abs(u - 0.5) < 0.22 && abs(v - 0.5) < 0.22 { return (id, .center, f) }
        let m = min(u, 1 - u, v, 1 - v)
        if m == u { return (id, .left, CGRect(x: f.minX, y: f.minY, width: f.width / 2, height: f.height)) }
        if m == 1 - u { return (id, .right, CGRect(x: f.midX, y: f.minY, width: f.width / 2, height: f.height)) }
        if m == v { return (id, .top, CGRect(x: f.minX, y: f.minY, width: f.width, height: f.height / 2)) }
        return (id, .bottom, CGRect(x: f.minX, y: f.midY, width: f.width, height: f.height / 2))
    }

    private func paneDrag(_ id: PaneID, _ phase: PaneGripView.Phase, _ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        switch phase {
        case .began:
            draggedPane = id
            if dropLayer.superlayer == nil, let layer {
                dropLayer.zPosition = 100
                dropLayer.cornerRadius = 6
                layer.addSublayer(dropLayer)
            }
            dropLayer.isHidden = true
        case .moved:
            guard let src = draggedPane else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            if let t = dropTarget(at: p, excluding: src) {
                dropLayer.frame = t.rect.insetBy(dx: 2, dy: 2)
                dropLayer.backgroundColor = Theme.accent.withAlphaComponent(t.zone == .center ? 0.18 : 0.28).cgColor
                dropLayer.borderColor = Theme.accent.cgColor
                dropLayer.borderWidth = 2
                dropLayer.isHidden = false
            } else {
                dropLayer.isHidden = true
            }
            CATransaction.commit()
        case .ended:
            defer { draggedPane = nil; dropLayer.isHidden = true }
            guard let src = draggedPane, let t = dropTarget(at: p, excluding: src) else { return }
            MainActor.assumeIsolated { controller.movePane(src, onto: t.pane, zone: t.zone) }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // The gutter (bounds minus the panes, even-odd) is a distinct colour so panes read as separate cards, and it is
        // the only thing painted here: the panes paint themselves, so translucency is never applied twice.
        let panes = containers.values.filter { !$0.isHidden }
        let gaps = NSBezierPath(rect: bounds)
        for c in panes { gaps.appendRect(c.frame) }
        gaps.windingRule = .evenOdd
        Theme.gutter.setFill()
        gaps.fill()
        // A 1pt border just outside every pane, and a 2pt accent border round the active one. Drawn in the gutter so
        // it never covers terminal text.
        for c in panes {
            let rect = c.frame
            Theme.divider.setStroke()
            let outer = NSBezierPath(rect: rect.insetBy(dx: -0.5, dy: -0.5))
            outer.lineWidth = 1
            outer.stroke()
            if c.isActive {
                Theme.accent.setStroke()
                let ring = NSBezierPath(rect: rect.insetBy(dx: -2, dy: -2))
                ring.lineWidth = 2
                ring.stroke()
            }
        }
    }
}
