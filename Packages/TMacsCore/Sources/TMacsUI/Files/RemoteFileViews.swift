import AppKit
import Highlightr
import SwiftUI
import TMacsCore
import WebKit

/// The remote file window: directory list on the left, the file on the right.
public struct RemoteFileView: View {
    @State private var model: RemoteViewerModel
    private let request: RemoteFileRequest
    @State private var pathText = ""

    public init(request: RemoteFileRequest, probe: SSHProbe) {
        self.request = request
        _model = State(initialValue: RemoteViewerModel(host: request.host, files: RemoteFiles(host: request.host, probe: probe)))
    }

    public var body: some View {
        let _ = Preferences.shared.themeName
        HSplitView {
            sidebar.frame(minWidth: 230, idealWidth: 290, maxWidth: 480)
            detail.frame(minWidth: 380)
        }
        .frame(minWidth: 760, minHeight: 440)
        .navigationTitle(title)
        .task { await model.start(request) }
        .onChange(of: model.directory?.path) { _, new in if let new { pathText = new } }
    }

    private var title: String {
        if let f = model.selectedFile { return "\((f as NSString).lastPathComponent) — \(model.host)" }
        return "\(model.directory?.path ?? "Files") — \(model.host)"
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { Task { await model.goUp() } } label: { Image(systemName: "chevron.up") }
                    .help("Parent folder").disabled(model.directory?.path == "/")
                TextField("Path", text: $pathText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .onSubmit { Task { await model.start(RemoteFileRequest(host: model.host, path: pathText)) } }
                Button { Task { await model.reload() } } label: { Image(systemName: "arrow.clockwise") }.help("Reload")
                Toggle(isOn: $model.showHidden) { Image(systemName: "eye") }.toggleStyle(.button).help("Show hidden files")
            }
            .buttonStyle(.borderless)
            .padding(8)
            Divider()
            if let error = model.listingError {
                Text(error).font(.callout).foregroundStyle(.red).padding()
                Spacer()
            } else if model.isListing && model.directory == nil {
                ProgressView().padding(); Spacer()
            } else {
                List(model.visibleEntries) { entry in
                    Button { Task { await model.activate(entry) } } label: { EntryRow(entry: entry, selected: isSelected(entry)) }
                        .buttonStyle(.plain)
                }
                .listStyle(.sidebar)
            }
        }
    }

    private func isSelected(_ entry: RemoteEntry) -> Bool {
        guard let dir = model.directory?.path, let file = model.selectedFile else { return false }
        return file == (dir == "/" ? "" : dir) + "/" + entry.name
    }

    // MARK: Content

    @ViewBuilder private var detail: some View {
        switch model.content {
        case .none:
            Placeholder(symbol: "doc.text.magnifyingglass", title: "Choose a file", detail: "Markdown is rendered; code is highlighted.")
        case .loading(let path):
            VStack { ProgressView(); Text((path as NSString).lastPathComponent).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failure(let message):
            Placeholder(symbol: "exclamationmark.triangle", title: "Could not open the file", detail: message)
        case .binary(let path, let size):
            Placeholder(symbol: "doc.zipper", title: (path as NSString).lastPathComponent, detail: "Binary file, \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)). Not shown.")
        case .image(_, let image):
            ScrollView([.horizontal, .vertical]) { Image(nsImage: image).padding(16) }
        case .text(let path, let text, let language, let cut):
            FileHeader(path: path, truncatedFrom: cut) { EmptyView() }
            CodeTextView(text: text, language: language, reveal: model.revealLine)
        case .markdown(let path, let source, let cut):
            FileHeader(path: path, truncatedFrom: cut) {
                Picker("", selection: $model.markdownMode) { ForEach(RemoteViewerModel.MarkdownMode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).frame(width: 150).labelsHidden()
            }
            if model.markdownMode == .preview {
                MarkdownWebView(markdown: source, images: model.inlineImages, theme: Preferences.shared.theme) { link in Task { await model.follow(link: link) } }
            } else {
                CodeTextView(text: source, language: "markdown", reveal: model.revealLine)
            }
        }
    }
}

private struct EntryRow: View {
    let entry: RemoteEntry
    let selected: Bool
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: entry.kind == .directory ? "folder.fill" : RemoteViewerModel.markdownExtensions.contains(PathReference.fileExtension(of: entry.name)) ? "doc.richtext" : "doc")
                .foregroundStyle(entry.kind == .directory ? Color.accentColor : Color.secondary).frame(width: 18)
            Text(entry.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            if entry.kind == .file { Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)).font(.caption).foregroundStyle(.tertiary) }
        }
        .padding(.vertical, 2).padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 5).fill(selected ? Color.accentColor.opacity(0.22) : .clear))
        .contentShape(Rectangle())
    }
}

private struct FileHeader<Trailing: View>: View {
    let path: String
    let truncatedFrom: Int64?
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack {
            Text(path).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.head).textSelection(.enabled)
            Spacer()
            if let total = truncatedFrom {
                Label("First \(ByteCountFormatter.string(fromByteCount: Int64(RemoteViewerModel.textLimit), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))", systemImage: "scissors")
                    .font(.caption).foregroundStyle(.orange)
            }
            trailing()
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        Divider()
    }
}

private struct Placeholder: View {
    let symbol: String, title: String, detail: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 34)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
        }
        .padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Markdown

/// Renders Markdown in a WKWebView with JavaScript off. Relative links are reported through `onLink`.
struct MarkdownWebView: NSViewRepresentable {
    let markdown: String
    let images: [String: String]
    let theme: TerminalTheme
    let onLink: (String) -> Void

    /// Relative links resolve against a base this many directories deep, so `..` can be told apart from "stay".
    static let baseDepth = 12
    static var baseURL: URL { URL(string: "tmacs-remote://doc/" + String(repeating: "_tmacs_/", count: baseDepth))! }

    func makeCoordinator() -> Coordinator { Coordinator(onLink: onLink) }

    /// The `tmacs-remote` scheme must be registered with WebKit: otherwise a document whose base URL uses it makes
    /// macOS look for an application to open the URL ("There is no application set to open the URL ...").
    static func makeConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(PrivateSchemeHandler(), forURLScheme: "tmacs-remote")
        return configuration
    }

    final class PrivateSchemeHandler: NSObject, WKURLSchemeHandler {
        func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) { urlSchemeTask.didFailWithError(URLError(.resourceUnavailable)) }
        func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
    }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: Self.makeConfiguration())
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.onLink = onLink
        let html = MarkdownImages.inline(MarkdownRenderer.page(from: markdown, theme: theme), images: images)
        guard html != context.coordinator.lastHTML else { return }
        context.coordinator.lastHTML = html
        view.loadHTMLString(html, baseURL: Self.baseURL)
    }

    /// Turns the resolved URL of a clicked relative link back into the path the author wrote.
    static func relativeLink(from url: URL) -> String? {
        guard url.scheme == "tmacs-remote" else { return nil }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var kept = 0
        while kept < parts.count, kept < baseDepth, parts[kept] == "_tmacs_" { kept += 1 }
        let ups = baseDepth - kept
        let rest = parts.dropFirst(kept).joined(separator: "/")
        var link = String(repeating: "../", count: ups) + rest
        if let fragment = url.fragment { link += "#" + fragment }
        return link
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var onLink: (String) -> Void
        var lastHTML = ""
        init(onLink: @escaping (String) -> Void) { self.onLink = onLink }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
            preferences.allowsContentJavaScript = false
            guard navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url else { decisionHandler(.allow, preferences); return }
            if let link = MarkdownWebView.relativeLink(from: url) { onLink(link) }
            else if ["http", "https", "mailto"].contains(url.scheme ?? "") { NSWorkspace.shared.open(url) }
            decisionHandler(.cancel, preferences)
        }
    }
}

// MARK: Code

/// Read-only, selectable, syntax-highlighted text.
struct CodeTextView: NSViewRepresentable {
    let text: String
    let language: String?
    let reveal: Int?

    static let highlightLimit = 250_000

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasHorizontalScroller = true
        if let tv = scroll.documentView as? NSTextView {
            tv.isEditable = false
            tv.isSelectable = true
            tv.isRichText = true
            tv.usesFindBar = true
            tv.isIncrementalSearchingEnabled = true
            tv.textContainerInset = NSSize(width: 12, height: 10)
            tv.isHorizontallyResizable = true
            tv.textContainer?.widthTracksTextView = false
            tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        let key = "\(text.hashValue)|\(language ?? "")|\(Preferences.shared.themeName)|\(Preferences.shared.fontName)|\(Preferences.shared.fontSize)"
        if context.coordinator.key != key {
            context.coordinator.key = key
            let theme = Preferences.shared.theme
            let font = Theme.font
            let attributed = Self.highlighted(text, language: language, dark: theme.isDark, font: font)
            tv.textStorage?.setAttributedString(attributed.string)
            tv.backgroundColor = attributed.background ?? theme.backgroundColor
            scroll.backgroundColor = tv.backgroundColor
            tv.insertionPointColor = theme.foregroundColor
            context.coordinator.revealed = false
        }
        if let line = reveal, !context.coordinator.revealed {
            context.coordinator.revealed = true
            Self.scroll(tv, toLine: line)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var key = ""; var revealed = false }

    static func highlighted(_ text: String, language: String?, dark: Bool, font: NSFont) -> (string: NSAttributedString, background: NSColor?) {
        let plain = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: Preferences.shared.theme.foregroundColor])
        guard let language, text.utf8.count <= highlightLimit, let h = Highlightr() else { return (plain, nil) }
        h.setTheme(to: dark ? "atom-one-dark" : "atom-one-light")
        h.theme.setCodeFont(font)
        guard let result = h.highlight(text, as: language, fastRender: true) else { return (plain, nil) }
        return (result, h.theme.themeBackgroundColor)
    }

    /// Selects and shows a 1-based line.
    static func scroll(_ tv: NSTextView, toLine line: Int) {
        let ns = tv.string as NSString
        var index = 0, current = 1
        while current < line, index < ns.length {
            let r = ns.lineRange(for: NSRange(location: index, length: 0))
            index = NSMaxRange(r); current += 1
        }
        guard index <= ns.length else { return }
        let range = ns.lineRange(for: NSRange(location: min(index, max(ns.length - 1, 0)), length: 0))
        tv.setSelectedRange(range)
        tv.scrollRangeToVisible(range)
        tv.showFindIndicator(for: range)
    }
}
