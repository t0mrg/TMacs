import Foundation

/// Builds the `ssh … tmux -CC …` invocation. System ssh handles config, keys, agent and ProxyJump.
public struct SSHCommand: Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
        /// Attach to an existing session; fail if it does not exist.
        case attach(session: String)
        /// Attach, creating the session if needed.
        case attachOrCreate(session: String)
    }

    public enum BuildError: Error, Equatable { case invalidHost, emptySession }

    public var host: String
    public var sshConfigPath: String?
    public var tmuxPath: String
    public var mode: Mode
    public var extraSSHOptions: [String]

    public init(host: String, sshConfigPath: String? = nil, tmuxPath: String = "tmux",
                mode: Mode, extraSSHOptions: [String] = []) {
        self.host = host; self.sshConfigPath = sshConfigPath; self.tmuxPath = tmuxPath
        self.mode = mode; self.extraSSHOptions = extraSSHOptions
    }

    public static let executable = "/usr/bin/ssh"

    public func arguments() throws -> [String] {
        // A host starting with '-' would be parsed as an ssh option.
        guard !host.isEmpty, !host.hasPrefix("-"), !host.contains(where: \.isWhitespace) else { throw BuildError.invalidHost }
        var args = ["-tt", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3"]
        if let sshConfigPath { args += ["-F", sshConfigPath] }
        args += extraSSHOptions
        args += ["--", host]
        args.append(try remoteCommand())
        return args
    }

    /// The command ssh hands to the remote shell, so every dynamic part is shell-quoted.
    func remoteCommand() throws -> String {
        let tmux = Self.shellQuote(tmuxPath)
        switch mode {
        case .attach(let s):
            guard !s.isEmpty else { throw BuildError.emptySession }
            // '=' prefix: exact name match rather than tmux's prefix matching.
            return "\(tmux) -CC attach-session -t \(Self.shellQuote("=" + s))"
        case .attachOrCreate(let s):
            guard !s.isEmpty else { throw BuildError.emptySession }
            return "\(tmux) -CC new-session -A -s \(Self.shellQuote(s))"
        }
    }

    /// POSIX single-quote quoting.
    public static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
