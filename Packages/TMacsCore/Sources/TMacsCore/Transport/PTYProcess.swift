import Darwin
import Foundation

/// How a child process ended.
public enum PTYExitStatus: Equatable, Sendable {
    case exited(Int32)
    case signaled(Int32)

    init(waitStatus s: Int32) {
        if (s & 0x7f) == 0 { self = .exited((s >> 8) & 0xff) } else { self = .signaled(s & 0x7f) }
    }
}

/// Spawns a child process attached to a new pseudo-terminal (as its controlling tty).
/// Uses posix_spawn (fork is unavailable in Swift). Thread-safe; callbacks run on an internal serial queue.
public final class PTYProcess: @unchecked Sendable {
    public enum PTYError: Error, Equatable { case openFailed(String), spawnFailed(Int32), alreadyStarted }

    private let queue = DispatchQueue(label: "tmacs.pty")
    private var masterFD: Int32 = -1
    private var pid: pid_t = 0
    private var started = false
    private var readSource: DispatchSourceRead?
    private var procSource: DispatchSourceProcess?

    /// Set before `start`. Called on the internal queue with bytes read from the pty.
    public var onData: (@Sendable ([UInt8]) -> Void)?
    /// Set before `start`. Called once, after all output has been delivered.
    public var onExit: (@Sendable (PTYExitStatus) -> Void)?

    public init() {}

    public func start(executable: String, arguments: [String],
                      environment: [String: String]? = nil,
                      cols: Int = 80, rows: Int = 24) throws {
        guard !started else { throw PTYError.alreadyStarted }
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0 else { throw PTYError.openFailed("posix_openpt") }
        guard grantpt(master) == 0, unlockpt(master) == 0, let slaveC = ptsname(master) else {
            close(master); throw PTYError.openFailed("grantpt/unlockpt/ptsname")
        }
        let slavePath = String(cString: slaveC)
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)

        var fa: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fa)
        defer { posix_spawn_file_actions_destroy(&fa) }
        // Opening the slave in a new session (SETSID) makes it the child's controlling terminal.
        posix_spawn_file_actions_addopen(&fa, 0, slavePath, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&fa, 0, 1)
        posix_spawn_file_actions_adddup2(&fa, 0, 2)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Reset signal dispositions and mask: a parent that ignores SIGHUP/SIGPIPE etc. must not leak that to ssh.
        var allSignals = sigset_t(); sigfillset(&allSignals)
        var noSignals = sigset_t(); sigemptyset(&noSignals)
        posix_spawnattr_setsigdefault(&attr, &allSignals)
        posix_spawnattr_setsigmask(&attr, &noSignals)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT
                                             | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))

        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        environment?.forEach { env[$0.key] = $0.value }
        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }

        var child: pid_t = 0
        let rc = posix_spawn(&child, executable, &fa, &attr, argv, envp)
        guard rc == 0 else { close(master); throw PTYError.spawnFailed(rc) }

        // Set the size only now: macOS resets the winsize when the slave is first opened (in the child).
        var ws = winsize(ws_row: UInt16(rows), ws_col: UInt16(cols), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(master, TIOCSWINSZ, &ws)

        started = true
        masterFD = master
        pid = child

        let rs = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        rs.setEventHandler { [weak self] in self?.drain() }
        rs.resume()
        readSource = rs

        let ps = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: queue)
        ps.setEventHandler { [weak self] in
            guard let self else { return }
            var status: Int32 = 0
            waitpid(self.pid, &status, 0)
            self.drain()
            self.onExit?(PTYExitStatus(waitStatus: status))
            self.cleanup()
        }
        ps.resume()
        procSource = ps
    }

    /// Reads everything currently available (descriptor is non-blocking).
    private func drain() {
        guard masterFD >= 0 else { return }
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(masterFD, &buf, buf.count)
            if n > 0 { onData?(Array(buf[0..<n])) } else { break }
        }
    }

    public func write(_ bytes: [UInt8]) {
        queue.async { [self] in
            guard masterFD >= 0 else { return }
            var offset = 0
            while offset < bytes.count {
                let n = bytes[offset...].withUnsafeBytes { Darwin.write(masterFD, $0.baseAddress, $0.count) }
                if n >= 0 { offset += n; continue }
                if errno == EINTR { continue }
                if errno == EAGAIN {
                    var p = pollfd(fd: masterFD, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&p, 1, 1000)
                    continue
                }
                break
            }
        }
    }

    public func write(_ string: String) { write(Array(string.utf8)) }

    public func resize(cols: Int, rows: Int) {
        queue.async { [self] in
            guard masterFD >= 0 else { return }
            var ws = winsize(ws_row: UInt16(rows), ws_col: UInt16(cols), ws_xpixel: 0, ws_ypixel: 0)
            _ = ioctl(masterFD, TIOCSWINSZ, &ws)
        }
    }

    /// Hangs up the child (SIGHUP). `onExit` still fires.
    public func terminate() {
        queue.async { [self] in if pid > 0 { kill(pid, SIGHUP) } }
    }

    private func cleanup() {
        readSource?.cancel(); procSource?.cancel()
        readSource = nil; procSource = nil
        if masterFD >= 0 { close(masterFD); masterFD = -1 }
    }
}
