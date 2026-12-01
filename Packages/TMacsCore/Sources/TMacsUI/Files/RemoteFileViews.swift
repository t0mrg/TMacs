import AppKit
import Highlightr
import SwiftUI
import TMacsCore
import WebKit

/// Lets menu commands reach the model of the key remote file window.
struct RemoteViewerFocusKey: FocusedValueKey { typealias Value = RemoteViewerModel }
extension FocusedValues {
    var remoteViewer: RemoteViewerModel? {
        get { self[RemoteViewerFocusKey.self] }
        set { self[RemoteViewerFocusKey.self] = newValue }
    }
}

/// Menu commands for the remote file window: saving and editing.
public struct RemoteFileCommands: Commands {
    @FocusedValue(\.remoteViewer) private var viewer
    public init() {}

    public var body: some Commands {
        CommandMenu("Remote File") {
            Button("Save") { if let v = viewer, let d = v.active { Task { await v.save(d) } } }
                .keyboardShortcut("s").disabled(!(viewer?.active?.isDirty ?? false))
            Button("Revert to Saved") { if let v = viewer, let d = v.active { Task { await v.revert(d) } } }
                .disabled(viewer?.active == nil)
            Divider()
            Button(viewer?.active?.isEditing == true ? "Stop Editing" : "Edit") {
                if let v = viewer, let d = v.active { if d.isEditing { v.endEditing(d) } else { v.beginEditing(d) } }
            }
            .keyboardShortcut("e").disabled(!(viewer?.active?.canEdit ?? false))
            Button("Reload") { if let v = viewer { Task { await v.reload() } } }
                .keyboardShortcut("r", modifiers: [.command, .option]).disabled(viewer == nil)
        }
    }
}

/// The remote file window: directory list on the left; tabs, the file and (optionally) an editor on the right.
public struct RemoteFileView: View {
    @State private var model: RemoteViewerModel
    private let request: RemoteFileRequest
    @State private var pathText = ""
    @State private var closing: OpenDocument?
    @State private var selection: String?
    @State private var prompt: NamePrompt?
    @State private var promptText = ""
    @State private var deleting: FileRowTarget?
    @State private var editingPath = false

    /// What the name prompt is for.
    enum NamePrompt: Identifiable {
        case newFile(dir: String), newFolder(dir: String), rename(path: String, current: String)
        var id: String {
            switch self { case .newFile(let d): "file:\(d)"; case .newFolder(let d): "folder:\(d)"; case .rename(let p, _): "rename:\(p)" }
        }
        var title: String {
            switch self { case .newFile: "New File"; case .newFolder: "New Folder"; case .rename: "Rename" }
        }
        var message: String {
            switch self {
            case .newFile(let d): "Created in \(d)"
            case .newFolder(let d): "Created in \(d)"
            case .rename(let p, _): "Renaming \((p as NSString).lastPathComponent)"
            }
        }
        var action: String { if case .rename = self { "Rename" } else { "Create" } }
    }

    struct FileRowTarget: Identifiable { let path: String; let isDirectory: Bool; var id: String { path } }

    public init(request: RemoteFileRequest, probe: SSHProbe) {
        self.request = request
        _model = State(initialValue: RemoteViewerModel(host: request.host, files: RemoteFiles(host: request.host, probe: probe)))
    }

    /// For tests: a view driven by a model the test also holds.
    init(request: RemoteFileRequest, model: RemoteViewerModel) {
        self.request = request
        _model = State(initialValue: model)
    }

    public var body: some View {
        let _ = Preferences.shared.themeName
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 230, ideal: 300, max: 520)
        } detail: {
            detail
        }
        .frame(minWidth: 760, minHeight: 440)
        .navigationTitle(title)
        .task { await model.start(request) }
        .task { await model.watch() }
        .focusedSceneValue(\.remoteViewer, model)
        .background(WindowCloseGuard(isDirty: { model.hasUnsavedChanges }, onEdited: model.hasUnsavedChanges))
        .alert("The file changed on the server", isPresented: Binding(get: { model.active?.conflict != nil }, set: { _ in }), presenting: model.active) { doc in
            Button("Overwrite Theirs", role: .destructive) { Task { await model.save(doc, overwrite: true) } }
            Button("Load Theirs") { Task { await model.revert(doc) } }
            Button("Cancel", role: .cancel) { doc.conflict = nil }
        } message: { _ in Text("Someone (or something) changed or removed this file after you opened it. Saving now would replace their version with yours.") }
        .alert("Save changes to “\(closing?.name ?? "")”?", isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }), presenting: closing) { doc in
            Button("Save") { Task { await model.save(doc); if !doc.isDirty { await model.close(doc) } } }
            Button("Discard", role: .destructive) { Task { await model.close(doc) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Your changes will be lost if you don't save them.") }
        .alert(prompt?.title ?? "", isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } }), presenting: prompt) { p in
            TextField("Name", text: $promptText)
            Button(p.action) { Task { await perform(p, name: promptText) } }
            Button("Cancel", role: .cancel) {}
        } message: { p in Text(p.message) }
        .confirmationDialog("Delete “\(deleting.map { ($0.path as NSString).lastPathComponent } ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { t in
            Button("Delete from \(model.host)", role: .destructive) { Task { _ = await model.delete(t.path) } }
        } message: { t in Text(t.isDirectory ? "The empty folder will be removed from the server. This cannot be undone." : "The file will be removed from the server. This cannot be undone.") }
        .alert("That did not work", isPresented: Binding(get: { model.operationError != nil }, set: { if !$0 { model.operationError = nil } })) {
            Button("OK") {}
        } message: { Text(model.operationError ?? "") }
    }

    private var title: String {
        if let f = model.active { return "\(f.name)\(f.isDirty ? " — Edited" : "") — \(model.host)" }
        return "\(model.directory?.path ?? "Files") — \(model.host)"
    }

    private func perform(_ p: NamePrompt, name: String) async {
        switch p {
        case .newFile(let dir): await model.createFile(named: name, in: dir)
        case .newFolder(let dir): await model.createFolder(named: name, in: dir)
        case .rename(let path, _): await model.rename(path, to: name)
        }
    }

    private func ask(_ p: NamePrompt) {
        if case .rename(_, let current) = p { promptText = current } else { promptText = "" }
        prompt = p
    }

    // MARK: Sidebar: path, tools, filter, tree

    private var sidebar: some View {
        VStack(spacing: 0) {
            pathBar
            toolRow
            Divider()
            if let error = model.listingError {
                Text(error).font(.callout).foregroundStyle(.red).padding()
                Spacer()
            } else if model.directory == nil {
                ProgressView().padding(); Spacer()
            } else {
                tree
            }
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
                TextField("Filter", text: $model.filter).textFieldStyle(.plain)
                if !model.filter.isEmpty {
                    Button { model.filter = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
    }

    /// Clickable path segments; the pencil switches to typing a path.
    private var pathBar: some View {
        HStack(spacing: 4) {
            if editingPath {
                TextField("Path", text: $promptText)
                    .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                    .onSubmit { editingPath = false; Task { await model.setRoot(promptText) } }
                    .onExitCommand { editingPath = false }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(Array(crumbs.enumerated()), id: \.offset) { i, crumb in
                            if i > 0 { Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary) }
                            Button(crumb.name) { Task { await model.setRoot(crumb.path) } }
                                .buttonStyle(.plain).font(.system(size: 12, weight: i == crumbs.count - 1 ? .semibold : .regular))
                                .foregroundStyle(i == crumbs.count - 1 ? .primary : .secondary)
                        }
                    }
                }
            }
            Button { promptText = model.directory?.path ?? ""; editingPath.toggle() } label: { Image(systemName: editingPath ? "checkmark" : "pencil") }
                .buttonStyle(.borderless).help("Type a path")
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
    }

    private var crumbs: [(name: String, path: String)] {
        guard let path = model.directory?.path else { return [] }
        var out: [(String, String)] = [("/", "/")]
        var acc = ""
        for part in path.split(separator: "/") { acc += "/" + part; out.append((String(part), acc)) }
        return out
    }

    private var toolRow: some View {
        HStack(spacing: 10) {
            Button { Task { await model.goUp() } } label: { Image(systemName: "arrow.up") }.help("Parent folder").disabled(model.directory?.path == "/")
            Button { Task { await model.reload() } } label: { Image(systemName: "arrow.clockwise") }.help("Reload")
            Spacer()
            Button { if let d = model.directory?.path { ask(.newFile(dir: d)) } } label: { Image(systemName: "doc.badge.plus") }.help("New file here")
            Button { if let d = model.directory?.path { ask(.newFolder(dir: d)) } } label: { Image(systemName: "folder.badge.plus") }.help("New folder here")
            Toggle(isOn: $model.showHidden) { Image(systemName: model.showHidden ? "eye" : "eye.slash") }.toggleStyle(.button).help("Show hidden files")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10).padding(.bottom, 6)
    }

    private var tree: some View {
        let rows = model.rows
        return List(selection: $selection) {
            ForEach(rows) { row in
                // Rows are real Buttons (they receive clicks reliably inside a List, unlike rows that only carry gestures).
                TreeRow(row: row, selected: row.path == model.activePath || row.path == selection,
                        toggle: { Task { await model.toggle(row) } },
                        open: {
                            selection = row.path
                            Task { await model.activate(row) }
                        },
                        keep: { if !row.isDirectory { Task { await model.open(row.path, preview: false) } } })
                    .tag(row.path)
                    .contextMenu { contextMenu(for: row) }
            }
            if rows.isEmpty {
                Text(model.filter.isEmpty ? "Empty folder" : "No matches").foregroundStyle(.secondary).font(.callout)
            }
        }
        .listStyle(.sidebar)
        .onChange(of: selection) { _, new in
            guard let new, let row = model.rows.first(where: { $0.path == new }), !row.isDirectory else { return }
            Task { await model.activate(row) }
        }
        .onKeyPress(.rightArrow) { act { r in if r.isDirectory, !r.isExpanded { await model.toggle(r) } } }
        .onKeyPress(.leftArrow) { act { r in if r.isDirectory, r.isExpanded { model.collapse(r) } } }
        .onKeyPress(.return) { act { r in await model.activate(r) } }
        .onKeyPress(.space) { act { r in await model.activate(r) } }
    }

    /// Runs a keyboard action on the selected row.
    private func act(_ body: @escaping @MainActor (RemoteViewerModel.FileRow) async -> Void) -> KeyPress.Result {
        guard let s = selection, let row = model.rows.first(where: { $0.path == s }) else { return .ignored }
        Task { await body(row) }
        return .handled
    }

    @ViewBuilder private func contextMenu(for row: RemoteViewerModel.FileRow) -> some View {
        let folder = row.isDirectory ? row.path : PathReference.parentPath(of: row.path)
        if row.isDirectory {
            Button(row.isExpanded ? "Collapse" : "Expand") { Task { await model.toggle(row) } }
            Button("Set as Root") { Task { await model.setRoot(row.path) } }
        } else {
            Button("Open") { Task { await model.open(row.path, preview: true) } }
            Button("Open in New Tab") { Task { await model.open(row.path, preview: false) } }
        }
        Divider()
        Button("New File…") { ask(.newFile(dir: folder)) }
        Button("New Folder…") { ask(.newFolder(dir: folder)) }
        Divider()
        Button("Rename…") { ask(.rename(path: row.path, current: row.entry.name)) }
        Button("Delete…", role: .destructive) { deleting = FileRowTarget(path: row.path, isDirectory: row.isDirectory) }
        Divider()
        Button("Copy Path") { copy(row.path) }
        Button("Copy as host:path") { copy("\(model.host):\(row.path)") }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Detail: one view (an HSplitView turns every top-level child into its own pane)

    private var detail: some View {
        VStack(spacing: 0) {
            if !model.tabs.isEmpty { TabStrip(model: model, requestClose: { doc in if doc.isDirty { closing = doc } else { Task { await model.close(doc) } } }) }
            if let doc = model.active {
                DocumentHeader(model: model, doc: doc)
                Banners(model: model, doc: doc)
                content(doc).frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            } else {
                Placeholder(symbol: "doc.text.magnifyingglass", title: "Choose a file", detail: "Markdown is rendered; code is highlighted. Use Edit to change a file and save it back.")
            }
        }
    }

    @ViewBuilder private func content(_ doc: OpenDocument) -> some View {
        switch doc.kind {
        case .unloaded, .loading:
            VStack { ProgressView(); Text(doc.name).foregroundStyle(.secondary) }
        case .failure(let message):
            Placeholder(symbol: "exclamationmark.triangle", title: "Could not open the file", detail: message)
        case .binary(let size):
            Placeholder(symbol: "doc.zipper", title: doc.name, detail: "Binary file, \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)). Not shown.")
        case .image(let image):
            ScrollView([.horizontal, .vertical]) { Image(nsImage: image).padding(16) }
        case .text:
            CodeWebView(document: doc, editable: doc.isEditing)
        case .markdown:
            if doc.isEditing {
                HSplitView {
                    CodeWebView(document: doc, editable: true).frame(minWidth: 240)
                    MarkdownWebView(markdown: doc.text, images: model.inlineImages, theme: Preferences.shared.theme) { link in Task { await model.follow(link: link) } }.frame(minWidth: 240)
                }
            } else if model.markdownMode == .preview {
                MarkdownWebView(markdown: doc.text, images: model.inlineImages, theme: Preferences.shared.theme) { link in Task { await model.follow(link: link) } }
            } else {
                CodeWebView(document: doc, editable: false)
            }
        }
    }
}

private struct TabStrip: View {
    let model: RemoteViewerModel
    let requestClose: (OpenDocument) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(model.tabs) { doc in
                    TabLabel(doc: doc, isActive: doc.id == model.activeID, close: { requestClose(doc) })
                        .onTapGesture(count: 2) { model.keepOpen(doc) }
                        .onTapGesture { Task { await model.activate(doc) } }
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
        }
        .background(.bar)
        Divider()
    }
}

private struct TabLabel: View {
    let doc: OpenDocument
    let isActive: Bool
    let close: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Text(doc.name).font(.system(size: 12, weight: isActive ? .semibold : .regular)).italic(doc.isPreview).lineLimit(1)
            ZStack {
                if doc.isDirty && !hovering { Circle().fill(Color.accentColor).frame(width: 8, height: 8) }
                else {
                    Button(action: close) { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                        .buttonStyle(.plain).opacity(hovering || isActive ? 1 : 0)
                }
            }
            .frame(width: 14, height: 14)
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(isActive ? Color.accentColor.opacity(0.18) : (hovering ? Color.primary.opacity(0.07) : .clear)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(doc.path)
    }
}

private struct DocumentHeader: View {
    let model: RemoteViewerModel
    let doc: OpenDocument

    var body: some View {
        HStack(spacing: 10) {
            Text(doc.path).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.head).textSelection(.enabled)
            Spacer()
            if let total = doc.truncatedFrom {
                Label("First \(ByteCountFormatter.string(fromByteCount: Int64(RemoteViewerModel.textLimit), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))", systemImage: "scissors")
                    .font(.caption).foregroundStyle(.orange)
                if total <= Int64(RemoteViewerModel.fullLimit) {
                    Button("Load All") { Task { await model.loadAll(doc) } }.controlSize(.small)
                }
            }
            if doc.isTextual {
                Text(doc.encoding.label).font(.caption).foregroundStyle(.secondary)
                if case .markdown = doc.kind, !doc.isEditing {
                    Picker("", selection: Bindable(model).markdownMode) { ForEach(RemoteViewerModel.MarkdownMode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).frame(width: 150).labelsHidden()
                }
                if doc.isEditing {
                    Button("Save") { Task { await model.save(doc) } }
                        .controlSize(.small).keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!doc.isDirty || doc.isSaving)
                    Button("Done") { model.endEditing(doc) }.controlSize(.small).help("Stop editing (unsaved changes are kept)")
                } else {
                    Button("Edit") { model.beginEditing(doc) }.controlSize(.small)
                        .disabled(!doc.canEdit || (doc.version?.size ?? 0) > Int64(RemoteViewerModel.editLimit))
                        .help(doc.canEdit ? "Edit this file on the server" : "Load the whole file to edit it")
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        Divider()
    }
}

private struct Banners: View {
    let model: RemoteViewerModel
    let doc: OpenDocument

    var body: some View {
        if let notice = doc.notice {
            banner(notice, symbol: "info.circle", tint: .secondary) { Button("Dismiss") { doc.notice = nil } }
        }
        if let error = doc.saveError {
            banner(error, symbol: "xmark.octagon.fill", tint: .red) { Button("Dismiss") { doc.saveError = nil } }
        }
        if doc.changedOnServer != nil {
            banner("This file changed on the server while you have unsaved edits.", symbol: "exclamationmark.triangle.fill", tint: .orange) {
                Button("Load Theirs") { Task { await model.revert(doc) } }
                Button("Keep Mine") { model.keepMine(doc) }
            }
        }
    }

    private func banner<Actions: View>(_ text: String, symbol: String, tint: Color, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(.callout).lineLimit(2)
            Spacer()
            actions().controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(tint.opacity(0.10))
    }
}

/// Stops the window from closing (and marks it edited) while there are unsaved changes.
private struct WindowCloseGuard: NSViewRepresentable {
    let isDirty: () -> Bool
    let onEdited: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.isDirty = isDirty
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.isDocumentEdited = onEdited
            if !(window.delegate is CloseGuardProxy) {
                let proxy = CloseGuardProxy(original: window.delegate, coordinator: context.coordinator)
                context.coordinator.proxy = proxy
                window.delegate = proxy
            }
        }
    }

    final class Coordinator { var isDirty: () -> Bool = { false }; var proxy: CloseGuardProxy? }

    /// Forwards everything to SwiftUI's own window delegate except the close question.
    final class CloseGuardProxy: NSObject, NSWindowDelegate {
        weak var original: NSWindowDelegate?
        let coordinator: Coordinator
        init(original: NSWindowDelegate?, coordinator: Coordinator) { self.original = original; self.coordinator = coordinator }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            if coordinator.isDirty() {
                let alert = NSAlert()
                alert.messageText = "Close with unsaved changes?"
                alert.informativeText = "Some open files have changes that have not been saved to the server."
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Close and Discard")
                if alert.runModal() == .alertFirstButtonReturn { return false }
            }
            return original?.windowShouldClose?(sender) ?? true
        }
        override func responds(to aSelector: Selector!) -> Bool { super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false) }
        override func forwardingTarget(for aSelector: Selector!) -> Any? { original?.responds(to: aSelector) == true ? original : super.forwardingTarget(for: aSelector) }
    }
}

private struct TreeRow: View {
    let row: RemoteViewerModel.FileRow
    let selected: Bool
    let toggle: () -> Void
    let open: () -> Void
    let keep: () -> Void

    private var symbol: String {
        if row.isDirectory { return row.isExpanded ? "folder.fill" : "folder" }
        let ext = PathReference.fileExtension(of: row.entry.name)
        if RemoteViewerModel.markdownExtensions.contains(ext) { return "doc.richtext" }
        if RemoteViewerModel.imageExtensions.contains(ext) { return "photo" }
        if SyntaxLanguage.name(forPath: row.entry.name) != nil { return "chevron.left.forwardslash.chevron.right" }
        return "doc"
    }

    var body: some View {
        HStack(spacing: 4) {
            Color.clear.frame(width: CGFloat(row.depth) * 14, height: 1)
            if row.isDirectory {
                Button(action: toggle) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0)).frame(width: 14, height: 18).contentShape(Rectangle())
                }.buttonStyle(.plain)
            } else {
                Color.clear.frame(width: 14, height: 1)
            }
            Button(action: open) {
                HStack(spacing: 5) {
                    Image(systemName: symbol).foregroundStyle(row.isDirectory ? Color.accentColor : Color.secondary).frame(width: 16)
                    Text(row.entry.name).lineLimit(1).truncationMode(.middle).fontWeight(selected ? .semibold : .regular)
                    Spacer(minLength: 4)
                    if row.isLoading { ProgressView().controlSize(.mini) }
                    else if row.entry.kind == .file { Text(ByteCountFormatter.string(fromByteCount: row.entry.size, countStyle: .file)).font(.caption2).foregroundStyle(.tertiary) }
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture(count: 2).onEnded(keep))
        }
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

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WKWebView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 400, height: proposal.height ?? 300)
    }

    /// The `tmacs-remote` scheme must be registered with WebKit: otherwise a document whose base URL uses it makes
    /// macOS look for an application to open the URL ("There is no application set to open the URL ...").
    /// One process pool for every web view of the app: each pool launches its own WebContent process (seconds), so
    /// sharing keeps later views instant.
    static let sharedProcessPool = WKProcessPool()

    static func makeConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.processPool = sharedProcessPool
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
        let c = context.coordinator
        c.onLink = onLink
        let body = MarkdownImages.inline(MarkdownRenderer.html(from: markdown), images: images)
        c.wanted = body
        if c.style != theme.id {
            // First load, or the theme changed: a whole new page (colours live in its CSS).
            c.style = theme.id
            c.shown = nil
            view.loadHTMLString(MarkdownRenderer.page(body: body, theme: theme), baseURL: Self.baseURL)
            c.shown = body
        } else if c.shown != body, c.loaded {
            c.apply(body, in: view)    // edits update the page in place, so the scroll position survives
        }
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
        var style = ""
        /// The body the page currently shows / the body we want it to show.
        var shown: String?
        var wanted = ""
        var loaded = false
        init(onLink: @escaping (String) -> Void) { self.onLink = onLink }

        /// Swaps the page body through the app's own script call (page JavaScript stays disabled). The body is
        /// cmark's safe HTML, passed as a JSON string.
        func apply(_ body: String, in view: WKWebView) {
            shown = body
            guard let data = try? JSONSerialization.data(withJSONObject: [body]), var json = String(data: data, encoding: .utf8) else { return }
            json = String(json.dropFirst().dropLast())   // strip the [ ] of the one-element array
            view.evaluateJavaScript("document.querySelector('.page').innerHTML = \(json);", completionHandler: nil)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            if shown != wanted { apply(wanted, in: webView) }
        }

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

