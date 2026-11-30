import Foundation

/// A human-readable explanation of why an ssh + tmux connection could not be made or ended.
public struct ConnectionFailure: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case hostKeyChanged, permissionDenied, unreachable, tmuxMissing, sessionMissing, cancelled, other
    }
    public var kind: Kind
    public var title: String
    public var detail: String
    public var hint: String?
    /// True when trying again can help without the user changing anything (network blips).
    public var isTransient: Bool { kind == .unreachable }

    public init(kind: Kind, title: String, detail: String, hint: String?) {
        self.kind = kind; self.title = title; self.detail = detail; self.hint = hint
    }

    /// Interprets what ssh (and the remote shell) printed before the control connection started.
    public static func classify(output: String, exitCode: Int32?) -> ConnectionFailure {
        let text = Self.clean(output)
        let lower = text.lowercased()
        let last = text.split(separator: "\n").last.map(String.init) ?? ""

        if lower.contains("remote host identification has changed") || lower.contains("host key verification failed") && lower.contains("offending") {
            return ConnectionFailure(kind: .hostKeyChanged, title: "The server's host key has changed",
                                     detail: "ssh refused to connect because the host key does not match the one saved in known_hosts. This can mean the server was reinstalled, or that someone is intercepting the connection.",
                                     hint: "If you expect the change, remove the old key with: ssh-keygen -R <host>")
        }
        if lower.contains("host key verification failed") {
            return ConnectionFailure(kind: .cancelled, title: "Host key not trusted", detail: "The connection was cancelled because the server's host key was not accepted.", hint: nil)
        }
        if lower.contains("permission denied") {
            return ConnectionFailure(kind: .permissionDenied, title: "Authentication failed", detail: last,
                                     hint: "Check the user name, the identity file, and that your public key is in the server's authorized_keys.")
        }
        if lower.contains("connection refused") || lower.contains("timed out") || lower.contains("no route to host")
            || lower.contains("network is unreachable") || lower.contains("could not resolve hostname")
            || lower.contains("connection closed by") || lower.contains("connection reset") || lower.contains("broken pipe") {
            let dns = lower.contains("could not resolve")
            return ConnectionFailure(kind: .unreachable, title: dns ? "Host not found" : "Cannot reach the server", detail: last,
                                     hint: dns ? "Check the host name." : "Check your network and that the server is up and accepting ssh connections.")
        }
        if lower.contains("command not found") || lower.contains("tmux: not found") || exitCode == 127 {
            return ConnectionFailure(kind: .tmuxMissing, title: "tmux is not installed on the server", detail: last,
                                     hint: "Install tmux on the server, or make sure it is on the PATH of non-interactive shells.")
        }
        if lower.contains("can't find session") || lower.contains("no sessions") {
            return ConnectionFailure(kind: .sessionMissing, title: "The tmux session no longer exists", detail: last, hint: nil)
        }
        if lower.contains("user cancelled") || lower.contains("cancelled") {
            return ConnectionFailure(kind: .cancelled, title: "Connection cancelled", detail: last, hint: nil)
        }
        return ConnectionFailure(kind: .other, title: "The connection ended",
                                 detail: last.isEmpty ? "ssh exited" + (exitCode.map { " with status \($0)" } ?? "") + " without starting tmux." : last, hint: nil)
    }

    /// Removes terminal escape sequences and control characters from raw pty output.
    static func clean(_ raw: String) -> String {
        var out = ""
        var it = raw.makeIterator()
        while let ch = it.next() {
            if ch == "\u{1B}" {
                // Skip CSI / DCS style sequences up to their final byte.
                guard let next = it.next() else { break }
                if next == "[" { while let c = it.next(), !(c.asciiValue.map { (0x40...0x7e).contains($0) } ?? false) {} }
                else if next == "P" { while let c = it.next(), c != "\\" {} }
                continue
            }
            if ch == "\r" { continue }
            if ch.isNewline || !(ch.unicodeScalars.first.map { $0.value < 0x20 } ?? false) { out.append(ch) }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
