import Foundation
import Testing
@testable import TMacsCore

private let sample = """
# Personal config
Include conf.d/*.conf

Host work
    HostName work.example.com
    User alice   # trailing comment
    Port=2222
    IdentityFile ~/.ssh/work_ed25519
    ForwardAgent yes

Host *.internal !skip.internal
    User ops

Match host legacy exec "true"
    HostKeyAlgorithms +ssh-rsa

Host *
\tServerAliveInterval 30
"""

private func tempDir() -> String {
    let d = NSTemporaryDirectory() + "tmacs-test-" + UUID().uuidString
    try! FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
    return d
}

@Suite struct SSHConfigTests {
    @Test func roundTripIsByteExact() {
        for text in [sample, sample + "\n", "", "\n", "Host a\r\n  User x\r\n", "   \n\n# only comments\n"] {
            #expect(SSHConfigDocument(text: text).text == text)
        }
    }

    @Test func parsesHosts() {
        let hosts = SSHConfigDocument(text: sample).hosts()
        #expect(hosts.map(\.alias) == ["work"])   // wildcards and Match blocks are not connections
        let w = hosts[0]
        #expect(w.hostName == "work.example.com" && w.user == "alice" && w.port == 2222)
        #expect(w.identityFiles == ["~/.ssh/work_ed25519"] && !w.isManaged)
    }

    @Test func keyValueHandlesQuotesEqualsAndComments() {
        #expect(SSHConfigDocument.keyValue("  HostName=a.b # c")! == ("HostName", "a.b"))
        #expect(SSHConfigDocument.keyValue("IdentityFile \"/p with space/k#1\"")! == ("IdentityFile", "/p with space/k#1"))
        #expect(SSHConfigDocument.keyValue("# comment") == nil && SSHConfigDocument.keyValue("   ") == nil)
    }

    @Test func addingManagedHostLeavesEverythingElseUntouched() throws {
        var doc = SSHConfigDocument(text: sample + "\n")
        try doc.upsertManaged(SSHHostEntry(alias: "box", hostName: "10.0.0.5", user: "me", port: 22, identityFiles: ["~/.ssh/id with space"], proxyJump: "work"))
        #expect(doc.text.hasPrefix(sample + "\n"))
        let added = doc.hosts().first { $0.alias == "box" }
        #expect(added == SSHHostEntry(alias: "box", hostName: "10.0.0.5", user: "me", port: 22, identityFiles: ["~/.ssh/id with space"], proxyJump: "work", isManaged: true))
        #expect(doc.text.contains("# tmacs:managed\nHost box\n"))
    }

    @Test func updatingManagedHostKeepsUnknownOptionsAndComments() throws {
        var doc = SSHConfigDocument(text: "Host keep\n  User k\n\n# tmacs:managed\nHost box\n    HostName old\n    # note\n    ForwardAgent yes\n    Port 22\n\nHost after\n  User z\n")
        try doc.upsertManaged(SSHHostEntry(alias: "box", hostName: "new", user: "u", port: nil))
        #expect(doc.text == "Host keep\n  User k\n\n# tmacs:managed\nHost box\n    HostName new\n    # note\n    ForwardAgent yes\n    User u\n\nHost after\n  User z\n")
    }

    @Test func refusesToTouchUnmanagedHosts() {
        var doc = SSHConfigDocument(text: sample)
        #expect(throws: SSHConfigError.notManaged("work")) { try doc.upsertManaged(SSHHostEntry(alias: "work", hostName: "x")) }
        #expect(throws: SSHConfigError.notManaged("work")) { try doc.removeManaged(alias: "work") }
        #expect(throws: SSHConfigError.notFound("nope")) { try doc.removeManaged(alias: "nope") }
        #expect(throws: SSHConfigError.invalidAlias("bad alias")) { try doc.upsertManaged(SSHHostEntry(alias: "bad alias")) }
        #expect(doc.text == sample)
    }

    @Test func removeManagedRestoresOriginal() throws {
        let original = sample + "\n"
        var doc = SSHConfigDocument(text: original)
        try doc.upsertManaged(SSHHostEntry(alias: "box", hostName: "h"))
        try doc.removeManaged(alias: "box")
        #expect(doc.text == original)
    }

    @Test func storeWritesAtomicallyWithBackupAndPermissions() throws {
        let original = sample + "\n"
        let dir = tempDir()
        let path = dir + "/config"
        try original.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        let store = SSHConfigStore(path: path)
        try store.save(SSHHostEntry(alias: "box", hostName: "h"))
        #expect(try String(contentsOfFile: store.backupPath, encoding: .utf8) == original)
        #expect(try String(contentsOfFile: path, encoding: .utf8).contains("Host box"))
        #expect((try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        // No-op changes do not rewrite anything.
        try? FileManager.default.removeItem(atPath: store.backupPath)
        try store.save(SSHHostEntry(alias: "box", hostName: "h"))
        #expect(!FileManager.default.fileExists(atPath: store.backupPath))
        // A failing change leaves the file alone.
        #expect(throws: SSHConfigError.self) { try store.save(SSHHostEntry(alias: "work", hostName: "x")) }
        try store.delete(alias: "box")
        #expect(try String(contentsOfFile: path, encoding: .utf8) == original)
    }

    @Test func createsMissingConfig() throws {
        let path = tempDir() + "/.ssh/config"
        try SSHConfigStore(path: path).save(SSHHostEntry(alias: "a", hostName: "h"))
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "# tmacs:managed\nHost a\n    HostName h\n")
    }

    @Test func followsIncludesReadOnlyAndFirstDefinitionWins() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(atPath: dir + "/conf.d", withIntermediateDirectories: true)
        try "Host inc\n  HostName inc.example\nHost work\n  HostName shadowed\n".write(toFile: dir + "/conf.d/a.conf", atomically: true, encoding: .utf8)
        let main = "Host work\n  HostName main.example\nInclude \(dir)/conf.d/*.conf\n# tmacs:managed\nHost mine\n  HostName m\n"
        try main.write(toFile: dir + "/config", atomically: true, encoding: .utf8)
        let hosts = try SSHConfigStore(path: dir + "/config").hosts()
        #expect(hosts.map(\.alias) == ["work", "mine", "inc"] || hosts.map(\.alias) == ["work", "inc", "mine"] || Set(hosts.map(\.alias)) == ["work", "mine", "inc"])
        #expect(hosts.first { $0.alias == "work" }?.hostName == "main.example")
        let inc = try #require(hosts.first { $0.alias == "inc" })
        #expect(!inc.isManaged && inc.sourcePath == dir + "/conf.d/a.conf")
        #expect(hosts.first { $0.alias == "mine" }?.isManaged == true)
    }

    @Test func includeLoopsTerminate() throws {
        let dir = tempDir()
        try "Include \(dir)/config\nHost a\n".write(toFile: dir + "/config", atomically: true, encoding: .utf8)
        #expect(try SSHConfigStore(path: dir + "/config").hosts().map(\.alias) == ["a"])
    }
}

@Suite struct SSHKeysTests {
    @Test func generateListAndExport() throws {
        let dir = tempDir()
        let keys = SSHKeys(directory: dir, environment: ["SSH_AUTH_SOCK": "/nonexistent"])
        let key = try keys.generate(name: "id_test", comment: "me@tmacs")
        #expect(key.type == "ED25519" && key.comment == "me@tmacs" && key.fingerprint.hasPrefix("SHA256:") && key.hasPublicFile && !key.isLoadedInAgent)
        #expect(try keys.publicKey(for: key).hasPrefix("ssh-ed25519 "))
        #expect(keys.list() == [key])
        #expect(throws: SSHKeyError.self) { try keys.generate(name: "id_test", comment: "x") }
        #expect(throws: SSHKeyError.self) { try keys.generate(name: "../evil", comment: "x") }
        // Non-key files are ignored.
        try "Host a\n".write(toFile: dir + "/config", atomically: true, encoding: .utf8)
        try "github.com ssh-ed25519 AAAA\n".write(toFile: dir + "/known_hosts", atomically: true, encoding: .utf8)
        #expect(keys.list().count == 1)
    }

    @Test func parsesFingerprintLines() {
        let r = SSHKeys.parseFingerprintLine("3072 SHA256:abc/def my laptop key (RSA)")
        #expect(r?.bits == 3072 && r?.fingerprint == "SHA256:abc/def" && r?.comment == "my laptop key" && r?.type == "RSA")
        #expect(SSHKeys.parseFingerprintLine("garbage") == nil)
    }
}

@Suite struct HostMetadataTests {
    @Test func persistsAndRenames() throws {
        let url = URL(fileURLWithPath: tempDir() + "/sub/hosts.json")
        let store = HostMetadataStore(url: url)
        #expect(store.metadata(for: "a") == HostMetadata())
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        try store.update("a") { $0.isFavorite = true; $0.colorName = "teal"; $0.defaultSession = "main" }
        try store.markConnected("a", at: when)
        let reloaded = HostMetadataStore(url: url)
        #expect(reloaded.metadata(for: "a") == HostMetadata(isFavorite: true, colorName: "teal", lastConnected: when, defaultSession: "main"))
        try reloaded.rename("a", to: "b")
        #expect(HostMetadataStore(url: url).all().keys.sorted() == ["b"])
        try reloaded.remove("b")
        #expect(HostMetadataStore(url: url).all().isEmpty)
    }

    @Test func corruptFileIsTreatedAsEmpty() throws {
        let url = URL(fileURLWithPath: tempDir() + "/hosts.json")
        try "{not json".write(to: url, atomically: true, encoding: .utf8)
        #expect(HostMetadataStore(url: url).all().isEmpty)
    }
}
