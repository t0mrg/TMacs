import Foundation
import Observation

/// Observable bridge between a `ControlClient` and the UI: performs the initial sync, then keeps
/// `state` current from notifications and fans pane output out to `onPaneOutput`.
@MainActor @Observable
public final class TmuxSessionModel {
    public enum Phase: Equatable, Sendable { case connecting, ready, disconnected }

    public private(set) var state = SessionState()
    public private(set) var phase: Phase = .connecting
    public private(set) var syncError: String?
    /// True once the initial sync succeeded (the connection was usable at some point).
    public private(set) var didSync = false

    @ObservationIgnored public var onPaneOutput: (@MainActor (PaneID, [UInt8]) -> Void)?
    @ObservationIgnored public let client: ControlClient

    // A `list-windows` answer describes tmux at the time it was asked. If notifications were applied
    // meanwhile, applying the answer would roll them back, so stale answers are discarded and re-asked.
    @ObservationIgnored private var appliedEvents = 0
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var refreshAgain = false

    public init(client: ControlClient) { self.client = client }

    /// Runs until the connection ends. Call once.
    public func run() async {
        let events = client.events
        await client.start()
        do {
            state = try await client.fetchSessionState()
            phase = .ready
            didSync = true
        } catch {
            syncError = "\(error)"
        }
        for await event in events {
            switch event {
            case .output(let pane, let data), .extendedOutput(let pane, _, let data):
                onPaneOutput?(pane, data)
            default:
                appliedEvents += 1
                for effect in state.apply(event) { perform(effect) }
            }
        }
        phase = .disconnected
    }

    private func perform(_ effect: SessionState.Effect) {
        switch effect {
        case .refreshWindows: refreshWindows()
        }
    }

    /// Coalesces refresh requests: at most one `list-windows` in flight, re-run if events landed meanwhile.
    /// Re-reads the window list from tmux (for changes tmux does not announce, e.g. `swap-window` order).
    public func requestRefresh() { refreshWindows() }

    private func refreshWindows() {
        guard !refreshing else { refreshAgain = true; return }
        refreshing = true
        Task { [weak self] in
            guard let self else { return }
            repeat {
                self.refreshAgain = false
                let generation = self.appliedEvents
                guard let windows = try? await self.client.fetchWindows() else { break }
                if self.appliedEvents == generation { self.state.replaceWindows(windows) } else { self.refreshAgain = true }
            } while self.refreshAgain
            self.refreshing = false
        }
    }
}
