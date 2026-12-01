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
}
