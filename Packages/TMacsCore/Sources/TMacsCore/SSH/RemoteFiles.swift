import Foundation

/// One entry of a remote directory listing.
public struct RemoteEntry: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable { case file, directory, other }
    public var name: String
    public var kind: Kind
    public var size: Int64
    /// As `ls` prints it (e.g. "Dec  1 10:22" or "Nov 30  2024"); display only.
    public var modified: String
    public var permissions: String
    public var id: String { name }
    public var isHidden: Bool { name.hasPrefix(".") }
}

public struct RemoteDirectory: Equatable, Sendable {
    /// Canonical absolute path (symlinks resolved).
    public var path: String
    public var entries: [RemoteEntry]
}

/// Size and modification time of a remote file: what is compared to notice that someone else changed it.
public struct RemoteFileVersion: Equatable, Sendable {
    public var size: Int64
    public var modified: Int64
    public init(size: Int64, modified: Int64) { self.size = size; self.modified = modified }
}

public struct RemoteFileContent: Equatable, Sendable {
    public var path: String
    public var size: Int64
    /// Up to the requested number of bytes from the start of the file.
    public var data: Data
    public var isTruncated: Bool { Int64(data.count) < size }
    /// Modification time in seconds since 1970, used to notice changes before saving.
    public var modified: Int64
    public var version: RemoteFileVersion { RemoteFileVersion(size: size, modified: modified) }
}

public enum RemoteFileError: Error, Equatable, LocalizedError {
    case notFound(String)
    case permissionDenied(String)
    case notADirectory(String)
    case isADirectory(String)
    case connection(String)
    case failed(String)
    /// The file on the server is no longer the one that was opened (someone else changed or removed it).
    case conflict(current: RemoteFileVersion?)
    case alreadyExists(String)
    case notEmpty(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let p): "“\(p)” does not exist."
        case .permissionDenied(let p): "Permission denied for “\(p)”."
        case .notADirectory(let p): "“\(p)” is not a directory."
        case .isADirectory(let p): "“\(p)” is a directory."
        case .connection(let m): "Could not reach the server: \(m)"
        case .failed(let m): m
        case .conflict: "The file was changed on the server since it was opened."
        case .alreadyExists(let p): "“\(p)” already exists."
        case .notEmpty(let p): "“\(p)” is not empty, so it was not deleted."
        }
    }
}

/// Reads remote files with plain `ssh` (and `ls`/`head`), over the ControlMaster connection shared with the other
/// parts of the app. Works with GNU and BSD userlands; no helper needs to be installed on the server.
public struct RemoteFiles: Sendable {
    public var host: String
    public var probe: SSHProbe

    public init(host: String, probe: SSHProbe) { self.host = host; self.probe = probe }

    // MARK: Quoting

    /// A remote path as a shell word. A leading `~` or `~/` is left to the remote shell (it expands to $HOME).
    static func shellPath(_ path: String) -> String {
        if path == "~" { return "\"$HOME\"" }
        if path.hasPrefix("~/") { return "\"$HOME\"" + SSHCommand.shellQuote(String(path.dropFirst(1))) }
        return SSHCommand.shellQuote(path)
    }

    // MARK: Operations

    /// Lists a directory (symlinks are followed, so a link to a directory shows as a directory).
    public func list(_ path: String) async throws -> RemoteDirectory {
        let dir = Self.shellPath(path)
        // `ls -A` hides . and ..; -n numeric ids (no name lookups); -L follows links; broken links make ls exit 1
        // but still list everything else, so a non-zero exit is only an error when nothing was printed.
        let script = "cd -- \(dir) 2>/dev/null || { if [ -e \(dir) ]; then echo NOTDIR; else echo NOENT; fi; exit 3; }; echo PWD; pwd -P; echo LIST; LC_ALL=C ls -lAnL 2>/dev/null"
        let r = try await run(script)
        let text = String(decoding: r.out, as: UTF8.self)
        if text.hasPrefix("NOENT") { throw RemoteFileError.notFound(path) }
        if text.hasPrefix("NOTDIR") { throw RemoteFileError.notADirectory(path) }
        guard let parsed = Self.parseListing(text) else {
            throw r.status == 255 ? RemoteFileError.connection(r.err.trimmingCharacters(in: .whitespacesAndNewlines)) : RemoteFileError.failed(r.err.isEmpty ? "Could not list \(path)" : r.err)
        }
        return parsed
    }

    /// Reads the start of a file (at most `limit` bytes) together with its size and modification time.
    public func read(_ path: String, limit: Int = 4 * 1024 * 1024) async throws -> RemoteFileContent {
        let file = Self.shellPath(path)
        let script = "if [ -d \(file) ]; then echo ISDIR; exit 3; fi; [ -e \(file) ] || { echo NOENT; exit 3; }; [ -r \(file) ] || { echo DENIED; exit 3; }; "
            + "echo META; wc -c < \(file); (stat -c %Y \(file) 2>/dev/null || stat -f %m \(file) 2>/dev/null || echo 0); echo DATA; head -c \(limit) -- \(file)"
        let r = try await run(script)
        // The header is text up to the DATA marker; everything after it is the file, byte for byte.
        guard let marker = r.out.range(of: Data("\nDATA\n".utf8)) else {
            let t = String(decoding: r.out, as: UTF8.self)
            if t.hasPrefix("ISDIR") { throw RemoteFileError.isADirectory(path) }
            if t.hasPrefix("NOENT") { throw RemoteFileError.notFound(path) }
            if t.hasPrefix("DENIED") { throw RemoteFileError.permissionDenied(path) }
            throw r.status == 255 ? RemoteFileError.connection(r.err.trimmingCharacters(in: .whitespacesAndNewlines)) : RemoteFileError.failed(r.err.isEmpty ? "Could not read \(path)" : r.err)
        }
        let header = String(decoding: r.out[r.out.startIndex..<marker.lowerBound], as: UTF8.self).split(separator: "\n").map(String.init)
        guard header.count >= 3, header[0] == "META", let size = Int64(header[1].trimmingCharacters(in: .whitespaces)) else {
            throw RemoteFileError.failed("Unexpected reply from the server")
        }
        let modified = Int64(header[2].trimmingCharacters(in: .whitespaces)) ?? 0
        return RemoteFileContent(path: path, size: size, data: Data(r.out[marker.upperBound...]), modified: modified)
    }

    /// Current size and modification time, or nil if the path does not exist.
    public func stat(_ path: String) async throws -> RemoteFileVersion? {
        let file = Self.shellPath(path)
        let r = try await run("[ -e \(file) ] || { echo NOENT; exit 0; }; wc -c < \(file); (stat -c %Y \(file) 2>/dev/null || stat -f %m \(file) 2>/dev/null || echo 0)")
        let lines = String(decoding: r.out, as: UTF8.self).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.first == "NOENT" { return nil }
        guard lines.count >= 2, let size = Int64(lines[0]), let mtime = Int64(lines[1]) else { throw RemoteFileError.failed("Unexpected reply from the server") }
        return RemoteFileVersion(size: size, modified: mtime)
    }

    /// Saves `data` to `path`. With `expecting` set, nothing is written if the file on the server no longer has that
    /// size and modification time (throws `.conflict`); pass `nil` to overwrite regardless (or to create a new file,
    /// where `expecting: nil` with `mustNotExist` guards against clobbering).
    ///
    /// The write goes to a temporary file in the same directory which is then renamed over the target (so readers
    /// never see a half-written file), keeping the permissions. When that is not possible (the file is a symlink, is
    /// owned by someone else, or the directory is not writable) it is written in place instead.
    @discardableResult
    public func write(_ path: String, data: Data, expecting: RemoteFileVersion?, mustNotExist: Bool = false) async throws -> RemoteFileVersion {
        let f = Self.shellPath(path)
        let check: String
        if mustNotExist { check = "[ -e \(f) ] && { echo CONFLICT; exit 4; };" }
        else if let e = expecting { check = "cur=$(wc -c < \(f) 2>/dev/null | tr -d ' ' || echo -1); mt=$(stat -c %Y \(f) 2>/dev/null || stat -f %m \(f) 2>/dev/null || echo 0); if [ ! -e \(f) ] || [ \"$cur\" != \"\(e.size)\" ] || [ \"$mt\" != \"\(e.modified)\" ]; then echo CONFLICT; exit 4; fi;" }
        else { check = "" }
        let script = """
        [ -d \(f) ] && { echo ISDIR; exit 3; }
        \(check)
        dir=$(dirname \(f))
        if [ -e \(f) ]; then [ -w \(f) ] || { echo DENIED; exit 3; }; else [ -w "$dir" ] || { echo DENIED; exit 3; }; fi
        if [ -w "$dir" ] && [ ! -L \(f) ] && { [ ! -e \(f) ] || [ -O \(f) ]; }; then
          tmp="$dir/.tmacs-save.$$"
          cat > "$tmp" || { rm -f "$tmp"; echo FAILED; exit 5; }
          if [ -e \(f) ]; then chmod "$(stat -c %a \(f) 2>/dev/null || stat -f %Lp \(f))" "$tmp" 2>/dev/null; fi
          mv -f "$tmp" \(f) || { rm -f "$tmp"; echo FAILED; exit 5; }
        else
          cat > \(f) || { echo FAILED; exit 5; }
        fi
        echo OK; wc -c < \(f); (stat -c %Y \(f) 2>/dev/null || stat -f %m \(f) 2>/dev/null || echo 0)
        """
        let r = try await run(script, input: data)
        let lines = String(decoding: r.out, as: UTF8.self).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        switch lines.first {
        case "OK":
            guard lines.count >= 3, let size = Int64(lines[1]), let mtime = Int64(lines[2]) else { throw RemoteFileError.failed("Saved, but the server's reply was unexpected") }
            return RemoteFileVersion(size: size, modified: mtime)
        case "CONFLICT": throw RemoteFileError.conflict(current: try? await stat(path))
        case "ISDIR": throw RemoteFileError.isADirectory(path)
        case "DENIED": throw RemoteFileError.permissionDenied(path)
        default: throw RemoteFileError.failed(r.err.isEmpty ? "Could not save \(path)" : r.err.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    // MARK: Managing files

    /// Creates a directory (not recursive; fails if it exists).
    public func makeDirectory(_ path: String) async throws {
        let p = Self.shellPath(path)
        let r = try await run("[ -e \(p) ] && { echo EXISTS; exit 3; }; [ -d \"$(dirname \(p))\" ] || { echo NOENT; exit 3; }; mkdir -- \(p) 2>/dev/null && echo OK || echo DENIED")
        try Self.interpret(r.out, path: path)
    }

    /// Renames or moves within the server without overwriting anything.
    public func rename(_ path: String, to newPath: String) async throws {
        let from = Self.shellPath(path), to = Self.shellPath(newPath)
        let r = try await run("[ -e \(from) ] || { echo NOENT; exit 3; }; [ -e \(to) ] && { echo EXISTS; exit 3; }; mv -n -- \(from) \(to) 2>/dev/null && echo OK || echo DENIED")
        try Self.interpret(r.out, path: newPath, missing: path)
    }

    /// Deletes a file, a symlink, or an empty directory. Directories with content are refused.
    public func remove(_ path: String) async throws {
        let p = Self.shellPath(path)
        let r = try await run("if [ -L \(p) ] || [ -f \(p) ]; then rm -f -- \(p) 2>/dev/null && echo OK || echo DENIED; elif [ -d \(p) ]; then if [ -n \"$(ls -A -- \(p) 2>/dev/null)\" ]; then echo NOTEMPTY; exit 3; fi; rmdir -- \(p) 2>/dev/null && echo OK || echo DENIED; else echo NOENT; exit 3; fi")
        try Self.interpret(r.out, path: path)
    }

    private static func interpret(_ out: Data, path: String, missing: String? = nil) throws {
        switch String(decoding: out, as: UTF8.self).split(separator: "\n").first.map(String.init) {
        case "OK": return
        case "EXISTS": throw RemoteFileError.alreadyExists(path)
        case "NOENT": throw RemoteFileError.notFound(missing ?? path)
        case "NOTEMPTY": throw RemoteFileError.notEmpty(path)
        case "DENIED": throw RemoteFileError.permissionDenied(path)
        default: throw RemoteFileError.failed("Unexpected reply from the server")
        }
    }

    // MARK: Parsing

    /// Parses the output of the listing script (`PWD`, canonical path, `LIST`, then `ls -lAnL` lines).
    static func parseListing(_ text: String) -> RemoteDirectory? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 3, lines[0] == "PWD", lines[2] == "LIST" else { return nil }
        let entries = lines.dropFirst(3).compactMap(parseLsLine)
        return RemoteDirectory(path: lines[1], entries: entries)
    }

    /// `drwxr-xr-x 2 1000 1000 4096 Dec  1 10:22 name with spaces` (also GNU's `total N` line is skipped).
    static func parseLsLine(_ line: String) -> RemoteEntry? {
        guard let first = line.first, "-dlcbps".contains(first), line.count > 10 else { return nil }
        // 8 whitespace-separated fields, then the name (which may contain spaces).
        var fields: [Substring] = []
        var rest = Substring(line)
        while fields.count < 8 {
            rest = rest.drop { $0 == " " }
            guard let space = rest.firstIndex(of: " ") else { return nil }
            fields.append(rest[rest.startIndex..<space])
            rest = rest[space...]
        }
        let name = String(rest.drop { $0 == " " })
        guard !name.isEmpty, let size = Int64(fields[4]) else { return nil }
        let kind: RemoteEntry.Kind = first == "d" ? .directory : (first == "-" ? .file : .other)
        return RemoteEntry(name: name, kind: kind, size: size, modified: "\(fields[5]) \(fields[6]) \(fields[7])", permissions: String(fields[0]))
    }

    // MARK: Transport

    private func run(_ script: String, input: Data? = nil) async throws -> (status: Int32, out: Data, err: String) {
        guard !host.isEmpty, !host.hasPrefix("-"), !host.contains(where: \.isWhitespace) else { throw RemoteFileError.connection("Invalid host name") }
        try? FileManager.default.createDirectory(atPath: probe.controlDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let args = probe.arguments(host: host, overrides: [], remote: "sh -c \(SSHCommand.shellQuote(script))")
        let env = probe.environment.merging(probe.environment.isEmpty ? [:] : ["TMACS_ASKPASS_CONTEXT": host]) { _, new in new }
        let result = await SSHKeys.runDataAsync(SSHCommand.executable, args, environment: env, input: input)
        if result.status == 255 { throw RemoteFileError.connection(result.err.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return result
    }
}
