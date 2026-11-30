import AppKit
import SwiftUI
import TMacsCore
import TMacsUI

@main
struct TMacsApp: App {
    @State private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        // The home screen: saved connections. One instance.
        Window("TMacs", id: "home") {
            HomeView(model: model) { openWindow(value: $0) }
                .task { await autoConnectForDevelopment() }
        }
        .defaultSize(width: 760, height: 520)

        // One window per tmux session. Opening the same host+session again focuses the existing window.
        WindowGroup("tmux", for: WorkspaceRequest.self) { $request in
            if let request {
                WorkspaceWindow(model: model, request: request)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 720)
        .commands { WorkspaceCommands() }

        Settings { PreferencesView() }
    }

    /// Developer hook: TMACS_AUTOCONNECT=1 with TMACS_HOST / TMACS_SESSION opens a workspace straight away.
    private func autoConnectForDevelopment() async {
        let env = ProcessInfo.processInfo.environment
        guard env["TMACS_AUTOCONNECT"] != nil, let host = env["TMACS_HOST"], !host.isEmpty else { return }
        openWindow(value: WorkspaceRequest(host: host, session: env["TMACS_SESSION"] ?? "main"))
        if DebugProbe.path != nil {
            for _ in 0..<100 where DebugProbe.controller == nil { try? await Task.sleep(for: .milliseconds(100)) }
            if let c = DebugProbe.controller { await DebugProbe.run(controller: c) }
        }
    }
}

/// Hosts one tmux session: connects over ssh when the window appears and disconnects when it goes away.
struct WorkspaceWindow: View {
    let model: AppModel
    let request: WorkspaceRequest
    @State private var workspace: WorkspaceController?
    @State private var error: String?

    var body: some View {
        Group {
            if let workspace {
                WorkspaceView(controller: workspace)
                    .ignoresSafeArea()      // tab bar sits in the (hidden) title bar area, beside the traffic lights
                    .navigationTitle("\(request.session) — \(request.host)")
                    .focusedSceneValue(\.workspace, workspace)
            } else if let error {
                VStack(spacing: 10) {
                    Text("Could not connect").font(.headline)
                    Text(error).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Connecting to \(request.host)…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 520, minHeight: 340)
        .task {
            guard workspace == nil else { return }
            do {
                let c = try WorkspaceController.connect(host: request.host, session: request.session,
                                                        sshConfigPath: model.sshConfigOverride,
                                                        extraSSHOptions: model.probe.controlOptions(master: false),
                                                        environment: model.sshEnvironment(for: request.host))
                workspace = c
                DebugProbe.controller = c
            } catch { self.error = "\(error)" }
        }
        // Close the ssh connection when the window goes away or the app quits (the tmux session keeps running).
        .onDisappear { workspace?.disconnect() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in workspace?.disconnect() }
    }
}
