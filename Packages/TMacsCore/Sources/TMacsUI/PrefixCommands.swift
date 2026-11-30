import AppKit
import TMacsCore

/// tmux prefix-key support: `C-b <key>` runs the command the server has bound to that key.
extension WorkspaceController {
    /// Reads the prefix key and the `prefix` key table from the server.
    func loadPrefixBindings() async {
        // Session value first, then the global one.
        var name = (try? await client.send("show-options -v prefix"))?.first ?? ""
        if name.isEmpty { name = (try? await client.send("show-options -gv prefix"))?.first ?? "" }
        let keys = (try? await client.send("list-keys -T prefix")) ?? []
        prefixHandler.configure(prefixName: name.isEmpty ? nil : name, listKeysOutput: keys)
    }

    /// Entry point for everything typed into a pane.
    func handleInput(_ bytes: [UInt8], pane: PaneID) {
        let actions = prefixHandler.process(bytes)
        if prefixPending != prefixHandler.isWaiting { prefixPending = prefixHandler.isWaiting }
        for action in actions {
            switch action {
            case .send(let data): Task { await client.sendInput(data, to: pane) }
            case .command(let command): runBound(command)
            }
        }
    }

    /// Commands that only make sense on a real terminal client are skipped.
    private static let unsupported: Set<String> = [
        "copy-mode", "choose-tree", "choose-window", "choose-session", "choose-client", "choose-buffer",
        "display-panes", "list-keys", "customize-mode", "clock-mode", "show-messages", "list-buffers",
    ]

    func runBound(_ command: String) {
        let words = TmuxWords.split(command)
        guard let name = words.first, !Self.unsupported.contains(name) else { return }
        switch name {
        case "command-prompt": promptAndRun(command)
        case "confirm-before": confirmAndRun(command)
        default: Task { await client.fire(command) }
        }
    }

    private func expand(_ text: String) async -> String {
        guard text.contains("#") else { return text }
        let q = "display-message -p " + TmuxQuote.literal(text)
        return ((try? await client.send(q))?.first) ?? text
    }

    /// tmux 3.x prints templates as `{ command }`; returns that body and the words before it.
    private static func splitBraces(_ command: String) -> (head: String, body: String)? {
        guard let open = command.firstIndex(of: "{"), let close = command.lastIndex(of: "}"), open < close else { return nil }
        return (String(command[..<open]), String(command[command.index(after: open)..<close]).trimmingCharacters(in: .whitespaces))
    }

    private func promptAndRun(_ command: String) {
        let braces = Self.splitBraces(command)
        let words = TmuxWords.split(braces?.head ?? command)
        var initial = "", prompt = "", args = Array(words.dropFirst())
        while let f = args.first, f.hasPrefix("-") {
            args.removeFirst()
            if ["-I", "-p", "-t", "-T", "-F"].contains(f), !args.isEmpty {
                let v = args.removeFirst()
                if f == "-I" { initial = v } else if f == "-p" { prompt = v }
            }
        }
        guard let template = braces?.body ?? args.last else { return }
        Task { @MainActor in
            let initialText = await expand(initial.components(separatedBy: ",").first ?? "")
            let promptText = await expand(prompt.components(separatedBy: ",").first ?? "")
            guard let answer = Self.askText(message: promptText.isEmpty ? "tmux command" : promptText, initial: initialText) else { return }
            let safe = answer.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\"", with: "")
            let line = template.replacingOccurrences(of: "%%", with: safe).replacingOccurrences(of: "%1", with: safe)
            await client.fire(line)
        }
    }

    private func confirmAndRun(_ command: String) {
        let braces = Self.splitBraces(command)
        let words = TmuxWords.split(braces?.head ?? command)
        var prompt = "", args = Array(words.dropFirst())
        while let f = args.first, f.hasPrefix("-") {
            args.removeFirst()
            if ["-p", "-t"].contains(f), !args.isEmpty { let v = args.removeFirst(); if f == "-p" { prompt = v } }
        }
        guard let inner = braces?.body ?? args.last else { return }
        Task { @MainActor in
            let text = await expand(prompt.isEmpty ? "Run \(inner)?" : prompt)
            let alert = NSAlert()
            alert.messageText = text.replacingOccurrences(of: "(y/n)", with: "").trimmingCharacters(in: .whitespaces)
            alert.addButton(withTitle: "Yes")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn { await client.fire(inner) }
        }
    }

    @MainActor private static func askText(message: String, initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }
}
