import AppKit

/// Small handle beside a pane's controls: drag it onto another pane to move or swap panes.
final class PaneGripView: NSView {
    enum Phase { case began, moved, ended }
    var onEvent: (Phase, NSEvent) -> Void = { _, _ in }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let capsule = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor.black.withAlphaComponent(0.62).setFill(); capsule.fill()
        NSColor.white.withAlphaComponent(0.10).setStroke(); capsule.lineWidth = 0.5; capsule.stroke()
        // Six dots: the usual "grab here" mark.
        NSColor.white.withAlphaComponent(0.7).setFill()
        let cx = bounds.midX, cy = bounds.midY
        for dx in [-2.5, 2.5] as [CGFloat] { for dy in [-4, 0, 4] as [CGFloat] {
            NSBezierPath(ovalIn: CGRect(x: cx + dx - 1, y: cy + dy - 1, width: 2, height: 2)).fill()
        } }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) { NSCursor.closedHand.push(); onEvent(.began, event) }
    override func mouseDragged(with event: NSEvent) { onEvent(.moved, event) }
    override func mouseUp(with event: NSEvent) { NSCursor.pop(); onEvent(.ended, event) }

    override var toolTip: String? {
        get { "Drag onto another pane to move it. Drop on the middle to swap." }
        set {}
    }
}
