import Foundation

/// A tmux session on a remote server, as shown in the session picker.
public struct RemoteSession: Equatable, Sendable, Identifiable {
    public var name: String
    public var windows: Int
    public var attachedClients: Int
    public var lastActivity: Date?
    public var created: Date?
    public var id: String { name }
    public var isAttached: Bool { attachedClients > 0 }
}

public enum SessionListResult: Equatable, Sendable {
    case sessions([RemoteSession])
    /// tmux is installed but no server is running: there are simply no sessions yet.
    case noServer
    case tmuxMissing
    /// ssh itself failed (unreachable, auth needs a prompt, host key unknown...). Carries ssh's message.
    case connectionFailed(String)

    public var sessions: [RemoteSession] { if case .sessions(let s) = self { s } else { [] } }
    /// True when we reached the machine (so connecting and creating a session can work).
    public var isReachable: Bool {
        switch self { case .sessions, .noServer, .tmuxMissing: true; case .connectionFailed: false }
    }
}

/// Runs short, non-interactive ssh commands (never prompts) over a shared ControlMaster connection.
public struct SSHProbe: Sendable {
    public var sshConfigPath: String?
    public var tmuxPath: String
    /// Directory for ControlMaster sockets. Kept short: unix socket paths are limited to about 104 bytes.
    public var controlDirectory: String
    public var connectTimeout: Int
    /// When true ssh may ask for passwords, passphrases and host-key decisions (through `environment`'s askpass);
    /// otherwise it runs in BatchMode and fails instead of asking.
    public var interactive: Bool
    /// Extra environment for ssh, normally from `AskpassServer.environment(context:)`.
    public var environment: [String: String]

    public init(sshConfigPath: String? = nil, tmuxPath: String = "tmux",
                controlDirectory: String = NSHomeDirectory() + "/.tmacs/cm", connectTimeout: Int = 10,
                interactive: Bool = false, environment: [String: String] = [:]) {
        self.interactive = interactive; self.environment = environment
        self.sshConfigPath = sshConfigPath; self.tmuxPath = tmuxPath
        self.controlDirectory = controlDirectory; self.connectTimeout = connectTimeout
    }

    static let format = "#{session_windows}|#{session_attached}|#{session_activity}|#{session_created}|#{session_name}"

    /// ssh options that share one authenticated connection between probes (and, read-only, the interactive attach).
    public func controlOptions(master: Bool) -> [String] {
        ["-o", "ControlMaster=\(master ? "auto" : "no")", "-o", "ControlPath=\(controlDirectory)/%C"]
            + (master ? ["-o", "ControlPersist=120"] : [])
    }

    func arguments(host: String, overrides: [String], remote: String) -> [String] {
        var args = ["-o", "ConnectTimeout=\(connectTimeout)"]
        if !interactive { args += ["-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes"] }
        if let sshConfigPath { args += ["-F", sshConfigPath] }
        args += controlOptions(master: true) + overrides
        args += ["--", host, remote]
        return args
    }

    private func prepareControlDirectory() {
        try? FileManager.default.createDirectory(atPath: controlDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// `ssh -o HostName=… -o User=…` overrides for a host that is not (yet) saved in the config.
    public static func overrides(for entry: SSHHostEntry) -> [String] {
        var o: [String] = []
        if let h = entry.hostName, !h.isEmpty { o += ["-o", "HostName=\(h)"] }
        if let u = entry.user, !u.isEmpty { o += ["-o", "User=\(u)"] }
        if let p = entry.port { o += ["-o", "Port=\(p)"] }
        for f in entry.identityFiles where !f.isEmpty { o += ["-o", "IdentityFile=\(f)"] }
        if let j = entry.proxyJump, !j.isEmpty { o += ["-o", "ProxyJump=\(j)"] }
        return o
    }

    public func listSessions(host: String, overrides: [String] = []) async -> SessionListResult {
        guard !host.isEmpty, !host.hasPrefix("-"), !host.contains(where: \.isWhitespace) else { return .connectionFailed("Invalid host name") }
        prepareControlDirectory()
        let remote = "\(SSHCommand.shellQuote(tmuxPath)) list-sessions -F \(SSHCommand.shellQuote(Self.format))"
        let args = arguments(host: host, overrides: overrides, remote: remote)
        let env = environment.merging(environment.isEmpty ? [:] : ["TMACS_ASKPASS_CONTEXT": host]) { _, new in new }
        let result = await Task.detached { SSHKeys.run(SSHCommand.executable, args, environment: env) }.value
        return Self.interpret(status: result.status, stdout: result.out, stderr: result.err)
    }

    static func interpret(status: Int32, stdout: String, stderr: String) -> SessionListResult {
        if status == 0 { return .sessions(parse(stdout)) }
        let err = stderr.lowercased()
        if status == 255 { return .connectionFailed(cleaned(stderr)) }
        if err.contains("no server running") || err.contains("error connecting to") || err.contains("no sessions") { return .noServer }
        if err.contains("not found") || status == 127 { return .tmuxMissing }
        return .connectionFailed(cleaned(stderr))
    }

    private static func cleaned(_ s: String) -> String {
        let lines = s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("Warning: Permanently added") }
        return lines.last ?? "Could not connect"
    }

    static func parse(_ output: String) -> [RemoteSession] {
        output.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "|", maxSplits: 4, omittingEmptySubsequences: false)
            guard f.count == 5, let windows = Int(f[0]), let attached = Int(f[1]) else { return nil }
            func date(_ s: Substring) -> Date? { TimeInterval(s).map { Date(timeIntervalSince1970: $0) } }
            return RemoteSession(name: String(f[4]), windows: windows, attachedClients: attached, lastActivity: date(f[2]), created: date(f[3]))
        }
    }
}
