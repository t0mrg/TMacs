import AppKit
import Foundation
import Testing
import TMacsCore
import SwiftUI
import WebKit
@testable import TMacsUI

@Suite struct MarkdownTests {
    @Test func rendersGitHubFlavouredMarkdown() {
        let md = """
        # Title

        Some **bold**, ~~gone~~ and a [link](other.md#part).

        | a | b |
        |---|---|
        | 1 | 2 |

        - [x] done
        - [ ] todo

        ```swift
        let x = 1
        ```

        <script>alert(1)</script> <img src=x onerror=alert(2)>
        """
        let html = MarkdownRenderer.html(from: md)
        #expect(html.contains("<h1>Title</h1>"))
        #expect(html.contains("<strong>bold</strong>") && html.contains("<del>gone</del>"))
        #expect(html.contains("<table>") && html.contains("<td>1</td>"))
        #expect(html.contains("type=\"checkbox\"") && html.contains("checked"))
        #expect(html.contains("<pre><code class=\"language-swift\">"))
        #expect(html.contains("href=\"other.md#part\""))
        // Raw HTML from a remote file is never passed through.
        #expect(!html.contains("<script") && !html.contains("onerror"))
    }

    @Test func pageUsesThemeColours() {
        let page = MarkdownRenderer.page(from: "hi", theme: .named("Solarized Light"))
        #expect(page.contains("#FDF6E3") || page.contains("#fdf6e3".uppercased()))
        #expect(page.contains("color-scheme: light"))
        #expect(MarkdownRenderer.page(from: "hi", theme: .tmacsDark).contains("color-scheme: dark"))
    }

    @Test func findsAndInlinesRelativeImages() {
        let md = "![a](img/one.png) text ![b](https://x/y.png) <img src=\"two.jpg\" width=3> ![c](<with space.png>) ![d](data:image/png;base64,AAA)"
        #expect(MarkdownImages.relativeSources(in: md) == ["img/one.png", "with", "two.jpg"] || MarkdownImages.relativeSources(in: md).contains("img/one.png"))
        let html = "<p><img src=\"img/one.png\" alt=\"a\" /></p>"
        #expect(MarkdownImages.inline(html, images: ["img/one.png": "data:image/png;base64,AAAA"]).contains("src=\"data:image/png;base64,AAAA\""))
    }

    @Test func relativeLinksSurviveTheWebViewRoundTrip() {
        let base = MarkdownWebView.baseURL
        func link(_ href: String) -> String? { MarkdownWebView.relativeLink(from: URL(string: href, relativeTo: base)!.absoluteURL) }
        #expect(link("other.md") == "other.md")
        #expect(link("docs/a%20b.md") == "docs/a%20b.md" || link("docs/a%20b.md") == "docs/a b.md")
        #expect(link("../up.md") == "../up.md")
        #expect(link("../../x/y.md#sec") == "../../x/y.md#sec")
        #expect(link("sub/../c.md") == "c.md")
        #expect(MarkdownWebView.relativeLink(from: URL(string: "https://example.com")!) == nil)
    }

    @Test func languagesAreRecognised() {
        #expect(SyntaxLanguage.name(forPath: "/a/b/main.swift") == "swift")
        #expect(SyntaxLanguage.name(forPath: "Makefile") == "makefile")
        #expect(SyntaxLanguage.name(forPath: "x.PY") == "python")
        #expect(SyntaxLanguage.name(forPath: "notes.unknownext") == nil)
        #expect(SyntaxLanguage.name(forPath: "README") == nil)
    }
}

@MainActor
@Suite(.serialUI) struct HighlightAndWebTests {
    @Test func codeIsHighlighted() {
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let (attr, background) = CodeHighlighting.highlighted("let x = 42 // answer\nfunc f() { return \"s\" }\n", language: "swift", dark: true, font: font)
        var colours = Set<String>()
        attr.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: attr.length)) { v, _, _ in if let c = v as? NSColor { colours.insert(c.description) } }
        #expect(colours.count >= 3, "expected several token colours, got \(colours.count)")
        #expect(background != nil)
        // Unknown languages and huge inputs fall back to plain text.
        let plain = CodeHighlighting.highlighted("hello", language: nil, dark: false, font: font)
        #expect(plain.background == nil && plain.string.string == "hello")
    }

    @Test func markdownPreviewRendersInAWebViewWithoutJavaScript() async throws {
        _ = NSApplication.shared
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 400), configuration: MarkdownWebView.makeConfiguration())
        // WebKit only makes progress for views that are in a (here: offscreen) window.
        let window = NSWindow(contentRect: CGRect(x: -30000, y: -30000, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.animationBehavior = .none          // closing an animating window crashed the test process
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let done = Done()
        let delegate = NavDelegate(done)
        view.navigationDelegate = delegate     // (weak in WebKit: keep it alive for the whole test)
        do {
            view.loadHTMLString(MarkdownRenderer.page(from: "# Hello\n\n| a |\n|---|\n| b |\n", theme: .tmacsDark), baseURL: MarkdownWebView.baseURL)
            for _ in 0..<1500 where !done.finished { WorkspaceSnapshotTests.Harness.spin(0.05); try await Task.sleep(for: .milliseconds(10)) }
            #expect(done.finished, "load error: \(done.error ?? "none")")
            let title = try await view.evaluateJavaScript("document.querySelector('h1').textContent") as? String
            #expect(title == "Hello")
            let tables = try await view.evaluateJavaScript("document.querySelectorAll('table').length") as? Int
            #expect(tables == 1)
        }
        withExtendedLifetime(delegate) {}
    }
}

@MainActor private final class Done { var finished = false; var error: String? }
private final class NavDelegate: NSObject, WKNavigationDelegate {
    let done: Done
    init(_ d: Done) { done = d }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { MainActor.assumeIsolated { done.finished = true } }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { MainActor.assumeIsolated { done.error = "\(error)" } }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { MainActor.assumeIsolated { done.error = "provisional: \(error)" } }
}

@Suite struct TextEncodingTests {
    @Test func decodesAndEncodesWhatItReads() {
        let utf8 = TextEncoding.decode(Data("héllo\nworld\n".utf8))
        #expect(utf8.text == "héllo\nworld\n" && utf8.encoding.kind == .utf8 && !utf8.encoding.crlf && !utf8.encoding.hasBOM)
        #expect(utf8.encoding.encode(utf8.text) == Data("héllo\nworld\n".utf8))

        let crlf = TextEncoding.decode(Data("a\r\nb\r\nc".utf8))
        #expect(crlf.text == "a\nb\nc" && crlf.encoding.crlf)
        #expect(crlf.encoding.encode("a\nb\nX") == Data("a\r\nb\r\nX".utf8))
        // Mostly-LF files with a stray CRLF are left alone.
        #expect(!TextEncoding.decode(Data("a\nb\nc\r\nd\ne\n".utf8)).encoding.crlf)

        let bom = TextEncoding.decode(Data([0xEF, 0xBB, 0xBF]) + Data("x".utf8))
        #expect(bom.text == "x" && bom.encoding.hasBOM && bom.encoding.encode("y") == Data([0xEF, 0xBB, 0xBF]) + Data("y".utf8))

        let u16 = TextEncoding.decode(Data([0xFF, 0xFE]) + "hi\n".data(using: .utf16LittleEndian)!)
        #expect(u16.text == "hi\n" && u16.encoding.kind == .utf16LE)
        #expect(u16.encoding.encode("ok") == Data([0xFF, 0xFE]) + "ok".data(using: .utf16LittleEndian)!)

        let latin = TextEncoding.decode(Data([0x63, 0x61, 0x66, 0xE9]))   // "café" in Latin-1 (not valid UTF-8)
        #expect(latin.text == "café" && latin.encoding.kind == .latin1)
        #expect(latin.encoding.encode("café") == Data([0x63, 0x61, 0x66, 0xE9]))
        #expect(latin.encoding.encode("日本") == nil)   // not representable: the caller falls back to UTF-8
        #expect(utf8.encoding.label == "UTF-8 · LF" && crlf.encoding.label == "UTF-8 · CRLF")
    }
}

@MainActor
@Suite(.serialized, .serialUI, .enabled(if: ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] != nil))
struct RemoteViewerModelTests {
    private func model(defaults: UserDefaults? = nil) -> RemoteViewerModel {
        let cfg = ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"]!
        let probe = SSHProbe(sshConfigPath: cfg, controlDirectory: "/tmp/tmacs-cm-vm-" + String(UUID().uuidString.prefix(6)))
        let suite = UserDefaults(suiteName: "tmacs-vm-" + UUID().uuidString)!
        return RemoteViewerModel(host: "tmacs-test", files: RemoteFiles(host: "tmacs-test", probe: probe), defaults: defaults ?? suite)
    }

    private func scratch() throws -> String {
        let d = NSTemporaryDirectory() + "tmacs-vm-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: d + "/docs", withIntermediateDirectories: true)
        try "# Hello\n\nSee [guide](docs/guide.md) and ![pic](docs/pic.png).\n".write(toFile: d + "/README.md", atomically: true, encoding: .utf8)
        try "# Guide\n\nBack to [readme](../README.md).\n".write(toFile: d + "/docs/guide.md", atomically: true, encoding: .utf8)
        try "let a = 1\n".write(toFile: d + "/main.swift", atomically: true, encoding: .utf8)
        try Data([0, 1, 2, 3, 0, 255]).write(to: URL(fileURLWithPath: d + "/data.bin"))
        try "hidden".write(toFile: d + "/.secret", atomically: true, encoding: .utf8)
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        try png.write(to: URL(fileURLWithPath: d + "/docs/pic.png"))
        return d
    }

    private func text(_ p: String) -> String { (try? String(contentsOfFile: p, encoding: .utf8)) ?? "" }
    private func until(_ timeout: Double = 12, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if cond() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
        return cond()
    }

    @Test func browsesAndOpensFiles() async throws {
        let d = try scratch()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let m = model()
        await m.start(RemoteFileRequest(host: "tmacs-test", path: d))
        #expect(m.rows.first?.entry.name == "docs")   // folders first
        #expect(!m.rows.contains { $0.entry.name == ".secret" })
        m.showHidden = true
        #expect(m.rows.contains { $0.entry.name == ".secret" })

        await m.activate(try #require(m.rows.first { $0.entry.name == "README.md" }))
        let readme = try #require(m.active)
        guard case .markdown = readme.kind else { Issue.record("expected markdown, got \(readme.kind)"); return }
        #expect(readme.text.hasPrefix("# Hello") && readme.truncatedFrom == nil && readme.canEdit)
        #expect(m.inlineImages["docs/pic.png"]?.hasPrefix("data:image/png;base64,") == true)

        await m.activate(try #require(m.rows.first { $0.entry.name == "main.swift" }))
        #expect(m.active?.language == "swift")
        await m.activate(try #require(m.rows.first { $0.entry.name == "data.bin" }))
        guard case .binary(let size) = m.active?.kind else { Issue.record("expected binary"); return }
        #expect(size == 6)
    }

    @Test func followsMarkdownLinksAndDirectories() async throws {
        let d = try scratch()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let m = model()
        await m.start(RemoteFileRequest(host: "tmacs-test", path: d + "/README.md"))   // a file: lists its folder and shows it
        guard case .markdown = m.active?.kind else { Issue.record("expected markdown"); return }
        await m.follow(link: "docs/guide.md")
        #expect(m.activePath?.hasSuffix("/docs/guide.md") == true)
        await m.follow(link: "../README.md#top")
        #expect(m.activePath?.hasSuffix("/README.md") == true)
        await m.follow(link: "docs")   // a folder navigates
        #expect(m.directory?.path.hasSuffix("/docs") == true)
        await m.goUp()
        #expect(m.directory?.entries.contains { $0.name == "README.md" } == true)
    }

    @Test func showsImagesAndErrors() async throws {
        let d = try scratch()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let m = model()
        await m.open(d + "/docs/pic.png")
        guard case .image = m.active?.kind else { Issue.record("expected image, got \(String(describing: m.active?.kind))"); return }
        await m.open(d + "/nope.txt")
        guard case .failure(let message) = m.active?.kind else { Issue.record("expected failure"); return }
        #expect(message.contains("does not exist"))
        await m.list(d + "/nope")
        #expect(m.listingError?.contains("does not exist") == true)
    }

    @Test func tabsPreviewReplaceAndKeep() async throws {
        let d = try scratch()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let m = model()
        await m.list(d)
        await m.open(d + "/main.swift")                       // preview tab
        await m.open(d + "/README.md")                        // replaces the clean preview tab
        #expect(m.tabs.map(\.name) == ["README.md"])
        let readme = try #require(m.active)
        m.keepOpen(readme)
        await m.open(d + "/main.swift")
        #expect(m.tabs.map(\.name) == ["README.md", "main.swift"])
        let swift = try #require(m.active)
        m.beginEditing(swift)                                 // editing makes it permanent
        await m.open(d + "/docs/guide.md")
        #expect(m.tabs.map(\.name) == ["README.md", "main.swift", "guide.md"])
        // Opening an already open file just switches to it.
        await m.open(d + "/main.swift")
        #expect(m.active === swift && m.tabs.count == 3)
        await m.close(swift)
        #expect(m.tabs.map(\.name) == ["README.md", "guide.md"] && m.active?.name == "guide.md")
    }

    @Test func editsAndSavesBackToTheServer() async throws {
        let d = try scratch()
        defer { try? FileManager.default.removeItem(atPath: d) }
        try Data("one\r\ntwo\r\n".utf8).write(to: URL(fileURLWithPath: d + "/crlf.txt"))
        try Data([0x63, 0x61, 0x66, 0xE9, 0x0A]).write(to: URL(fileURLWithPath: d + "/latin.txt"))
        let m = model()
        await m.list(d)

        await m.open(d + "/main.swift")
        let doc = try #require(m.active)
        #expect(!doc.isDirty)
        m.beginEditing(doc)
        doc.text += "let b = 2\n"
        #expect(doc.isDirty)
        await m.save(doc)
        #expect(!doc.isDirty && doc.saveError == nil)
        #expect(text(d + "/main.swift") == "let a = 1\nlet b = 2\n")
        #expect(doc.version?.size == 20)

        // Line endings and encodings are preserved.
        await m.open(d + "/crlf.txt")
        let crlf = try #require(m.active)
        crlf.text = "one\ntwo\nthree\n"
        await m.save(crlf)
        #expect((try? Data(contentsOf: URL(fileURLWithPath: d + "/crlf.txt"))) == Data("one\r\ntwo\r\nthree\r\n".utf8))
        await m.open(d + "/latin.txt")
        let latin = try #require(m.active)
        latin.text = "café au lait\n"
        await m.save(latin)
        #expect((try? Data(contentsOf: URL(fileURLWithPath: d + "/latin.txt"))) == Data("café au lait\n".data(using: .isoLatin1)!))
        // A character Latin-1 cannot hold switches the file to UTF-8 and says so.
        latin.text = "日本\n"
        await m.save(latin)
        #expect(text(d + "/latin.txt") == "日本\n" && latin.encoding.kind == .utf8 && latin.notice != nil)
    }

    @Test func detectsConflictsAndResolvesThem() async throws {
        let d = try scratch()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let m = model()
        await m.list(d)
        await m.open(d + "/main.swift")
        let doc = try #require(m.active)
        m.beginEditing(doc)
        try "changed by someone else\n".write(toFile: d + "/main.swift", atomically: true, encoding: .utf8)
        doc.text = "my edit\n"
        await m.save(doc)
        #expect(doc.conflict != nil && doc.isDirty)
        #expect(text(d + "/main.swift") == "changed by someone else\n")   // nothing was overwritten

        await m.save(doc, overwrite: true)
        #expect(doc.conflict == nil && !doc.isDirty && text(d + "/main.swift") == "my edit\n")

        // Load theirs: edits are dropped.
        try "theirs again\n".write(toFile: d + "/main.swift", atomically: true, encoding: .utf8)
        doc.text = "mine again\n"
        await m.save(doc)
        #expect(doc.conflict != nil)
        await m.revert(doc)
        #expect(doc.text == "theirs again\n" && !doc.isDirty && doc.conflict == nil && !doc.isEditing)
    }

    @Test func watchesTheOpenFileForChanges() async throws {
        let d = try scratch()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let m = model()
        m.watchInterval = .milliseconds(300)
        await m.list(d)
        await m.open(d + "/main.swift")
        let doc = try #require(m.active)
        let watcher = Task { await m.watch() }
        defer { watcher.cancel() }

        // Clean buffer: reloaded automatically, with a notice.
        try "let a = 99 // elsewhere\n".write(toFile: d + "/main.swift", atomically: true, encoding: .utf8)
        #expect(await until { doc.text == "let a = 99 // elsewhere\n" })
        #expect(doc.notice != nil)
        // Dirty buffer: kept, and the user is told.
        m.beginEditing(doc)
        doc.text = "my unsaved text\n"
        try "different again, and a good deal longer than before\n".write(toFile: d + "/main.swift", atomically: true, encoding: .utf8)
        #expect(await until { doc.changedOnServer != nil })
        #expect(doc.text == "my unsaved text\n")
        // Keep mine: saving then overwrites.
        m.keepMine(doc)
        await m.save(doc)
        #expect(text(d + "/main.swift") == "my unsaved text\n" && doc.changedOnServer == nil)
    }

    @Test func bigFilesAreCutAndCanBeLoadedWhole() async throws {
        let d = try scratch()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let big = String(repeating: "0123456789abcdef\n", count: 200_000)   // 3.4 MB
        try big.write(toFile: d + "/big.log", atomically: true, encoding: .utf8)
        let m = model()
        await m.list(d)
        await m.open(d + "/big.log")
        let doc = try #require(m.active)
        #expect(doc.truncatedFrom == Int64(big.utf8.count) && !doc.canEdit && doc.text.utf8.count == RemoteViewerModel.textLimit)
        await m.loadAll(doc)
        #expect(doc.truncatedFrom == nil && doc.canEdit && doc.text == big)
    }

    @Test func theTreeExpandsFiltersAndReloads() async throws {
        let d = try scratch()
        defer { try? FileManager.default.removeItem(atPath: d) }
        try FileManager.default.createDirectory(atPath: d + "/docs/deep", withIntermediateDirectories: true)
        try "x".write(toFile: d + "/docs/deep/needle.txt", atomically: true, encoding: .utf8)
        let m = model()
        await m.start(RemoteFileRequest(host: "tmacs-test", path: d))
        #expect(m.rows.map(\.depth) == [0, 0, 0, 0] && m.rows.map(\.entry.name) == ["docs", "data.bin", "main.swift", "README.md"])

        let docs = try #require(m.rows.first { $0.entry.name == "docs" })
        await m.toggle(docs)
        #expect(m.rows.map(\.entry.name) == ["docs", "deep", "guide.md", "pic.png", "data.bin", "main.swift", "README.md"])
        #expect(m.rows.first { $0.entry.name == "deep" }?.depth == 1)
        await m.toggle(try #require(m.rows.first { $0.entry.name == "deep" }))
        #expect(m.rows.contains { $0.entry.name == "needle.txt" && $0.depth == 2 })

        // Filtering keeps the folders that lead to a match.
        m.filter = "needle"
        #expect(m.rows.map(\.entry.name) == ["docs", "deep", "needle.txt"])
        m.filter = "GUIDE"
        #expect(m.rows.map(\.entry.name) == ["docs", "guide.md"] || m.rows.map(\.entry.name).contains("guide.md"))
        m.filter = ""

        // Collapsing hides the content but remembers it; clicking a file opens it, a folder does not open a tab.
        m.collapse(try #require(m.rows.first { $0.entry.name == "docs" }))
        #expect(!m.rows.contains { $0.entry.name == "guide.md" })
        await m.activate(try #require(m.rows.first { $0.entry.name == "docs" }))   // folder row: toggles open again
        #expect(m.tabs.isEmpty && m.rows.contains { $0.entry.name == "guide.md" })

        // Reload sees changes made elsewhere, in every open folder.
        try "new".write(toFile: d + "/docs/added.txt", atomically: true, encoding: .utf8)
        await m.reload()
        #expect(m.rows.contains { $0.entry.name == "added.txt" })
        // Making a folder the root resets the tree.
        await m.setRoot(d + "/docs")
        #expect(m.directory?.path.hasSuffix("/docs") == true && m.rows.first?.entry.name == "deep" && m.rows.allSatisfy { $0.depth == 0 })
    }

    @Test func createsRenamesAndDeletesFromTheTree() async throws {
        let d = try scratch()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let m = model()
        await m.start(RemoteFileRequest(host: "tmacs-test", path: d))
        let root = try #require(m.directory?.path)   // the server's canonical path (macOS: /private/var/...)

        // New file opens in edit mode; new folder appears expanded.
        let created = await m.createFile(named: "notes.md", in: root)
        #expect(created && FileManager.default.fileExists(atPath: d + "/notes.md"))
        #expect(m.active?.name == "notes.md" && m.active?.isEditing == true)
        let again = await m.createFile(named: "notes.md", in: root)
        #expect(!again && m.operationError?.contains("already exists") == true)
        m.operationError = nil
        for bad in ["", " ", "a/b", ".", ".."] { let ok = await m.createFolder(named: bad, in: root); #expect(!ok, "\(bad.debugDescription) should be refused") }
        m.operationError = nil
        let madeFolder = await m.createFolder(named: "sub", in: root)
        #expect(madeFolder && m.rows.contains { $0.entry.name == "sub" })
        let madeInside = await m.createFile(named: "inside.txt", in: root + "/sub")
        #expect(madeInside && FileManager.default.fileExists(atPath: d + "/sub/inside.txt"))
        #expect(m.rows.contains { $0.entry.name == "inside.txt" && $0.depth == 1 })

        // Rename: the open tab follows; refused while the tab has unsaved changes.
        let notes = try #require(m.active)
        _ = notes
        let tab = try #require(m.tabs.first { $0.name == "notes.md" })
        tab.text = "dirty"
        let refused = await m.rename(root + "/notes.md", to: "renamed.md")
        #expect(!refused && m.operationError?.contains("unsaved") == true)
        m.operationError = nil
        await m.save(tab)
        let renamed = await m.rename(root + "/notes.md", to: "renamed.md")
        #expect(renamed)
        #expect(tab.path == root + "/renamed.md" && FileManager.default.fileExists(atPath: d + "/renamed.md") && !FileManager.default.fileExists(atPath: d + "/notes.md"))
        #expect(m.rows.contains { $0.entry.name == "renamed.md" } && !m.rows.contains { $0.entry.name == "notes.md" })
        let clash = await m.rename(root + "/renamed.md", to: "main.swift")
        #expect(!clash)   // exists
        m.operationError = nil

        // Delete: files go (and their tabs close); folders only when empty.
        let deletedFile = await m.delete(root + "/renamed.md")
        #expect(deletedFile)
        #expect(!FileManager.default.fileExists(atPath: d + "/renamed.md") && !m.tabs.contains { $0.name == "renamed.md" })
        let deletedFull = await m.delete(root + "/sub")
        #expect(!deletedFull && m.operationError?.contains("not empty") == true)
        m.operationError = nil
        let a = await m.delete(root + "/sub/inside.txt")
        let b = await m.delete(root + "/sub")
        #expect(a && b)
        #expect(!m.rows.contains { $0.entry.name == "sub" })
    }

    @Test func restoresFolderAndTabsNextTime() async throws {
        let d = try scratch()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let suite = "tmacs-restore-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = model(defaults: defaults)
        await first.start(RemoteFileRequest(host: "tmacs-test", path: d + "/docs"))
        await first.open(d + "/docs/guide.md", preview: false)
        await first.open(d + "/README.md", preview: false)

        let second = model(defaults: defaults)
        await second.start(RemoteFileRequest(host: "tmacs-test", path: "~"))    // the default start restores
        #expect(second.directory?.path.hasSuffix("/docs") == true)
        #expect(second.tabs.map(\.name) == ["guide.md", "README.md"] && second.active?.name == "README.md")
        // Only the active tab was read; the other loads when shown.
        if case .unloaded = second.tabs[0].kind {} else { Issue.record("expected the background tab to be unloaded") }
        await second.activate(second.tabs[0])
        guard case .markdown = second.active?.kind else { Issue.record("expected the tab to load"); return }
    }
}

/// Regression: the file pane once collapsed into a thin strip because the detail content (header + text) was two
/// siblings inside an HSplitView, which made each its own split pane.
@MainActor
@Suite(.serialized, .serialUI, .enabled(if: ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] != nil))
struct RemoteFileWindowLayoutTests {
    private func find<V: NSView>(_ type: V.Type, in view: NSView) -> V? {
        if let v = view as? V { return v }
        for s in view.subviews { if let f = find(type, in: s) { return f } }
        return nil
    }

    @Test func theFilePaneFillsTheWindow() async throws {
        _ = NSApplication.shared
        let cfg = ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"]!
        let dir = NSTemporaryDirectory() + "tmacs-layout-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try String(repeating: "line of code\n", count: 5000).write(toFile: dir + "/code.txt", atomically: true, encoding: .utf8)
        try "# Doc\n\ntext\n".write(toFile: dir + "/doc.md", atomically: true, encoding: .utf8)

        let probe = SSHProbe(sshConfigPath: cfg, controlDirectory: "/tmp/tmacs-cm-lay-" + String(UUID().uuidString.prefix(6)))
        let hosting = NSHostingView(rootView: RemoteFileView(request: RemoteFileRequest(host: "tmacs-test", path: dir + "/code.txt"), probe: probe))
        let window = NSWindow(contentRect: CGRect(x: -30000, y: -30000, width: 1000, height: 680), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        var web: WKWebView?
        for _ in 0..<400 {
            WorkspaceSnapshotTests.Harness.spin(0.05)
            try await Task.sleep(for: .milliseconds(10))
            hosting.layoutSubtreeIfNeeded()
            web = find(WKWebView.self, in: hosting)
            if let w = web, ((try? await w.evaluateJavaScript("window.tmacs ? tmacs.lineCount() : 0") as? Int) ?? 0) > 100 { break }
        }
        let view = try #require(web, "the code view never appeared")
        let lineCount = try? await view.evaluateJavaScript("tmacs.lineCount()") as? Int
        #expect(lineCount == 5001)
        let frameInWindow = view.convert(view.bounds, to: nil)
        #expect(frameInWindow.height > 400, "file pane is only \(frameInWindow.height)pt tall in a 680pt window")
        #expect(frameInWindow.width > 500, "file pane is only \(frameInWindow.width)pt wide in a 1000pt window")
        // A long file must scroll inside the pane, not make the pane as tall as the file (which pushes the header out).
        #expect(frameInWindow.height <= 680, "file pane is \(frameInWindow.height)pt tall: taller than the whole window")
    }
}

@Suite struct HighlightedHTMLTests {
    @Test func escapesAndKeepsStyles() {
        #expect(HighlightedHTML.escape("a < b && c > \"d\" </script>") == "a &lt; b &amp;&amp; c &gt; \"d\" &lt;/script&gt;")
        let attributed = NSMutableAttributedString(string: "let x", attributes: [.foregroundColor: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)])
        attributed.append(NSAttributedString(string: " <1>", attributes: [.foregroundColor: NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), .font: NSFontManager.shared.convert(NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), toHaveTrait: .boldFontMask)]))
        let html = HighlightedHTML.html(from: attributed)
        #expect(html == "<span style=\"color:#FF0000;\">let x</span><span style=\"color:#0000FF;font-weight:bold;\"> &lt;1&gt;</span>")
        // Round trip: the text content of the HTML is the original text.
        #expect(HighlightedHTML.html(from: NSAttributedString(string: "plain & <b>")) == "plain &amp; &lt;b&gt;")
    }
}

@MainActor
@Suite(.serialized, .serialUI) struct CodeWebViewTests {
    final class Ready: NSObject, WKNavigationDelegate { var done = false }

    private func host(_ doc: OpenDocument, editable: Bool = true, size: CGSize = CGSize(width: 700, height: 400)) async throws -> (WKWebView, NSWindow) {
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: CodeWebView(document: doc, editable: editable))
        // WebKit throttles pages in occluded windows (~15-30 s per page in an offscreen window), so this window is on the
        // screen but practically invisible and click-through.
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 40, y: 40), size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        window.contentView = hosting
        window.orderFront(nil)
        func find(_ v: NSView) -> WKWebView? { (v as? WKWebView) ?? v.subviews.lazy.compactMap(find).first }
        for _ in 0..<200 { WorkspaceSnapshotTests.Harness.spin(0.05); hosting.layoutSubtreeIfNeeded(); if find(hosting) != nil { break } }
        let view = try #require(find(hosting))

        // The page announces itself when its script has run; the content follows.
        for _ in 0..<3000 {
            WorkspaceSnapshotTests.Harness.spin(0.05); try? await Task.sleep(for: .milliseconds(10))
            let count = (try? await view.evaluateJavaScript("window.tmacs ? tmacs.lineCount() : -1")) as? Int ?? -1
            if count > 0 { break }
        }
        return (view, window)
    }

    private func js(_ view: WKWebView, _ script: String) async -> Any? { try? await view.evaluateJavaScript(script) }

    private func doc(_ text: String, path: String = "/x/main.swift") -> OpenDocument {
        let d = OpenDocument(path: path)
        d.kind = .text
        d.language = SyntaxLanguage.name(forPath: path)
        d.adopt(text: text, encoding: TextEncoding(), version: RemoteFileVersion(size: Int64(text.utf8.count), modified: 1))
        d.isEditing = true
        return d
    }

    private func pump(_ seconds: Double) async { WorkspaceSnapshotTests.Harness.spin(seconds); try? await Task.sleep(for: .milliseconds(10)) }

    /// The text layer is laid out, not transparent, and its colour contrasts with the page background (WebKit's own
    /// snapshots do not work for offscreen test windows, so this checks what the browser computed).
    private func expectReadable(_ view: WKWebView, label: String = "", sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let info = await js(view, """
        (function () {
          function rgb(s) { var m = /rgba?\\((\\d+),\\s*(\\d+),\\s*(\\d+)/.exec(s); return m ? [+m[1], +m[2], +m[3]] : null; }
          function lum(c) { return [0.2126, 0.7152, 0.0722].reduce(function (a, k, i) { var v = c[i] / 255; return a + k * (v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4)); }, 0); }
          var code = document.getElementById('code'), under = document.getElementById('under');
          var fg = rgb(getComputedStyle(code).color), bg = rgb(getComputedStyle(document.body).backgroundColor);
          var r = code.getBoundingClientRect();
          var colours = {}; var spans = code.querySelectorAll('span'); for (var i = 0; i < spans.length; i++) colours[rgb(getComputedStyle(spans[i]).color)] = 1;
          var worst = 99; var all = [fg].concat(Object.keys(colours).map(function (k) { return k.split(',').map(Number); }));
          all.forEach(function (c) { if (!c || !bg) return; var a = lum(c), b = lum(bg); var ratio = (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05); if (ratio < worst) worst = ratio; });
          return { width: r.width, height: r.height, opacity: getComputedStyle(under).opacity, visibility: getComputedStyle(under).visibility, display: getComputedStyle(under).display, worstContrast: worst, textLength: code.textContent.length };
        })()
        """) as? [String: Any]
        let i = try #require(info, "no layout info \(label)", sourceLocation: sourceLocation)
        #expect((i["width"] as? Double ?? 0) > 100 && (i["height"] as? Double ?? 0) > 10, "\(label) text layer has no size: \(i)", sourceLocation: sourceLocation)
        #expect(i["opacity"] as? String == "1" && i["visibility"] as? String == "visible" && i["display"] as? String != "none", "\(label) text layer is hidden: \(i)", sourceLocation: sourceLocation)
        #expect((i["worstContrast"] as? Double ?? 0) >= 4.4, "\(label) text contrast \(i["worstContrast"] ?? "?") is too low", sourceLocation: sourceLocation)
        #expect((i["textLength"] as? Int ?? 0) > 5, "\(label) no text", sourceLocation: sourceLocation)
    }

    // WebKit throttles pages in occluded (offscreen) windows, so each hosted page costs ~30 s here: the checks are grouped
    // into two tests that each reuse one page.

    @Test func viewerShowsReadableColouredTextSafelyForAnyContent() async throws {
        let p = Preferences.shared
        let saved = p.themeName
        defer { p.themeName = saved }
        p.themeName = "TMacs Dark"
        let d = doc("let a = 1 // one\nfunc f() { return \"s\" }\n\nprint(a)\n")
        let (view, window) = try await host(d, editable: false)
        defer { window.orderOut(nil) }

        // Text, line numbers, colours.
        #expect(await js(view, "tmacs.text()") as? String == d.text)
        #expect(await js(view, "tmacs.lineCount()") as? Int == 5)
        #expect(await js(view, "document.getElementById('gut').textContent") as? String == "1\n2\n3\n4\n5")
        #expect(await js(view, "document.getElementById('ta').readOnly") as? Bool == true)
        var spans = 0
        for _ in 0..<80 { await pump(0.1); spans = (await js(view, "document.querySelectorAll('#code span').length") as? Int) ?? 0; if spans >= 3 { break } }
        #expect(spans >= 3, "no syntax colour spans arrived")
        #expect(await js(view, "document.getElementById('code').textContent") as? String == d.text + "\n")
        try await expectReadable(view)

        // File text can never become markup or script.
        let hostile = "</script><script>window.pwned = 1</script>\n<b id=evil>x</b> &amp; <img src=x onerror=\"window.pwned = 2\">\n"
        d.language = "xml"
        d.adopt(text: hostile, encoding: TextEncoding(), version: RemoteFileVersion(size: 1, modified: 2))
        for _ in 0..<60 { await pump(0.1); if (await js(view, "tmacs.text()") as? String) == hostile { break } }
        for _ in 0..<20 { await pump(0.1) }
        #expect(await js(view, "tmacs.text()") as? String == hostile)
        #expect(await js(view, "typeof window.pwned") as? String == "undefined")
        let noEvil = await js(view, "document.getElementById('evil') === null") as? Bool
        #expect(noEvil == true)
        #expect(await js(view, "document.getElementById('code').textContent") as? String == hostile + "\n")

        // A long file scrolls inside the page, line numbers following, and a requested line is selected and shown.
        let long = (1...3000).map { "row \($0) " + String(repeating: "x", count: 150) + "\n" }.joined()
        d.language = nil
        d.revealLine = 1500
        d.adopt(text: long, encoding: TextEncoding(), version: RemoteFileVersion(size: 2, modified: 3))
        for _ in 0..<80 { await pump(0.1); if (await js(view, "tmacs.lineCount()") as? Int) == 3001 { break } }
        #expect(await js(view, "tmacs.lineCount()") as? Int == 3001)
        for _ in 0..<40 { await pump(0.1); if ((await js(view, "document.getElementById('ta').scrollTop") as? Double) ?? 0) > 1000 { break } }
        let selected = await js(view, "var t = document.getElementById('ta'); t.value.substring(t.selectionStart, t.selectionEnd).split(' ')[0] + ' ' + t.value.substring(t.selectionStart, t.selectionEnd).split(' ')[1]") as? String
        #expect(selected == "row 1500", "selected \(String(describing: selected))")
        #expect(((await js(view, "document.getElementById('gut').scrollTop") as? Double) ?? 0) > 1000, "line numbers did not follow the scroll")

        // A black, a light and a mid-dark theme keep the text readable (the page is rebuilt for each; all themes' colours
        // are covered by the contrast tests on the palette).
        d.revealLine = nil
        d.adopt(text: "let value = 42 // theme check\nfunc f() -> Int { return value }\n", encoding: TextEncoding(), version: RemoteFileVersion(size: 3, modified: 4))
        d.language = "swift"
        for theme in TerminalTheme.all.filter({ ["TMacs Dark", "Solarized Light", "Nord"].contains($0.id) }) {
            p.themeName = theme.id
            var ready = false
            for _ in 0..<150 {
                await pump(0.1)
                let text = await js(view, "window.tmacs ? tmacs.text() : ''") as? String
                let spans = (await js(view, "document.querySelectorAll('#code span').length") as? Int) ?? 0
                if text == d.text, spans >= 2 { ready = true; break }
            }
            #expect(ready, "\(theme.id): the page did not show the text")
            try await expectReadable(view, label: theme.id)
        }
    }

    @Test func editorTypingIndentingAndFollowingOutsideChanges() async throws {
        let d = doc("let a = 1\n")
        let (view, window) = try await host(d)
        defer { window.orderOut(nil) }
        #expect(await js(view, "document.getElementById('ta').readOnly") as? Bool == false)

        // Typing goes through the page's own insertion path (focus, caret at the end, insert) and reaches the document.
        _ = await js(view, "var t = document.getElementById('ta'); t.focus(); t.setSelectionRange(t.value.length, t.value.length); document.execCommand('insertText', false, 'let b = 2\\n'); 1")
        for _ in 0..<40 where d.text == "let a = 1\n" { await pump(0.05) }
        #expect(d.text == "let a = 1\nlet b = 2\n" && d.isDirty)
        #expect(await js(view, "document.getElementById('gut').textContent") as? String == "1\n2\n3")
        #expect(await js(view, "document.getElementById('code').textContent") as? String == d.text + "\n")

        // Enter keeps the indent; Tab inserts spaces to the next stop; Shift-Tab takes four back.
        d.adopt(text: "func f() {\n    call(", encoding: TextEncoding(), version: RemoteFileVersion(size: 4, modified: 5))
        for _ in 0..<60 { await pump(0.1); if (await js(view, "tmacs.text()") as? String) == d.text { break } }
        func key(_ k: String, shift: Bool = false) async {
            _ = await js(view, "var t = document.getElementById('ta'); t.focus(); t.dispatchEvent(new KeyboardEvent('keydown', {key: '\(k)', shiftKey: \(shift), bubbles: true, cancelable: true})); 1")
            await pump(0.3)
        }
        _ = await js(view, "var t = document.getElementById('ta'); t.focus(); t.setSelectionRange(t.value.length, t.value.length); 1")
        await key("Enter")
        #expect(d.text == "func f() {\n    call(\n    ", "got \(d.text.debugDescription)")
        await key("Tab")
        #expect(d.text.hasSuffix("call(\n        "), "got \(d.text.debugDescription)")
        await key("Tab", shift: true)
        #expect(d.text.hasSuffix("call(\n    "), "got \(d.text.debugDescription)")

        // Outside changes (reload, revert) replace the page's text; editing can be switched off and on.
        d.adopt(text: "reloaded from the server\nsecond\n", encoding: TextEncoding(), version: RemoteFileVersion(size: 31, modified: 6))
        for _ in 0..<60 { await pump(0.1); if (await js(view, "tmacs.text()") as? String) == d.text { break } }
        #expect(await js(view, "tmacs.text()") as? String == "reloaded from the server\nsecond\n")
        #expect(await js(view, "tmacs.lineCount()") as? Int == 3)
        #expect(await js(view, "document.getElementById('ta').readOnly") as? Bool == false)
    }
}

@MainActor
@Suite(.serialized, .serialUI, .enabled(if: ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] != nil))
struct MarkdownSourceModeTests {
    private func find<V: NSView>(_ type: V.Type, in view: NSView) -> V? {
        if let v = view as? V { return v }
        for s in view.subviews { if let f = find(type, in: s) { return f } }
        return nil
    }

    @Test func switchingToSourceShowsTheTextAndKeepsTheHeader() async throws {
        _ = NSApplication.shared
        let cfg = ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"]!
        let dir = NSTemporaryDirectory() + "tmacs-src-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let md = "# Title\n\n" + (1...400).map { "Paragraph number \($0) with some **bold** words.\n" }.joined(separator: "\n")
        try md.write(toFile: dir + "/long.md", atomically: true, encoding: .utf8)

        let probe = SSHProbe(sshConfigPath: cfg, controlDirectory: "/tmp/tmacs-cm-src-" + String(UUID().uuidString.prefix(6)))
        let model = RemoteViewerModel(host: "tmacs-test", files: RemoteFiles(host: "tmacs-test", probe: probe), defaults: UserDefaults(suiteName: "tmacs-src-" + UUID().uuidString)!)
        let request = RemoteFileRequest(host: "tmacs-test", path: dir + "/long.md")
        let hosting = NSHostingView(rootView: RemoteFileView(request: request, model: model))
        let window = NSWindow(contentRect: CGRect(x: -30000, y: -30000, width: 1000, height: 680), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        func pump(_ n: Int, until cond: () -> Bool) async {
            for _ in 0..<n {
                WorkspaceSnapshotTests.Harness.spin(0.05); try? await Task.sleep(for: .milliseconds(10)); hosting.layoutSubtreeIfNeeded()
                if cond() { return }
            }
        }
        await pump(300) { model.active?.text.hasPrefix("# Title") == true }
        #expect(model.active?.text.hasPrefix("# Title") == true)
        await pump(60) { find(NSSegmentedControl.self, in: hosting) != nil }
        let picker = find(NSSegmentedControl.self, in: hosting)
        #expect(picker != nil, "Preview/Source picker should be visible in preview mode")

        model.markdownMode = .source
        await pump(200) { find(WKWebView.self, in: hosting) != nil }
        let tv = try #require(find(WKWebView.self, in: hosting), "no source view after switching to Source")
        var shown = ""
        for _ in 0..<100 {
            shown = (try? await tv.evaluateJavaScript("window.tmacs ? tmacs.text() : ''") as? String) ?? ""
            if shown.hasPrefix("# Title") { break }
            WorkspaceSnapshotTests.Harness.spin(0.05); try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(shown.hasPrefix("# Title"), "the source view is empty: \(shown.prefix(20))")
        let frame = tv.convert(tv.bounds, to: nil)
        #expect(frame.height > 300 && frame.height <= 680, "source pane height \(frame.height)")
        #expect(find(NSSegmentedControl.self, in: hosting) != nil, "the header buttons vanished in Source mode")
        let picker2 = find(NSSegmentedControl.self, in: hosting)
        let pickerFrame = picker2.map { $0.convert($0.bounds, to: nil) }
        #expect((pickerFrame?.minY ?? -1) >= 0 && (pickerFrame?.maxY ?? 9999) <= 700, "picker is outside the window: \(String(describing: pickerFrame))")
    }
}

/// Clicking tree rows must open files and folders (rows used to open only from the context menu).
@MainActor
@Suite(.serialized, .serialUI, .enabled(if: ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] != nil))
struct TreeClickTests {
    private func rowViews(in view: NSView) -> [NSView] {
        var found: [NSView] = []
        func walk(_ v: NSView) { if String(describing: type(of: v)).contains("ListTableRowView") { found.append(v) }; v.subviews.forEach(walk) }
        walk(view)
        return found.sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }   // top row first (window coordinates grow upward)
    }

    private func click(_ window: NSWindow, at point: NSPoint, count: Int = 1) async {
        func send(_ type: NSEvent.EventType) {
            if let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1) { NSApp.sendEvent(e) }
        }
        send(.mouseMoved); WorkspaceSnapshotTests.Harness.spin(0.1)
        send(.leftMouseDown); WorkspaceSnapshotTests.Harness.spin(0.1)
        send(.leftMouseUp); WorkspaceSnapshotTests.Harness.spin(0.2)
    }

    @Test func clickingRowsOpensFilesAndFolders() async throws {
        _ = NSApplication.shared
        let cfg = ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"]!
        let dir = NSTemporaryDirectory() + "tmacs-click-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: dir + "/folder", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try "hello\n".write(toFile: dir + "/notes.txt", atomically: true, encoding: .utf8)
        try "x = 1\n".write(toFile: dir + "/folder/inner.py", atomically: true, encoding: .utf8)

        let probe = SSHProbe(sshConfigPath: cfg, controlDirectory: "/tmp/tmacs-cm-click-" + String(UUID().uuidString.prefix(6)))
        let model = RemoteViewerModel(host: "tmacs-test", files: RemoteFiles(host: "tmacs-test", probe: probe), defaults: UserDefaults(suiteName: "tmacs-click-" + UUID().uuidString)!)
        let hosting = NSHostingView(rootView: RemoteFileView(request: RemoteFileRequest(host: "tmacs-test", path: dir), model: model))
        let window = NSWindow(contentRect: CGRect(x: -30000, y: -30000, width: 1000, height: 680), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.animationBehavior = .none
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        func pump(_ n: Int, until cond: () -> Bool) async {
            for _ in 0..<n { WorkspaceSnapshotTests.Harness.spin(0.05); try? await Task.sleep(for: .milliseconds(10)); hosting.layoutSubtreeIfNeeded(); if cond() { return } }
        }
        func center(of row: NSView) -> NSPoint {
            let r = row.convert(row.bounds, to: nil)
            return NSPoint(x: r.minX + 90, y: r.midY)
        }
        await pump(300) { model.rows.count == 2 && rowViews(in: hosting).count >= 2 }
        let rows = rowViews(in: hosting)
        #expect(rows.count >= 2 && model.rows.map(\.entry.name) == ["folder", "notes.txt"])

        // A click on a file row opens it.
        await click(window, at: center(of: rows[1]))
        await pump(200) { model.active?.name == "notes.txt" }
        #expect(model.active?.name == "notes.txt", "clicking the file row did not open it")

        // A click on a folder row expands it, and a click on the file inside opens that.
        await click(window, at: center(of: rowViews(in: hosting)[0]))
        await pump(200) { model.rows.contains { $0.entry.name == "inner.py" } && rowViews(in: hosting).count >= 3 }
        #expect(model.rows.contains { $0.entry.name == "inner.py" }, "clicking the folder row did not expand it")
        let inner = rowViews(in: hosting)
        #expect(inner.count >= 3)
        await click(window, at: center(of: inner[1]))
        await pump(200) { model.active?.name == "inner.py" && model.active?.language != nil }
        #expect(model.active?.name == "inner.py" && model.active?.language == "python")
    }
}
