import AppKit
import SwiftUI

/// Hosts one pane's terminal plus its hover chrome and active-pane outline.
final class PaneContainerView: NSView {
    let terminal: PaneTerminal
    private let chrome: NSHostingView<PaneChrome>
    private var hovering = false
    private var tracking: NSTrackingArea?

    var isActive = false { didSet { if isActive != oldValue { updateOutline() } } }
    var isZoomed = false { didSet { refreshChrome() } }
    var title = "" { didSet { refreshChrome() } }
    var alwaysShowChrome = false { didSet { updateChromeVisibility(animated: false) } }

    var onSplitRight: () -> Void = {}
    var onSplitDown: () -> Void = {}
    var onZoom: () -> Void = {}
    var onClose: () -> Void = {}
    /// Pane-drag events from the grip (phase, event); the canvas turns them into a move.
    var onDrag: (PaneGripView.Phase, NSEvent) -> Void = { _, _ in }
    private let grip = PaneGripView()

    override var isFlipped: Bool { true }

    init(terminal: PaneTerminal) {
        self.terminal = terminal
        chrome = NSHostingView(rootView: PaneChrome(title: "", isZoomed: false, onSplitRight: {}, onSplitDown: {}, onZoom: {}, onClose: {}))
        super.init(frame: .zero)
        chrome.safeAreaRegions = []
        wantsLayer = true
        // The terminal view paints the (possibly translucent) background itself.
        layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(terminal.view)
        chrome.alphaValue = 0
        addSubview(chrome)
        grip.alphaValue = 0
        grip.onEvent = { [weak self] phase, event in self?.onDrag(phase, event) }
        addSubview(grip)
        refreshChrome()
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshChrome() {
        chrome.rootView = PaneChrome(title: title, isZoomed: isZoomed,
                                     onSplitRight: { [weak self] in self?.onSplitRight() },
                                     onSplitDown: { [weak self] in self?.onSplitDown() },
                                     onZoom: { [weak self] in self?.onZoom() },
                                     onClose: { [weak self] in self?.onClose() })
        needsLayout = true
    }

    override func layout() {
        super.layout()
        terminal.view.frame = bounds
        let size = chrome.fittingSize
        chrome.frame = CGRect(x: max(4, bounds.width - size.width - 8), y: 6, width: min(size.width, bounds.width - 8), height: size.height)
        grip.frame = CGRect(x: max(2, chrome.frame.minX - 28), y: 6, width: 24, height: size.height)
    }


    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; updateChromeVisibility(animated: true) }
    override func mouseExited(with event: NSEvent) { hovering = false; updateChromeVisibility(animated: true) }

    private func updateChromeVisibility(animated: Bool) {
        let target: CGFloat = (hovering || alwaysShowChrome) ? 1 : 0
        if animated { NSAnimationContext.runAnimationGroup { $0.duration = 0.12; chrome.animator().alphaValue = target; grip.animator().alphaValue = target } }
        else { chrome.alphaValue = target; grip.alphaValue = target }
    }

    func applyTheme() {
        updateOutline()
    }

    /// Thin accent outline on the focused pane, drawn on top of the terminal.
    private let outline = CALayer()
    func updateOutline() {
        guard let layer else { return }
        if outline.superlayer == nil { layer.addSublayer(outline) }
        outline.frame = bounds
        outline.borderWidth = isActive ? 1 : 0
        outline.borderColor = Theme.accent.withAlphaComponent(0.55).cgColor
        outline.zPosition = 10
    }
}
