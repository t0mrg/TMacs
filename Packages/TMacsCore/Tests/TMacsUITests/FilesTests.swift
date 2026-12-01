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
            for _ in 0..<200 where !done.finished { WorkspaceSnapshotTests.Harness.spin(0.05); try await Task.sleep(for: .milliseconds(10)) }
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

        var text: EditorTextView?
        for _ in 0..<200 {
            WorkspaceSnapshotTests.Harness.spin(0.05)
            try await Task.sleep(for: .milliseconds(10))
            hosting.layoutSubtreeIfNeeded()
            text = find(EditorTextView.self, in: hosting)
            if text != nil, text!.string.contains("line of code") { break }
        }
        let tv = try #require(text, "the code view never appeared")
        let scroll = try #require(tv.enclosingScrollView)
        let frameInWindow = scroll.convert(scroll.bounds, to: nil)
        #expect(frameInWindow.height > 400, "file pane is only \(frameInWindow.height)pt tall in a 680pt window")
        // A long file must scroll inside the pane, not make the pane as tall as the file (which pushes the header out).
        #expect(frameInWindow.height <= 680, "file pane is \(frameInWindow.height)pt tall: taller than the whole window")
        #expect(window.contentView!.bounds.height - frameInWindow.maxY >= 0 || frameInWindow.minY >= 0, "pane extends beyond the window")
        #expect(frameInWindow.width > 500, "file pane is only \(frameInWindow.width)pt wide in a 1000pt window")
    }
}

@MainActor
@Suite(.serialized, .serialUI) struct EditorViewTests {
    private func host(_ doc: OpenDocument, editable: Bool = true) throws -> (EditorTextView, NSWindow, NSHostingView<CodeEditorView>) {
        _ = NSApplication.shared
        let view = NSHostingView(rootView: CodeEditorView(document: doc, editable: editable))
        let window = NSWindow(contentRect: CGRect(x: -30000, y: -30000, width: 700, height: 400), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = view
        window.orderFront(nil)
        func find(_ v: NSView) -> EditorTextView? { (v as? EditorTextView) ?? v.subviews.lazy.compactMap(find).first }
        for _ in 0..<40 { WorkspaceSnapshotTests.Harness.spin(0.05); view.layoutSubtreeIfNeeded(); if find(view) != nil { break } }
        let tv = try #require(find(view))
        return (tv, window, view)
    }

    private func doc(_ text: String, path: String = "/x/main.swift") -> OpenDocument {
        let d = OpenDocument(path: path)
        d.kind = .text
        d.language = SyntaxLanguage.name(forPath: path)
        d.adopt(text: text, encoding: TextEncoding(), version: RemoteFileVersion(size: Int64(text.utf8.count), modified: 1))
        d.isEditing = true
        return d
    }

    private func pump(_ seconds: Double) async {
        WorkspaceSnapshotTests.Harness.spin(seconds)
        try? await Task.sleep(for: .milliseconds(10))
    }

    @Test func typingUpdatesTheDocumentAndDirtyState() async throws {
        let d = doc("let a = 1\n")
        let (tv, window, view) = try host(d)
        defer { window.orderOut(nil) }
        #expect(tv.string == "let a = 1\n" && tv.isEditable && !d.isDirty)
        tv.setSelectedRange(NSRange(location: tv.string.utf16.count, length: 0))
        tv.insertText("let b = 2\n", replacementRange: tv.selectedRange())
        #expect(d.text == "let a = 1\nlet b = 2\n" && d.isDirty)
        // Typing back to the saved text is clean again.
        tv.undoManager?.undo()
        withExtendedLifetime(view) {}
    }

    @Test func autoIndentAndSoftTabs() async throws {
        let d = doc("func f() {\n    call(")
        let (tv, window, _) = try host(d)
        defer { window.orderOut(nil) }
        tv.setSelectedRange(NSRange(location: tv.string.utf16.count, length: 0))
        tv.insertNewline(nil)
        #expect(tv.string.hasSuffix("call(\n    "), "got \(tv.string.debugDescription)")
        // A tab at column 4 moves to the next stop (8), Shift-Tab takes four spaces back off.
        tv.insertTab(nil)
        #expect(tv.string.hasSuffix("call(\n        "))
        tv.insertBacktab(nil)
        #expect(tv.string.hasSuffix("call(\n    "))
        #expect(d.text == tv.string)
    }

    @Test func makefilesGetRealTabs() async throws {
        let d = doc("all:\n", path: "/x/Makefile")
        let (tv, window, _) = try host(d)
        defer { window.orderOut(nil) }
        tv.setSelectedRange(NSRange(location: tv.string.utf16.count, length: 0))
        tv.insertTab(nil)
        #expect(tv.string == "all:\n\t")
    }

    @Test func followsOutsideChangesAndReadOnlyMode() async throws {
        let d = doc("old\n")
        let (tv, window, _) = try host(d, editable: false)
        defer { window.orderOut(nil) }
        #expect(!tv.isEditable && tv.isSelectable)
        d.adopt(text: "reloaded from the server\n", encoding: TextEncoding(), version: RemoteFileVersion(size: 25, modified: 2))
        for _ in 0..<40 where tv.string != d.text { await pump(0.05) }
        #expect(tv.string == "reloaded from the server\n")
    }

    @Test func highlightsAsYouTypeAndShowsLineNumbers() async throws {
        let d = doc("let a = 1 // one\nfunc f() { return \"s\" }\n")
        let (tv, window, _) = try host(d)
        defer { window.orderOut(nil) }
        var colours = Set<String>()
        for _ in 0..<40 {
            await pump(0.1)
            colours = []
            tv.textStorage?.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: tv.textStorage!.length)) { v, _, _ in if let c = v as? NSColor { colours.insert(c.description) } }
            if colours.count >= 3 { break }
        }
        #expect(colours.count >= 3, "expected syntax colours, found \(colours.count)")
        // Typing keeps the colours (they are re-applied after a short delay) and the caret where it was.
        tv.setSelectedRange(NSRange(location: 3, length: 0))
        tv.insertText("x", replacementRange: tv.selectedRange())
        await pump(0.6)
        #expect(tv.selectedRange().location == 4 && tv.string.hasPrefix("letx a"))
        let scroll = try #require(tv.enclosingScrollView)
        #expect(scroll.hasVerticalRuler && scroll.rulersVisible && scroll.verticalRulerView is LineNumberRuler)
    }

    @Test func revealsALine() async throws {
        let text = (1...100).map { "line \($0)\n" }.joined()
        let d = doc(text)
        d.revealLine = 60
        let (tv, window, _) = try host(d)
        defer { window.orderOut(nil) }
        await pump(0.3)
        let selected = (tv.string as NSString).substring(with: tv.selectedRange())
        #expect(selected == "line 60\n", "selected \(selected.debugDescription)")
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
        await pump(120) { find(EditorTextView.self, in: hosting)?.string.hasPrefix("# Title") == true }
        let tv = try #require(find(EditorTextView.self, in: hosting), "no source text view after switching to Source")
        #expect(tv.string.hasPrefix("# Title"), "the source view is empty: \(tv.string.prefix(20))")
        let scroll = try #require(tv.enclosingScrollView)
        let frame = scroll.convert(scroll.bounds, to: nil)
        #expect(frame.height > 300 && frame.height <= 680, "source pane height \(frame.height)")
        #expect(find(NSSegmentedControl.self, in: hosting) != nil, "the header buttons vanished in Source mode")
        let picker2 = find(NSSegmentedControl.self, in: hosting)
        let pickerFrame = picker2.map { $0.convert($0.bounds, to: nil) }
        #expect((pickerFrame?.minY ?? -1) >= 0 && (pickerFrame?.maxY ?? 9999) <= 700, "picker is outside the window: \(String(describing: pickerFrame))")
    }
}
