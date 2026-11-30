import Foundation
import Darwin

/// What ssh asked for through SSH_ASKPASS.
public struct AskpassRequest: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// A password or key passphrase (answer is typed text, not echoed).
        case secret
        /// A yes/no question, e.g. an unknown host key.
        case confirm
        /// A message with no answer.
        case info
    }
    public var kind: Kind
    public var prompt: String
    /// The connection the prompt belongs to (host alias), for dialog wording and Keychain bookkeeping.
    public var context: String
}

public enum AskpassResponse: Equatable, Sendable {
    case answer(String)
    case cancel
}

/// Lets system `ssh` ask the user for passwords, passphrases and host-key decisions through the app.
///
/// ssh is started with `SSH_ASKPASS=<script>` and `SSH_ASKPASS_REQUIRE=force`; the script forwards each prompt over a
/// Unix socket to this server, which hands it to `handler` (a native dialog in the app) and returns the answer.
public final class AskpassServer: @unchecked Sendable {
    public typealias Handler = @Sendable (AskpassRequest) async -> AskpassResponse

    public let socketPath: String
    public let scriptPath: String
    private let handler: Handler
    private var listenFD: Int32 = -1
    private let lock = NSLock()
    private var running = false

    /// `directory` must be short: unix socket paths are limited to about 104 bytes.
    public init(directory: String = NSHomeDirectory() + "/.tmacs", handler: @escaping Handler) {
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        socketPath = directory + "/ap-\(getpid())-\(id).sock"
        scriptPath = directory + "/askpass"
        self.handler = handler
    }

    deinit { stop() }

    /// Environment to give an ssh process so it uses this server.
    public func environment(context: String) -> [String: String] {
        ["SSH_ASKPASS": scriptPath, "SSH_ASKPASS_REQUIRE": "force",
         "TMACS_ASKPASS_SOCKET": socketPath, "TMACS_ASKPASS_CONTEXT": context]
    }

    public func start() throws {
        let dir = (socketPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Self.installScript(at: scriptPath)
        Self.removeStaleSockets(in: dir)
        unlink(socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
        }
        let bound = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 8) == 0 else { let e = errno; close(fd); throw POSIXError(POSIXErrorCode(rawValue: e) ?? .EIO) }
        chmod(socketPath, 0o600)
        lock.withLock { listenFD = fd; running = true }

        Thread.detachNewThread { [weak self] in self?.acceptLoop(fd) }
    }

    public func stop() {
        let fd: Int32 = lock.withLock { running = false; let f = listenFD; listenFD = -1; return f }
        guard fd >= 0 else { return }
        shutdown(fd, SHUT_RDWR)
        close(fd)
        unlink(socketPath)
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { if lock.withLock({ running }) && errno == EINTR { continue }; return }
            Thread.detachNewThread { [weak self] in self?.serve(client) }
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        // Only the same user can connect (socket is 0600 in a 0700 directory); still verify.
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            data.append(contentsOf: buf[0..<n])
            if data.count > 64 * 1024 { return }
        }
        guard let request = Self.parseRequest(String(decoding: data, as: UTF8.self)) else { write(fd, "CANCEL\n"); return }

        let semaphore = DispatchSemaphore(value: 0)
        let box = ResponseBox()
        let handler = self.handler
        Task.detached { box.value = await handler(request); semaphore.signal() }
        semaphore.wait()   // this is a dedicated thread, not the cooperative pool

        switch box.value {
        case .answer(let text): write(fd, "OK\n" + Data(text.utf8).base64EncodedString() + "\n")
        case .cancel: write(fd, "CANCEL\n")
        }
    }

    private final class ResponseBox: @unchecked Sendable { var value: AskpassResponse = .cancel }

    private func write(_ fd: Int32, _ text: String) {
        let bytes = Array(text.utf8)
        var off = 0
        while off < bytes.count {
            let n = bytes[off...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if n <= 0 { break }
            off += n
        }
    }

    /// Deletes sockets left behind by app instances that no longer run (the name carries the owner's pid).
    static func removeStaleSockets(in dir: String) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where name.hasPrefix("ap-") && name.hasSuffix(".sock") {
            let parts = name.dropFirst(3).split(separator: "-")
            // Old-format names (no pid) are always stale.
            if parts.count >= 2, let pid = Int32(parts[0]), kill(pid, 0) == 0 || errno == EPERM { continue }
            unlink(dir + "/" + name)
        }
    }

    /// Request wire format: three lines (mode, base64 context, base64 prompt).
    static func parseRequest(_ text: String) -> AskpassRequest? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 3,
              let ctx = Data(base64Encoded: lines[1]).map({ String(decoding: $0, as: UTF8.self) }),
              let prompt = Data(base64Encoded: lines[2]).map({ String(decoding: $0, as: UTF8.self) }) else { return nil }
        let kind: AskpassRequest.Kind
        switch lines[0] {
        case "confirm": kind = .confirm
        case "none": kind = .info
        default: kind = prompt.contains("(yes/no") ? .confirm : .secret
        }
        return AskpassRequest(kind: kind, prompt: prompt, context: ctx)
    }

    static let script = """
    #!/usr/bin/perl
    # TMacs SSH_ASKPASS helper: forwards ssh's prompt to the TMacs app over a unix socket.
    use strict;
    use IO::Socket::UNIX;
    use MIME::Base64;
    my $path = $ENV{TMACS_ASKPASS_SOCKET} or exit 1;
    my $prompt = defined $ARGV[0] ? $ARGV[0] : "";
    my $mode = $ENV{SSH_ASKPASS_PROMPT} || "secret";
    my $ctx = $ENV{TMACS_ASKPASS_CONTEXT} || "";
    my $s = IO::Socket::UNIX->new(Peer => $path) or exit 1;
    print $s join("\\n", $mode, encode_base64($ctx, ""), encode_base64($prompt, "")), "\\n";
    $s->shutdown(1);
    my @lines = <$s>;
    my $status = shift @lines;
    exit 1 unless defined $status && $status =~ /^OK/;
    my $answer = @lines ? decode_base64($lines[0]) : "";
    print $answer, "\\n";
    exit 0;

    """

    static func installScript(at path: String) throws {
        let existing = try? String(contentsOfFile: path, encoding: .utf8)
        if existing != script { try script.write(toFile: path, atomically: true, encoding: .utf8) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    }
}
