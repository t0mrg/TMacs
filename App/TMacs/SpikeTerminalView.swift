import SwiftTerm
import SwiftUI
import TMacsCore

/// Spike (#4): a single SwiftTerm view bound to one tmux pane via SpikeSession.
/// Weak handle used only from the main queue (see the dispatch above).
private final class ViewRef: @unchecked Sendable {
    weak var view: TerminalView?
    init(_ view: TerminalView) { self.view = view }
}

struct SpikeTerminalView: NSViewRepresentable {
    let session: SpikeSession

    func makeCoordinator() -> Coordinator { Coordinator(session: session) }

    func makeNSView(context: Context) -> TerminalView {
        let view = TerminalView(frame: .zero)
        view.terminalDelegate = context.coordinator
        context.coordinator.view = view
        let ref = ViewRef(view)
        session.onPaneBytes = { bytes in
            DispatchQueue.main.async { ref.view?.feed(byteArray: bytes[...]) }
        }
        return view
    }

    func updateNSView(_ nsView: TerminalView, context: Context) {}

    @MainActor final class Coordinator: NSObject, TerminalViewDelegate {
        let session: SpikeSession
        weak var view: TerminalView?
        init(session: SpikeSession) { self.session = session }

        nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
            session.sendInput(Array(data))
        }
        nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            session.resize(cols: newCols, rows: newRows)
        }
        nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
        nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        nonisolated func scrolled(source: TerminalView, position: Double) {}
        nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
        nonisolated func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {}
    }
}
