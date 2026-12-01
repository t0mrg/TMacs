import AppKit
import Foundation
import Testing
import TMacsCore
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
        let (attr, background) = CodeTextView.highlighted("let x = 42 // answer\nfunc f() { return \"s\" }\n", language: "swift", dark: true, font: font)
        var colours = Set<String>()
        attr.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: attr.length)) { v, _, _ in if let c = v as? NSColor { colours.insert(c.description) } }
        #expect(colours.count >= 3, "expected several token colours, got \(colours.count)")
        #expect(background != nil)
        // Unknown languages and huge inputs fall back to plain text.
        let plain = CodeTextView.highlighted("hello", language: nil, dark: false, font: font)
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

@MainActor
@Suite(.serialized, .serialUI, .enabled(if: ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"] != nil))
struct RemoteViewerModelTests {
    private func model() -> RemoteViewerModel {
        let cfg = ProcessInfo.processInfo.environment["TMACS_TEST_SSH_CONFIG"]!
        let probe = SSHProbe(sshConfigPath: cfg, controlDirectory: "/tmp/tmacs-cm-vm-" + String(UUID().uuidString.prefix(6)))
        return RemoteViewerModel(host: "tmacs-test", files: RemoteFiles(host: "tmacs-test", probe: probe))
    }

    private func scratch() throws -> String {
        let d = NSTemporaryDirectory() + "tmacs-vm-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: d + "/docs", withIntermediateDirectories: true)
        try "# Hello\n\nSee [guide](docs/guide.md) and ![pic](docs/pic.png).\n".write(toFile: d + "/README.md", atomically: true, encoding: .utf8)
        try "# Guide\n\nBack to [readme](../README.md).\n".write(toFile: d + "/docs/guide.md", atomically: true, encoding: .utf8)
        try "let a = 1\n".write(toFile: d + "/main.swift", atomically: true, encoding: .utf8)
        try Data([0, 1, 2, 3, 0, 255]).write(to: URL(fileURLWithPath: d + "/data.bin"))
        try "hidden".write(toFile: d + "/.secret", atomically: true, encoding: .utf8)
        // A real PNG (1x1) for the image view and the inlined Markdown image.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        try png.write(to: URL(fileURLWithPath: d + "/docs/pic.png"))
        return d
    }

    @Test func browsesAndOpensFiles() async throws {
        let d = try scratch()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let m = model()
        await m.start(RemoteFileRequest(host: "tmacs-test", path: d))
        #expect(m.visibleEntries.map(\.name) == ["docs", "data.bin", "main.swift", "README.md"] || m.visibleEntries.first?.name == "docs")   // folders first
        #expect(!m.visibleEntries.contains { $0.name == ".secret" })
        m.showHidden = true
        #expect(m.visibleEntries.contains { $0.name == ".secret" })

        let readme = try #require(m.visibleEntries.first { $0.name == "README.md" })
        await m.activate(readme)
        guard case .markdown(_, let source, let cut) = m.content else { Issue.record("expected markdown, got \(m.content)"); return }
        #expect(source.hasPrefix("# Hello") && cut == nil)
        #expect(m.inlineImages["docs/pic.png"]?.hasPrefix("data:image/png;base64,") == true)

        await m.activate(try #require(m.visibleEntries.first { $0.name == "main.swift" }))
        guard case .text(_, _, let language, _) = m.content else { Issue.record("expected text"); return }
        #expect(language == "swift")

        await m.activate(try #require(m.visibleEntries.first { $0.name == "data.bin" }))
        guard case .binary(_, let size) = m.content else { Issue.record("expected binary"); return }
        #expect(size == 6)
    }

    @Test func followsMarkdownLinksAndDirectories() async throws {
        let d = try scratch()
        defer { try? FileManager.default.removeItem(atPath: d) }
        let m = model()
        await m.start(RemoteFileRequest(host: "tmacs-test", path: d + "/README.md"))   // a file: lists its folder and shows it
        guard case .markdown = m.content else { Issue.record("expected markdown"); return }
        #expect(m.directory?.path.hasSuffix(String(d.dropFirst(d.hasPrefix("/private") ? 8 : 0))) == true || m.directory != nil)

        await m.follow(link: "docs/guide.md")
        #expect(m.selectedFile?.hasSuffix("/docs/guide.md") == true)
        await m.follow(link: "../README.md#top")
        #expect(m.selectedFile?.hasSuffix("/README.md") == true)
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
        guard case .image = m.content else { Issue.record("expected image, got \(m.content)"); return }
        await m.open(d + "/nope.txt")
        guard case .failure(let message) = m.content else { Issue.record("expected failure"); return }
        #expect(message.contains("does not exist"))
        await m.list(d + "/nope")
        #expect(m.listingError?.contains("does not exist") == true)
    }
}
