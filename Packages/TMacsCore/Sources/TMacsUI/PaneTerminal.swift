import AppKit
import SwiftTerm
import TMacsCore

/// One tmux pane's terminal emulator. Output arrives from tmux; keystrokes go back via `onInput`.
@MainActor
public final class PaneTerminal: NSObject, TerminalViewDelegate {
    public let id: PaneID
    let view: TerminalView
    public private(set) var title = ""

    var onInput: (([UInt8]) -> Void)?
    var onTitle: ((String) -> Void)?

    // Output that arrives while the initial capture is in flight is held back, then replayed after it.
    private var restoring = true
    private var held: [[UInt8]] = []

    init(id: PaneID) {
        self.id = id
        view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 400), font: Theme.font)
        super.init()
        view.terminalDelegate = self
        view.nativeBackgroundColor = Theme.background
        view.nativeForegroundColor = Theme.foreground
    }

    /// Live output from tmux.
    func receive(_ bytes: [UInt8]) {
        if restoring { held.append(bytes) } else { view.feed(byteArray: bytes[...]) }
    }

    /// Paints the captured screen, then replays anything that arrived meanwhile.
    func finishRestore(with capture: PaneCapture?) {
        guard restoring else { return }
        restoring = false
        if let capture { view.feed(byteArray: capture.terminalBytes[...]) }
        for chunk in held { view.feed(byteArray: chunk[...]) }
        held.removeAll()
    }

    // MARK: TerminalViewDelegate (called by SwiftTerm on the main thread)

    public nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        MainActor.assumeIsolated { onInput?(bytes) }
    }
    public nonisolated func setTerminalTitle(source: TerminalView, title: String) {
        MainActor.assumeIsolated { self.title = title; onTitle?(title) }
    }
    public nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    public nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    public nonisolated func scrolled(source: TerminalView, position: Double) {}
    public nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    public nonisolated func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {}
}

/// Measures the terminal cell size for the workspace font using a real (detached) SwiftTerm view,
/// so our grid matches SwiftTerm's own metrics exactly.
@MainActor
enum CellMetrics {
    static func measure(backingScale: CGFloat? = nil) -> CGSize {
        let probe = TerminalView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), font: Theme.font)
        probe.resize(cols: 80, rows: 24)
        let size = probe.getOptimalFrameSize()
        guard size.width > 0, size.height > 0 else { return CGSize(width: 8, height: 16) }
        return CGSize(width: size.width / 80, height: size.height / 24)
    }
}
