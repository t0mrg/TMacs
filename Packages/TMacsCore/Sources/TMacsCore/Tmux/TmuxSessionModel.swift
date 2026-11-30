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

    @ObservationIgnored public var onPaneOutput: (@MainActor (PaneID, [UInt8]) -> Void)?
    @ObservationIgnored public let client: ControlClient

    public init(client: ControlClient) { self.client = client }

    /// Runs until the connection ends. Call once.
    public func run() async {
        let events = client.events
        await client.start()
        do {
            state = try await client.fetchSessionState()
            phase = .ready
        } catch {
            syncError = "\(error)"
        }
        for await event in events {
            switch event {
            case .output(let pane, let data), .extendedOutput(let pane, _, let data):
                onPaneOutput?(pane, data)
            default:
                for effect in state.apply(event) { perform(effect) }
            }
        }
        phase = .disconnected
    }

    private func perform(_ effect: SessionState.Effect) {
        switch effect {
        case .refreshWindows:
            Task { [weak self] in
                guard let self, let windows = try? await self.client.fetchWindows() else { return }
                self.state.replaceWindows(windows)
            }
        }
    }
}
