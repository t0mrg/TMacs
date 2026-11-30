import SwiftUI
import TMacsCore

@main
struct TMacsApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

/// Spike UI (#4): type an ssh host alias (from ~/.ssh/config), connect, get one tmux pane.
/// Replaced by the Home screen in E5.
struct ContentView: View {
    @State private var host = ProcessInfo.processInfo.environment["TMACS_SPIKE_HOST"] ?? ""
    @State private var session: SpikeSession?
    @State private var status = "Not connected"

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("ssh host alias", text: $host).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                Button(session == nil ? "Connect" : "Disconnect") { toggle() }
                    .disabled(host.isEmpty && session == nil)
                Spacer()
                Text(status).foregroundStyle(.secondary).font(.caption)
            }
            .padding(8)
            Divider()
            if let session {
                SpikeTerminalView(session: session)
            } else {
                Text("TMacs spike: enter a host and connect").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 640, minHeight: 400)
        .task {
            if ProcessInfo.processInfo.environment["TMACS_SPIKE_AUTOCONNECT"] != nil, !host.isEmpty { toggle() }
        }
    }

    private func toggle() {
        if let s = session { s.disconnect(); session = nil; status = "Disconnected"; return }
        let s = SpikeSession()
        s.onExit = { code in DispatchQueue.main.async { status = "ssh exited (\(code))"; session = nil } }
        s.onReady = { pane in DispatchQueue.main.async { status = "Connected, pane \(pane)" } }
        do {
            // TMACS_SPIKE_SSH_CONFIG lets the spike target the test sshd without touching ~/.ssh.
            try s.connect(host: host, sshConfig: ProcessInfo.processInfo.environment["TMACS_SPIKE_SSH_CONFIG"])
            session = s; status = "Connecting…"
        } catch { status = "Failed: \(error)" }
    }
}
