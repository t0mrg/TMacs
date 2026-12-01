import Foundation

public struct SSHKeyInfo: Equatable, Sendable, Identifiable {
    public var path: String            // private key path
    public var type: String            // ED25519, RSA, ...
    public var bits: Int
    public var fingerprint: String     // SHA256:...
    public var comment: String
    public var hasPublicFile: Bool
    public var isLoadedInAgent: Bool
    public var id: String { path }
    public var publicPath: String { path + ".pub" }
}

public enum SSHKeyError: Error, LocalizedError {
    case toolFailed(String)
    case exists(String)
    public var errorDescription: String? {
        switch self {
        case .toolFailed(let m): m
        case .exists(let p): "A key already exists at \(p)."
        }
    }
}

/// Lists, generates and exports keys in `~/.ssh` using the system `ssh-keygen` / `ssh-add`.
public struct SSHKeys: Sendable {
    public let directory: String
    /// Extra environment, e.g. `SSH_AUTH_SOCK` for tests.
    public var environment: [String: String]

    public init(directory: String = NSHomeDirectory() + "/.ssh", environment: [String: String] = [:]) {
        self.directory = directory; self.environment = environment
    }

    static func run(_ exe: String, _ args: [String], environment: [String: String] = [:]) -> (status: Int32, out: String, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let o = Pipe(), e = Pipe()
        p.standardOutput = o; p.standardError = e; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "", "\(error)") }
        // Drain before waiting so large output cannot fill the pipe and stall the child.
        let outData = o.fileHandleForReading.readDataToEndOfFile()
        let errData = e.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: outData, as: UTF8.self), String(decoding: errData, as: UTF8.self))
    }

    /// Like `run`, but stdout is returned as raw bytes (file contents).
    static func runData(_ exe: String, _ args: [String], environment: [String: String] = [:], input: Data? = nil) -> (status: Int32, out: Data, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let o = Pipe(), e = Pipe(), i = Pipe()
        p.standardOutput = o; p.standardError = e
        p.standardInput = input == nil ? FileHandle.nullDevice : i
        do { try p.run() } catch { return (-1, Data(), "\(error)") }
        if let input {
            // Written on its own thread: a big payload must not block while the child fills its output pipe.
            Thread.detachNewThread {
                try? i.fileHandleForWriting.write(contentsOf: input)
                try? i.fileHandleForWriting.close()
            }
        }
        // stderr is drained on its own thread so neither pipe can fill up and stall the child.
        nonisolated(unsafe) var errData = Data()
        let errDone = DispatchSemaphore(value: 0)
        Thread.detachNewThread { errData = e.fileHandleForReading.readDataToEndOfFile(); errDone.signal() }
        let outData = o.fileHandleForReading.readDataToEndOfFile()
        errDone.wait()
        p.waitUntilExit()
        return (p.terminationStatus, outData, String(decoding: errData, as: UTF8.self))
    }

    static func runDataAsync(_ exe: String, _ args: [String], environment: [String: String] = [:], input: Data? = nil) async -> (status: Int32, out: Data, err: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: runData(exe, args, environment: environment, input: input)) }
        }
    }

    /// `run` for async code: the blocking wait happens on a dispatch thread, never on a Swift-concurrency pool thread
    /// (blocked pool threads can starve work the child process itself depends on, e.g. the askpass server).
    public static func runAsync(_ exe: String, _ args: [String], environment: [String: String] = [:]) async -> (status: Int32, out: String, err: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: run(exe, args, environment: environment)) }
        }
    }

    /// Fingerprints of keys currently loaded in ssh-agent (empty if there is no agent).
    public func agentFingerprints() -> Set<String> {
        let r = Self.run("/usr/bin/ssh-add", ["-l"], environment: environment)
        guard r.status == 0 else { return [] }
        return Set(r.out.split(separator: "\n").compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) })
    }

    /// Parses `ssh-keygen -l` output: `256 SHA256:abc comment text (ED25519)`.
    static func parseFingerprintLine(_ line: String) -> (bits: Int, fingerprint: String, comment: String, type: String)? {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 3, let bits = Int(parts[0]), let last = parts.last, last.hasPrefix("("), last.hasSuffix(")") else { return nil }
        let type = String(last.dropFirst().dropLast())
        return (bits, parts[1], parts[2..<(parts.count - 1)].joined(separator: " "), type)
    }

    /// Private keys found in the directory. A file counts if `ssh-keygen -l` can read it as a key and it is not a `.pub`.
    public func list() -> [SSHKeyInfo] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory) else { return [] }
        let skip: Set<String> = ["config", "known_hosts", "known_hosts.old", "authorized_keys", "environment"]
        let agent = agentFingerprints()
        var keys: [SSHKeyInfo] = []
        for name in names.sorted() where !name.hasSuffix(".pub") && !name.hasPrefix(".") && !skip.contains(name) && !name.hasSuffix(".tmacs-backup") {
            let path = directory + "/" + name
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { continue }
            // Only look at files that start like a private key (cheap check before spawning ssh-keygen).
            guard let head = try? FileHandle(forReadingAtPath: path)?.read(upToCount: 40), String(decoding: head, as: UTF8.self).hasPrefix("-----BEGIN") else { continue }
            let hasPub = fm.fileExists(atPath: path + ".pub")
            // Prefer the public file: reading a private key's fingerprint may prompt for a passphrase.
            let source = hasPub ? path + ".pub" : path
            let r = Self.run("/usr/bin/ssh-keygen", ["-l", "-f", source])
            guard r.status == 0, let line = r.out.split(separator: "\n").first, let info = Self.parseFingerprintLine(String(line)) else { continue }
            keys.append(SSHKeyInfo(path: path, type: info.type, bits: info.bits, fingerprint: info.fingerprint, comment: info.comment,
                                   hasPublicFile: hasPub, isLoadedInAgent: agent.contains(info.fingerprint)))
        }
        return keys
    }

    /// Generates a new key pair. `type` is an ssh-keygen type such as `ed25519` or `rsa`.
    @discardableResult
    public func generate(name: String, type: String = "ed25519", comment: String, passphrase: String = "") throws -> SSHKeyInfo {
        guard !name.isEmpty, !name.contains("/"), !name.hasPrefix(".") else { throw SSHKeyError.toolFailed("Invalid key name") }
        let path = directory + "/" + name
        guard !FileManager.default.fileExists(atPath: path) else { throw SSHKeyError.exists(path) }
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var args = ["-q", "-t", type, "-f", path, "-C", comment, "-N", passphrase]
        if type == "rsa" { args += ["-b", "4096"] }
        let r = Self.run("/usr/bin/ssh-keygen", args)
        guard r.status == 0 else { throw SSHKeyError.toolFailed(r.err.isEmpty ? "ssh-keygen failed" : r.err) }
        guard let key = list().first(where: { $0.path == path }) else { throw SSHKeyError.toolFailed("Key was created but could not be read back") }
        return key
    }

    /// Contents of the `.pub` file, ready to paste into `authorized_keys`.
    public func publicKey(for key: SSHKeyInfo) throws -> String {
        try String(contentsOfFile: key.publicPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
