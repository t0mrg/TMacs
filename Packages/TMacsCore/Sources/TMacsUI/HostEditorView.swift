import AppKit
import SwiftUI
import TMacsCore

/// Add / edit sheet for a connection. Hosts defined outside TMacs (not marked managed) are shown read-only.
struct HostEditorView: View {
    let model: AppModel
    let request: HostSheetRequest

    @Environment(\.dismiss) private var dismiss
    @State private var alias = ""
    @State private var hostName = ""
    @State private var user = ""
    @State private var port = ""
    @State private var identityFile = ""
    @State private var proxyJump = ""
    @State private var testState: TestState = .idle
    @State private var error: String?
    @State private var generatedKey: SSHKeyInfo?
    @State private var copied = false

    enum TestState: Equatable { case idle, running, ok(String), failed(String) }

    private var original: SSHHostEntry? { request.host }
    private var readOnly: Bool { original.map { !$0.isManaged } ?? false }
    private var isNew: Bool { original == nil }

    private var entry: SSHHostEntry {
        SSHHostEntry(alias: alias.trimmingCharacters(in: .whitespaces),
                     hostName: hostName.trimmingCharacters(in: .whitespaces).nilIfEmpty,
                     user: user.trimmingCharacters(in: .whitespaces).nilIfEmpty,
                     port: Int(port.trimmingCharacters(in: .whitespaces)),
                     identityFiles: identityFile.trimmingCharacters(in: .whitespaces).nilIfEmpty.map { [$0] } ?? [],
                     proxyJump: proxyJump.trimmingCharacters(in: .whitespaces).nilIfEmpty,
                     isManaged: true)
    }

    private var validationProblem: String? {
        if !SSHConfigDocument.isValidAlias(entry.alias) { return alias.isEmpty ? nil : "The name cannot contain spaces or special characters" }
        if !port.isEmpty, !(Int(port).map { (1...65535).contains($0) } ?? false) { return "Port must be a number between 1 and 65535" }
        return nil
    }
    private var canSave: Bool { !entry.alias.isEmpty && validationProblem == nil && !readOnly }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "New Connection" : (readOnly ? original!.alias : "Edit Connection")).font(.title3.weight(.semibold))
            if readOnly {
                Text("This host is defined in your ssh config outside TMacs, so it is shown read-only. Edit that file to change it.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Form {
                TextField("Name", text: $alias, prompt: Text("e.g. prod-web"))
                TextField("Host name", text: $hostName, prompt: Text("server.example.com or IP"))
                TextField("User", text: $user, prompt: Text("login name"))
                TextField("Port", text: $port, prompt: Text("22"))
                HStack {
                    TextField("Identity file", text: $identityFile, prompt: Text("default keys / ssh-agent"))
                    Menu("Choose") {
                        ForEach(model.keys) { k in
                            Button("\(URL(fileURLWithPath: k.path).lastPathComponent)  (\(k.type)\(k.isLoadedInAgent ? ", in agent" : ""))") { identityFile = tilde(k.path) }
                        }
                        if !model.keys.isEmpty { Divider() }
                        Button("Browse…") { browse() }
                        Button("Generate New Key…") { generate() }.disabled(readOnly || entry.alias.isEmpty)
                    }
                    .menuStyle(.borderlessButton).fixedSize().disabled(readOnly)
                }
                TextField("Jump host", text: $proxyJump, prompt: Text("optional: another connection name"))
            }
            .disabled(readOnly)
            if let k = generatedKey {
                HStack {
                    Text("Created \(URL(fileURLWithPath: k.path).lastPathComponent). Add its public key to the server's authorized_keys.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button(copied ? "Copied" : "Copy Public Key") {
                        if let pub = try? model.keyStore.publicKey(for: k) {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(pub, forType: .string); copied = true
                        }
                    }
                }
            }
            if let p = validationProblem { Text(p).font(.caption).foregroundStyle(.red) }
            if let e = error { Text(e).font(.caption).foregroundStyle(.red) }
            testRow
            HStack {
                Spacer()
                Button(readOnly ? "Close" : "Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if !readOnly { Button(isNew ? "Add" : "Save", action: save).keyboardShortcut(.defaultAction).disabled(!canSave) }
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear(perform: load)
    }

    private var testRow: some View {
        HStack(spacing: 8) {
            Button("Test Connection") { runTest() }.disabled(entry.alias.isEmpty && entry.hostName == nil || testState == .running)
            switch testState {
            case .idle: EmptyView()
            case .running: ProgressView().controlSize(.small)
            case .ok(let m): Label(m, systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
            case .failed(let m): Label(m, systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.caption).lineLimit(3)
            }
        }
    }

    private func load() {
        guard let o = original else { return }
        alias = o.alias; hostName = o.hostName ?? ""; user = o.user ?? ""
        port = o.port.map(String.init) ?? ""; identityFile = o.identityFiles.first ?? ""; proxyJump = o.proxyJump ?? ""
    }

    private func save() {
        do {
            try model.save(entry, replacing: original?.alias)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }

    private func runTest() {
        testState = .running
        let host = entry.alias.isEmpty ? (entry.hostName ?? "") : entry.alias
        let overrides = SSHProbe.overrides(for: entry)
        Task {
            let r = await model.probe.listSessions(host: host, overrides: overrides)
            switch r {
            case .sessions(let s): testState = .ok("Connected · \(s.count) tmux session\(s.count == 1 ? "" : "s")")
            case .noServer: testState = .ok("Connected · no tmux server running yet")
            case .tmuxMissing: testState = .failed("Connected, but tmux was not found on the server")
            case .connectionFailed(let m): testState = .failed(m)
            }
        }
    }

    private func browse() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/.ssh")
        panel.showsHiddenFiles = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { identityFile = tilde(url.path) }
    }

    private func generate() {
        do {
            let k = try model.generateKey(for: entry.alias)
            identityFile = tilde(k.path); generatedKey = k; copied = false; error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func tilde(_ path: String) -> String {
        path.hasPrefix(NSHomeDirectory()) ? "~" + path.dropFirst(NSHomeDirectory().count) : path
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
