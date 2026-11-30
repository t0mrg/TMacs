import SwiftUI
import TMacsCore

/// Shown after choosing a connection: lists the server's tmux sessions and opens the selected ones,
/// each in its own window. A new session can be created by name.
struct SessionPickerView: View {
    let model: AppModel
    let host: SSHHostEntry
    let onOpen: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var result: SessionListResult?
    @State private var selection = Set<String>()
    @State private var newName = ""

    private var sessions: [RemoteSession] { result?.sessions ?? [] }
    private var toOpen: [String] {
        let typed = newName.trimmingCharacters(in: .whitespaces)
        return sessions.map(\.name).filter(selection.contains) + (typed.isEmpty ? [] : [typed])
    }
    /// tmux session names may not contain `.` or `:` (tmux rewrites them to `_`).
    private var newNameProblem: String? {
        let t = newName.trimmingCharacters(in: .whitespaces)
        if t.contains(".") || t.contains(":") { return "Session names cannot contain “.” or “:”" }
        if sessions.contains(where: { $0.name == t }) { return "A session with this name exists; select it above" }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(host.alias).font(.title3.weight(.semibold))
                Text("Choose tmux sessions to open. Each opens in its own window.").font(.callout).foregroundStyle(.secondary)
            }
            content.frame(minHeight: 150)
            HStack {
                TextField("New session name", text: $newName).textFieldStyle(.roundedBorder)
                if let p = newNameProblem { Text(p).font(.caption).foregroundStyle(.red) }
            }
            HStack {
                Button("Refresh") { Task { await load() } }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(openTitle) { onOpen(toOpen); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(toOpen.isEmpty || newNameProblem != nil)
            }
        }
        .padding(20)
        .frame(width: 480)
        .task { await load() }
    }

    private var openTitle: String { toOpen.count > 1 ? "Open \(toOpen.count) Sessions" : "Open" }

    @ViewBuilder private var content: some View {
        switch result {
        case nil:
            VStack { ProgressView("Connecting…") }.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .sessions(let list):
            List(list, selection: $selection) { s in
                SessionRow(session: s).tag(s.name)
            }
            .listStyle(.bordered)
            .onDoubleClick { onOpen(toOpen); dismiss() }
        case .noServer:
            note("No tmux sessions are running on this server.", "Type a name below to start one.", systemImage: "terminal")
        case .tmuxMissing:
            note("tmux was not found on this server.", "Install tmux there, or check that it is on the PATH of non-interactive shells.", systemImage: "exclamationmark.triangle")
        case .connectionFailed(let message):
            note("Could not list sessions.", message + "\nIf this host needs a password or a passphrase prompt, those arrive in a later version; a key in ssh-agent works now. You can still try opening a session by name.", systemImage: "wifi.exclamationmark")
        }
    }

    private func note(_ title: String, _ detail: String, systemImage: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage).font(.largeTitle).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load() async {
        result = nil
        let r = await model.probe.listSessions(host: host.alias)
        result = r
        let preferred = model.meta(host.alias).defaultSession
        if selection.isEmpty {
            if let p = preferred, r.sessions.contains(where: { $0.name == p }) { selection = [p] }
            else if r.sessions.count == 1 { selection = [r.sessions[0].name] }
        }
    }
}

private struct SessionRow: View {
    let session: RemoteSession
    var body: some View {
        HStack {
            Image(systemName: session.isAttached ? "display" : "rectangle.stack").foregroundStyle(session.isAttached ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.name).font(.body.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
    private var detail: String {
        var parts = ["\(session.windows) window\(session.windows == 1 ? "" : "s")"]
        if session.isAttached { parts.append("attached ×\(session.attachedClients)") }
        if let d = session.lastActivity { parts.append("active " + d.formatted(.relative(presentation: .named))) }
        return parts.joined(separator: " · ")
    }
}

private extension View {
    /// Runs `action` on a double click without disturbing list selection.
    func onDoubleClick(_ action: @escaping () -> Void) -> some View {
        simultaneousGesture(TapGesture(count: 2).onEnded(action))
    }
}
