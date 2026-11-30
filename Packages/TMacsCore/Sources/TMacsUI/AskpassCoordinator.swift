import AppKit
import TMacsCore

/// Shows ssh's password, passphrase and host-key questions as native dialogs, with optional Keychain memory.
@MainActor
public final class AskpassCoordinator {
    private let keychain: KeychainStore
    /// Accounts whose Keychain secret was handed to ssh recently; if asked again, the secret was wrong.
    private var recentlyUsed: [String: Date] = [:]

    public init(keychain: KeychainStore = KeychainStore()) { self.keychain = keychain }

    public func handle(_ request: AskpassRequest) -> AskpassResponse {
        switch request.kind {
        case .info:
            return .answer("")
        case .confirm:
            return confirm(request) ? .answer("yes") : .cancel
        case .secret:
            return secret(request)
        }
    }

    private func secret(_ request: AskpassRequest) -> AskpassResponse {
        let account = request.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if let stored = keychain.secret(for: account) {
            if let t = recentlyUsed[account], Date().timeIntervalSince(t) < 30 {
                keychain.remove(account)        // it was rejected: forget it and ask again
            } else {
                recentlyUsed[account] = Date()
                return .answer(stored)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = account.isEmpty ? "Password required" : account
        alert.informativeText = request.context.isEmpty ? "" : "Connecting to “\(request.context)”."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 28, width: 280, height: 24))
        let remember = NSButton(checkboxWithTitle: "Remember in Keychain", target: nil, action: nil)
        remember.frame = NSRect(x: 0, y: 0, width: 280, height: 22)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 56))
        box.addSubview(field); box.addSubview(remember)
        alert.accessoryView = box
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return .cancel }
        if remember.state == .on { keychain.set(field.stringValue, for: account); recentlyUsed[account] = Date() }
        return .answer(field.stringValue)
    }

    private func confirm(_ request: AskpassRequest) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let lines = request.prompt.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // Drop ssh's own "Are you sure ... (yes/no)?" line: the buttons ask that.
        let body = lines.filter { !$0.contains("(yes/no") }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let isHostKey = request.prompt.contains("authenticity of host")
        let alert = NSAlert()
        alert.alertStyle = isHostKey ? .warning : .informational
        alert.messageText = isHostKey ? "Trust this server?" : "ssh needs your confirmation"
        alert.informativeText = (body.isEmpty ? request.prompt : body)
            + (isHostKey ? "\n\nOnly continue if you recognise this fingerprint. It will be saved to known_hosts." : "")
        // The safe choice is the default button.
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: isHostKey ? "Trust and Connect" : "Continue")
        return alert.runModal() == .alertSecondButtonReturn
    }
}
