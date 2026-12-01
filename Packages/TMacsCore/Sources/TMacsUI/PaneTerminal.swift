import AppKit
import Observation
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
        applyAppearance()
        observeAppearance()
    }

    /// Applies theme, font, cursor, scrollback and key handling from preferences.
    func applyAppearance() {
        let p = Preferences.shared
        let t = p.theme
        view.font = Theme.font
        view.nativeBackgroundColor = Theme.background
        view.nativeForegroundColor = t.foregroundColor
        view.installColors(t.ansi.map { SwiftTerm.Color(red8: UInt16(($0 >> 16) & 0xff), green8: UInt16(($0 >> 8) & 0xff), blue8: UInt16($0 & 0xff)) })
        view.minimumContrastRatio = CGFloat(p.textContrast)
        view.selectedTextBackgroundColor = t.selectionColor
        view.selectedTextForegroundColor = t.foregroundColor
        view.caretColor = t.foregroundColor
        switch p.bell {
        case .off: view.bellStyle = .none
        case .sound: view.bellStyle = .sound
        case .visual: view.bellStyle = .visual
        case .both: view.bellStyle = .soundAndVisual
        }
        view.optionAsMetaKey = p.optionAsMeta
        view.changeScrollback(p.scrollbackLines)
        switch (p.cursorShape, p.cursorBlink) {
        case (.block, true): view.setCursorStyle(.blinkBlock)
        case (.block, false): view.setCursorStyle(.steadyBlock)
        case (.underline, true): view.setCursorStyle(.blinkUnderline)
        case (.underline, false): view.setCursorStyle(.steadyUnderline)
        case (.bar, true): view.setCursorStyle(.blinkBar)
        case (.bar, false): view.setCursorStyle(.steadyBar)
        }
    }

    private func observeAppearance() {
        withObservationTracking {
            let p = Preferences.shared
            _ = (p.themeName, p.fontName, p.fontSize, p.cursorShape, p.cursorBlink, p.scrollbackLines, p.optionAsMeta, p.windowOpacity, p.textContrast, p.bell)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.applyAppearance()
                self.observeAppearance()
            }
        }
    }

    // Output is fed to the emulator in slices, one per main-queue turn, so a flood (`yes`, `cat bigfile`) cannot
    // freeze the UI. If the backlog grows large, the controller asks tmux to pause this pane until it drains.
    static let sliceBytes = 64 * 1024
    var highWater = 1 << 20
    var lowWater = 128 << 10
    private var queue: [[UInt8]] = []
    private var queuedBytes = 0
    private var draining = false
    private var pausedAtServer = false
    /// Called with true when tmux should stop sending this pane's output, false when it may resume.
    var onBackpressure: ((Bool) -> Void)?
    var backlog: Int { queuedBytes }

    /// The text currently selected in the terminal, if any.
    var selectedText: String? { view.getSelection() }

    /// Live output from tmux.
    func receive(_ bytes: [UInt8]) {
        if restoring { held.append(bytes) } else { enqueue(bytes) }
    }

    private func enqueue(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        queue.append(bytes)
        queuedBytes += bytes.count
        if queuedBytes > highWater, !pausedAtServer { pausedAtServer = true; onBackpressure?(true) }
        scheduleDrain()
    }

    private func scheduleDrain() {
        guard !draining else { return }
        draining = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.drainSlice() } }
    }

    private func drainSlice() {
        draining = false
        var budget = Self.sliceBytes
        while budget > 0, !queue.isEmpty {
            var chunk = queue.removeFirst()
            if chunk.count > budget {
                queue.insert(Array(chunk[budget...]), at: 0)
                chunk = Array(chunk[..<budget])
            }
            budget -= chunk.count
            queuedBytes -= chunk.count
            view.feed(byteArray: chunk[...])
        }
        if pausedAtServer, queuedBytes < lowWater { pausedAtServer = false; onBackpressure?(false) }
        if !queue.isEmpty { scheduleDrain() }
    }

    /// Paints the captured screen, then replays anything that arrived meanwhile.
    func finishRestore(with capture: PaneCapture?) {
        guard restoring else { return }
        restoring = false
        if let capture { view.feed(byteArray: capture.terminalBytes[...]) }
        for chunk in held { enqueue(chunk) }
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
