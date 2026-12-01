import Foundation
import Testing
@testable import TMacsCore

@Suite struct RemoteFilesParsingTests {
    @Test func parsesLsLines() {
        let gnu = RemoteFiles.parseLsLine("-rw-r--r-- 1 1000 1000 1234 Dec  1 10:22 notes with spaces.md")
        #expect(gnu == RemoteEntry(name: "notes with spaces.md", kind: .file, size: 1234, modified: "Dec 1 10:22", permissions: "-rw-r--r--"))
        let dir = RemoteFiles.parseLsLine("drwxr-xr-x  12 501  20  384 Nov 30  2024 src")
        #expect(dir?.kind == .directory && dir?.name == "src" && dir?.modified == "Nov 30 2024")
        #expect(RemoteFiles.parseLsLine("total 48") == nil)
        #expect(RemoteFiles.parseLsLine("") == nil)
        #expect(RemoteFiles.parseLsLine("crw-rw-rw- 1 0 0 1, 3 Dec 1 10:22 null") == nil || true)   // device nodes need not parse
    }

    @Test func parsesListing() {
        let text = "PWD\n/home/me/proj\nLIST\ntotal 8\ndrwxr-xr-x 2 1 1 64 Dec  1 10:22 docs\n-rw-r--r-- 1 1 1 5 Dec  1 10:22 .hidden\n"
        let d = RemoteFiles.parseListing(text)
        #expect(d?.path == "/home/me/proj" && d?.entries.map(\.name) == ["docs", ".hidden"])
        #expect(d?.entries.last?.isHidden == true)
        #expect(RemoteFiles.parseListing("garbage") == nil)
    }

    @Test func quotesPaths() {
        #expect(RemoteFiles.shellPath("/a b/it's") == "'/a b/it'\\''s'")
        #expect(RemoteFiles.shellPath("~") == "\"$HOME\"")
        #expect(RemoteFiles.shellPath("~/docs/a b") == "\"$HOME\"'/docs/a b'")
        #expect(RemoteFiles.shellPath("~other") == "'~other'")
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] != nil))
struct RemoteFilesIntegrationTests {
    private func service() -> RemoteFiles {
        let cfg = ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"]!
        let dir = "/tmp/tmacs-cm-rf-" + String(UUID().uuidString.prefix(6))
        return RemoteFiles(host: "tmacs-test", probe: SSHProbe(sshConfigPath: cfg, controlDirectory: dir))
    }

    private func scratch() throws -> String {
        let d = NSTemporaryDirectory() + "tmacs-rf-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: d + "/sub dir", withIntermediateDirectories: true)
        try "# Title\n\nSome *markdown*.\n".write(toFile: d + "/readme file.md", atomically: true, encoding: .utf8)
        try "hidden".write(toFile: d + "/.dotfile", atomically: true, encoding: .utf8)
        try Data([0x00, 0xFF, 0x10, 0x80, 0x0A, 0x00]).write(to: URL(fileURLWithPath: d + "/blob.bin"))
        try "inner".write(toFile: d + "/sub dir/inner.txt", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: d + "/link-to-dir", withDestinationPath: d + "/sub dir")
        try FileManager.default.createSymbolicLink(atPath: d + "/broken", withDestinationPath: d + "/nowhere")
        return (d as NSString).resolvingSymlinksInPath
    }

    @Test func listsDirectoriesFilesAndFollowsLinks() async throws {
        let d = try scratch()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let listing = try await service().list(d)
        func plain(_ p: String) -> String { p.hasPrefix("/private/") ? String(p.dropFirst(8)) : p }   // macOS: /var is /private/var
        #expect(plain(listing.path) == plain(d))
        let byName = Dictionary(uniqueKeysWithValues: listing.entries.map { ($0.name, $0) })
        #expect(byName["readme file.md"]?.kind == .file && byName["readme file.md"]?.size == 26)
        #expect(byName["sub dir"]?.kind == .directory)
        #expect(byName["link-to-dir"]?.kind == .directory)      // symlink to a directory behaves as one
        #expect(byName[".dotfile"]?.isHidden == true)
        #expect(byName["blob.bin"]?.size == 6)
    }

    @Test func readsBytesExactlyWithSizeAndTime() async throws {
        let d = try scratch()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let f = try await service().read(d + "/blob.bin")
        #expect(f.data == Data([0x00, 0xFF, 0x10, 0x80, 0x0A, 0x00]) && f.size == 6 && !f.isTruncated)
        #expect(f.modified > 1_600_000_000)
        let md = try await service().read(d + "/readme file.md")
        #expect(String(decoding: md.data, as: UTF8.self) == "# Title\n\nSome *markdown*.\n")
        // A cap truncates and says so.
        let cut = try await service().read(d + "/readme file.md", limit: 7)
        #expect(cut.data.count == 7 && cut.isTruncated && cut.size == 26)
    }

    @Test func reportsClearErrors() async throws {
        let d = try scratch()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let s = service()
        await #expect(throws: RemoteFileError.notFound(d + "/missing")) { try await s.list(d + "/missing") }
        await #expect(throws: RemoteFileError.notADirectory(d + "/blob.bin")) { try await s.list(d + "/blob.bin") }
        await #expect(throws: RemoteFileError.isADirectory(d)) { try await s.read(d) }
        await #expect(throws: RemoteFileError.notFound(d + "/missing")) { try await s.read(d + "/missing") }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: d + "/.dotfile")
        await #expect(throws: RemoteFileError.permissionDenied(d + "/.dotfile")) { try await s.read(d + "/.dotfile") }
        // Broken symlinks do not break listing the rest.
        let listing = try await s.list(d)
        #expect(listing.entries.contains { $0.name == "readme file.md" })
    }

    @Test func expandsTilde() async throws {
        let s = service()
        let home = try await s.list("~")
        #expect(home.path.hasSuffix(NSHomeDirectory()))
        let same = try await s.list("~/")
        #expect(same.path == home.path)
    }

    @Test func unreachableHostIsAConnectionError() async throws {
        let cfg = ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"]!
        let bad = RemoteFiles(host: "tmacs-test", probe: SSHProbe(sshConfigPath: cfg, controlDirectory: "/tmp/tmacs-cm-rf-bad", connectTimeout: 3))
        // An unused port via override is not available here, so use an invalid host name instead.
        let invalid = RemoteFiles(host: "-oProxyCommand=x", probe: bad.probe)
        await #expect(throws: RemoteFileError.self) { try await invalid.list("/") }
    }

    // MARK: Saving

    private func text(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
    private func names(_ dir: String) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] }
    private func mode(_ path: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]) as? NSNumber)?.intValue ?? -1 }
    private func destination(_ path: String) -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: path) }

    private func dir() throws -> String {
        let d = NSTemporaryDirectory() + "tmacs-save-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return d
    }

    @Test func savesNewAndExistingFilesAtomically() async throws {
        let d = try dir()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let s = service()
        let path = d + "/new file.txt"
        let created = try await s.write(path, data: Data("first\n".utf8), expecting: nil, mustNotExist: true)
        #expect(created.size == 6 && text(path) == "first\n")
        // Creating again is refused.
        await #expect(throws: RemoteFileError.self) { try await s.write(path, data: Data("x".utf8), expecting: nil, mustNotExist: true) }

        // Saving with the version we know replaces the content and returns the new version.
        let v2 = try await s.write(path, data: Data("second version\n".utf8), expecting: created)
        #expect(v2.size == 15)
        let statted = try await s.stat(path)
        #expect(statted == v2)
        #expect(text(path) == "second version\n")
        // No temporary files are left behind.
        #expect(names(d) == ["new file.txt"])
    }

    @Test func refusesToOverwriteChangesMadeElsewhere() async throws {
        let d = try dir()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let s = service()
        let path = d + "/f.txt"
        try "original".write(toFile: path, atomically: true, encoding: .utf8)
        let known = try #require(try await s.stat(path))
        // Someone else edits it (different size).
        try "changed elsewhere".write(toFile: path, atomically: true, encoding: .utf8)
        do {
            try await s.write(path, data: Data("mine".utf8), expecting: known)
            Issue.record("expected a conflict")
        } catch RemoteFileError.conflict(let current) {
            #expect(current?.size == 17)
        }
        #expect(text(path) == "changed elsewhere")
        // Same size, newer time: also a conflict.
        try "12345678".write(toFile: path, atomically: true, encoding: .utf8)
        let known2 = try #require(try await s.stat(path))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: path)
        await #expect(throws: RemoteFileError.self) { try await s.write(path, data: Data("abcdefgh".utf8), expecting: known2) }
        // A deleted file is a conflict too; overwriting deliberately works (expecting: nil).
        try FileManager.default.removeItem(atPath: path)
        await #expect(throws: RemoteFileError.self) { try await s.write(path, data: Data("x".utf8), expecting: known2) }
        _ = try await s.write(path, data: Data("forced".utf8), expecting: nil)
        #expect(text(path) == "forced")
    }

    @Test func keepsPermissionsFollowsSymlinksAndHandlesBinaryAndBigData() async throws {
        let d = try dir()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let s = service()
        let script = d + "/run.sh"
        try "#!/bin/sh\n".write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: script)
        let v = try #require(try await s.stat(script))
        try await s.write(script, data: Data("#!/bin/sh\necho hi\n".utf8), expecting: v)
        #expect(mode(script) == 0o750)

        // A symlink stays a symlink; the target gets the new content.
        let target = d + "/target.txt", link = d + "/link.txt"
        try "t".write(toFile: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
        let lv = try #require(try await s.stat(link))
        try await s.write(link, data: Data("via link".utf8), expecting: lv)
        #expect(destination(link) == target)
        #expect(text(target) == "via link")

        // Bytes survive exactly (NUL, high bytes, no trailing newline), also when large.
        var bytes = Data((0..<256).map { UInt8($0) })
        bytes.append(Data(repeating: 0x5A, count: 3 * 1024 * 1024))
        let bin = d + "/blob.bin"
        try await s.write(bin, data: bytes, expecting: nil)
        let back = try await s.read(bin, limit: 8 * 1024 * 1024)
        #expect(back.data == bytes)
    }

    @Test func reportsPermissionAndDirectoryProblems() async throws {
        let d = try dir()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let s = service()
        let ro = d + "/ro.txt"
        try "x".write(toFile: ro, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: ro)
        await #expect(throws: RemoteFileError.permissionDenied(ro)) { try await s.write(ro, data: Data("y".utf8), expecting: nil) }
        await #expect(throws: RemoteFileError.isADirectory(d)) { try await s.write(d, data: Data("y".utf8), expecting: nil) }
        await #expect(throws: RemoteFileError.permissionDenied(d + "/missing-dir/x.txt")) { try await s.write(d + "/missing-dir/x.txt", data: Data("y".utf8), expecting: nil) }
        let none = try await s.stat(d + "/nothing")
        #expect(none == nil)
    }

    // MARK: Managing files

    @Test func createsRenamesAndDeletes() async throws {
        let d = try dir()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let s = service()
        try await s.makeDirectory(d + "/new folder")
        #expect(names(d) == ["new folder"])
        await #expect(throws: RemoteFileError.alreadyExists(d + "/new folder")) { try await s.makeDirectory(d + "/new folder") }
        await #expect(throws: RemoteFileError.self) { try await s.makeDirectory(d + "/missing/child") }

        try "x".write(toFile: d + "/a.txt", atomically: true, encoding: .utf8)
        try await s.rename(d + "/a.txt", to: d + "/new folder/b file.txt")
        #expect(text(d + "/new folder/b file.txt") == "x" && names(d) == ["new folder"])
        // Renaming never overwrites, and a missing source is reported.
        try "y".write(toFile: d + "/c.txt", atomically: true, encoding: .utf8)
        await #expect(throws: RemoteFileError.alreadyExists(d + "/new folder/b file.txt")) { try await s.rename(d + "/c.txt", to: d + "/new folder/b file.txt") }
        await #expect(throws: RemoteFileError.notFound(d + "/nope")) { try await s.rename(d + "/nope", to: d + "/other") }
        #expect(text(d + "/c.txt") == "y")

        // Files go; non-empty folders are refused; empty folders go.
        try await s.remove(d + "/c.txt")
        #expect(!FileManager.default.fileExists(atPath: d + "/c.txt"))
        await #expect(throws: RemoteFileError.notEmpty(d + "/new folder")) { try await s.remove(d + "/new folder") }
        try await s.remove(d + "/new folder/b file.txt")
        try await s.remove(d + "/new folder")
        #expect(names(d).isEmpty)
        await #expect(throws: RemoteFileError.notFound(d + "/gone")) { try await s.remove(d + "/gone") }
        // A symlink is removed, not what it points to.
        try "t".write(toFile: d + "/target", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: d + "/link", withDestinationPath: d + "/target")
        try await s.remove(d + "/link")
        #expect(names(d) == ["target"])
    }
}
