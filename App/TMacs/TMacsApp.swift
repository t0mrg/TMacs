import AppKit
import SwiftUI
import TMacsCore
import TMacsUI

@main
struct TMacsApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowStyle(.hiddenTitleBar)
    }
}

/// Temporary connect screen: type an ssh host alias (from ~/.ssh/config) and a tmux session name.
/// Replaced by the Home screen and session picker in E5.
struct ContentView: View {
    @State private var host = ProcessInfo.processInfo.environment["TMACS_HOST"] ?? ""
    @State private var session = ProcessInfo.processInfo.environment["TMACS_SESSION"] ?? "main"
    @State private var workspace: WorkspaceController?
    @State private var error: String?

    var body: some View {
        Group {
            if let workspace {
                WorkspaceView(controller: workspace)
                    .ignoresSafeArea()      // tab bar sits in the (hidden) title bar area, beside the traffic lights
                    .navigationTitle(workspace.state.name.isEmpty ? "TMacs" : workspace.state.name)
            } else {
                connectForm
            }
        }
        .frame(minWidth: 640, minHeight: 400)
        // Close the ssh connection when the window goes away or the app quits (the tmux session itself keeps running).
        .onDisappear { workspace?.disconnect() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in workspace?.disconnect() }
        .task {
            if ProcessInfo.processInfo.environment["TMACS_AUTOCONNECT"] != nil, !host.isEmpty { connect() }
            if DebugProbe.path != nil {
                if ProcessInfo.processInfo.environment["TMACS_DEBUG_FORM"] != nil { await DebugProbe.emulateFormConnect() }
                for _ in 0..<100 where self.workspace == nil { try? await Task.sleep(for: .milliseconds(100)) }
                if let workspace = self.workspace { await DebugProbe.run(controller: workspace) }
            }
        }
    }

    private var connectForm: some View {
        VStack(spacing: 14) {
            Text("TMacs").font(.system(size: 28, weight: .bold, design: .rounded))
            Text("Connect to a tmux session over SSH").foregroundStyle(.secondary)
            VStack(spacing: 8) {
                TextField("SSH host (alias from ~/.ssh/config)", text: $host)
                TextField("tmux session name", text: $session)
            }
            .textFieldStyle(.roundedBorder)
            .frame(width: 320)
            Button("Connect", action: connect)
                .keyboardShortcut(.defaultAction)
                .disabled(host.isEmpty || session.isEmpty)
            Text("For now the host must already be in known_hosts and log in without a prompt (key via ssh-agent or Keychain). Password and host-key prompts arrive in a later release.")
                .font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center).frame(width: 340)
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func connect() {
        do {
            // TMACS_SSH_CONFIG lets a developer point at a different ssh config (e.g. the test sshd).
            workspace = try WorkspaceController.connect(host: host, session: session,
                                                        sshConfigPath: ProcessInfo.processInfo.environment["TMACS_SSH_CONFIG"])
            error = nil
        } catch { self.error = "\(error)" }
    }
}
