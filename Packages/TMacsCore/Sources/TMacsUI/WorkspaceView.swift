import SwiftUI
import TMacsCore

/// A whole tmux session: tab bar for windows above the pane canvas.
public struct WorkspaceView: View {
    let controller: WorkspaceController

    public init(controller: WorkspaceController) { self.controller = controller }

    public var body: some View {
        VStack(spacing: 0) {
            TabBarView(controller: controller)
            ZStack {
                PaneCanvas(controller: controller, state: controller.state)
                overlay
            }
        }
        .background(Color(nsColor: Theme.background))
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var overlay: some View {
        switch controller.phase {
        case .connecting:
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Connecting…").font(.callout).foregroundStyle(.secondary)
            }
            .padding(24)
            .background(RoundedRectangle(cornerRadius: 12).fill(.ultraThinMaterial))
        case .disconnected:
            VStack(spacing: 6) {
                Image(systemName: "bolt.horizontal.circle").font(.system(size: 28)).foregroundStyle(.secondary)
                Text(controller.state.exitReason.map { "Session ended: \($0)" } ?? "Disconnected").font(.callout)
                Text("The tmux session keeps running on the server.").font(.caption).foregroundStyle(.secondary)
            }
            .padding(24)
            .background(RoundedRectangle(cornerRadius: 12).fill(.ultraThinMaterial))
        case .ready:
            EmptyView()
        }
    }
}
