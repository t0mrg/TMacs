import AppKit
import Observation
import TMacsCore

/// Identifies a remote file window: a host plus a starting directory or file (and optionally a line to show).
public struct RemoteFileRequest: Codable, Hashable, Sendable {
    public var host: String
    public var path: String
    public var line: Int?
    public init(host: String, path: String = "~", line: Int? = nil) { self.host = host; self.path = path; self.line = line }
}

/// What a window remembers per host between sessions.
struct RemoteWorkspaceMemory: Codable, Equatable {
    var directory: String?
    var tabs: [String] = []
    var active: String?
}

/// State of one remote file window: the directory being browsed and the open files (tabs).
@MainActor @Observable
final class RemoteViewerModel {
    let host: String
    private let files: RemoteFiles
    private let defaults: UserDefaults

    /// The folder shown as the root of the tree.
    private(set) var directory: RemoteDirectory?
    private(set) var listingError: String?
    private(set) var isListing = false
    var showHidden = false
    /// Name filter for the tree (case-insensitive substring of file names already loaded).
    var filter = ""
    /// Folders opened in the tree (by path) and what was read from them.
    private(set) var expanded: Set<String> = []
    private var childrenByDir: [String: [RemoteEntry]] = [:]
    private(set) var loadingDirs: Set<String> = []
    /// Set when an operation (new file, rename, delete, expanding a folder) failed; the view shows it.
    var operationError: String?
    private(set) var tabs: [OpenDocument] = []
    private(set) var activeID: UUID?
    var markdownMode: MarkdownMode = .preview
    /// Markdown preview images already fetched (data URIs), keyed by the path written in the Markdown.
    private(set) var inlineImages: [String: String] = [:]

    enum MarkdownMode: String, CaseIterable { case preview = "Preview", source = "Source" }

    static let textLimit = 2 * 1024 * 1024
    static let fullLimit = 32 * 1024 * 1024
    static let editLimit = 8 * 1024 * 1024
    static let imageLimit = 20 * 1024 * 1024
    static let maxRestoredTabs = 12
    /// How often the open file is checked for changes made elsewhere.
    var watchInterval: Duration = .seconds(4)

    init(host: String, files: RemoteFiles, defaults: UserDefaults = .standard) {
        self.host = host; self.files = files; self.defaults = defaults
    }

    var active: OpenDocument? { tabs.first { $0.id == activeID } }
    var activePath: String? { active?.path }
    var hasUnsavedChanges: Bool { tabs.contains { $0.isDirty } }

    /// One line of the tree.
    struct FileRow: Identifiable, Equatable {
        let entry: RemoteEntry
        let path: String
        let depth: Int
        let isExpanded: Bool
        let isLoading: Bool
        var id: String { path }
        var isDirectory: Bool { entry.kind == .directory }
    }

    static func join(_ dir: String, _ name: String) -> String { (dir == "/" ? "" : dir) + "/" + name }

    private func sortedVisible(_ entries: [RemoteEntry]) -> [RemoteEntry] {
        let shown = showHidden ? entries : entries.filter { !$0.isHidden }
        return shown.sorted {
            if ($0.kind == .directory) != ($1.kind == .directory) { return $0.kind == .directory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func matches(_ name: String) -> Bool { filter.isEmpty || name.localizedCaseInsensitiveContains(filter) }

    /// True if something loaded below `dir` matches the filter (so the folder stays visible while filtering).
    private func hasMatch(below dir: String) -> Bool {
        for e in sortedVisible(childrenByDir[dir] ?? []) {
            if matches(e.name) { return true }
            if e.kind == .directory, hasMatch(below: Self.join(dir, e.name)) { return true }
        }
        return false
    }

    /// The tree flattened to the rows that are showing: folders first, expanded folders followed by their content.
    var rows: [FileRow] {
        guard let root = directory else { return [] }
        var out: [FileRow] = []
        func visit(_ dir: String, _ depth: Int) {
            for e in sortedVisible(childrenByDir[dir] ?? []) {
                let path = Self.join(dir, e.name)
                let open = e.kind == .directory && expanded.contains(path)
                guard filter.isEmpty || matches(e.name) || (e.kind == .directory && hasMatch(below: path)) else { continue }
                out.append(FileRow(entry: e, path: path, depth: depth, isExpanded: open, isLoading: loadingDirs.contains(path)))
                if open { visit(path, depth + 1) }
            }
        }
        visit(root.path, 0)
        return out
    }

    // MARK: Session memory (#85)

    private var memoryKey: String { "remoteFiles.\(host)" }

    private func recall() -> RemoteWorkspaceMemory? {
        defaults.data(forKey: memoryKey).flatMap { try? JSONDecoder().decode(RemoteWorkspaceMemory.self, from: $0) }
    }

    private func remember() {
        let memory = RemoteWorkspaceMemory(directory: directory?.path, tabs: tabs.map(\.path).suffix(Self.maxRestoredTabs).map { $0 }, active: activePath)
        if let data = try? JSONEncoder().encode(memory) { defaults.set(data, forKey: memoryKey) }
    }

    // MARK: Navigation

    /// Opens the request. A directory is listed; a file lists its folder and opens in a tab. The default start (`~`)
    /// restores the folder and tabs from last time.
    func start(_ request: RemoteFileRequest) async {
        let memory = request.path == "~" ? recall() : nil
        if let memory {
            for path in memory.tabs where !tabs.contains(where: { $0.path == path }) {
                let doc = OpenDocument(path: path)
                doc.isPreview = false
                tabs.append(doc)
            }
        }
        if let dir = try? await files.list(memory?.directory ?? request.path) {
            apply(dir)
        } else if let dir = try? await files.list(request.path) {
            apply(dir)
        } else {
            // Not a directory: show the file and browse the directory it lives in.
            await list(PathReference.parentPath(of: request.path))
            await open(request.path, preview: false, line: request.line)
            return
        }
        if let active = memory?.active, let doc = tabs.first(where: { $0.path == active }) { await activate(doc) }
        remember()
    }

    func list(_ path: String) async {
        isListing = true
        defer { isListing = false }
        do { apply(try await files.list(path)) } catch { listingError = error.localizedDescription }
    }

    private func apply(_ dir: RemoteDirectory) {
        if directory?.path != dir.path { expanded = []; childrenByDir = [:]; filter = "" }
        directory = dir
        childrenByDir[dir.path] = dir.entries
        listingError = nil
        remember()
    }

    func goUp() async {
        guard let dir = directory?.path, dir != "/" else { return }
        await list(PathReference.parentPath(of: dir))
    }

    func reload() async {
        if let dir = directory?.path {
            await list(dir)
            for open in expanded { await loadChildren(of: open) }
        }
        if let doc = active, !doc.isDirty { await load(doc) }
    }

    /// Reads (or re-reads) one folder of the tree.
    func loadChildren(of path: String) async {
        loadingDirs.insert(path)
        defer { loadingDirs.remove(path) }
        do { childrenByDir[path] = try await files.list(path).entries }
        catch {
            // A folder that disappeared or cannot be read is closed again, with the reason shown.
            expanded.remove(path)
            operationError = error.localizedDescription
        }
    }

    /// A click on a tree row: folders open or close, files open in a preview tab.
    func activate(_ row: FileRow) async {
        if row.isDirectory { await toggle(row) } else { await open(row.path, preview: true) }
    }

    func toggle(_ row: FileRow) async {
        guard row.isDirectory else { return }
        if expanded.contains(row.path) { expanded.remove(row.path); return }
        expanded.insert(row.path)
        if childrenByDir[row.path] == nil { await loadChildren(of: row.path) }
    }

    func collapse(_ row: FileRow) { expanded.remove(row.path) }

    /// Makes a folder the root of the tree.
    func setRoot(_ path: String) async { await list(path) }

    /// Follows a link from a Markdown file: relative to the file's directory, `#fragment` and queries dropped.
    func follow(link: String) async {
        guard let file = activePath, !link.hasPrefix("#") else { return }
        var target = link
        if let hash = target.firstIndex(of: "#") { target = String(target[..<hash]) }
        if let q = target.firstIndex(of: "?") { target = String(target[..<q]) }
        target = target.removingPercentEncoding ?? target
        guard !target.isEmpty else { return }
        let resolved = PathReference(path: target).resolved(in: PathReference.parentPath(of: file))
        if let dir = try? await files.list(resolved) { apply(dir) } else { await open(resolved, preview: true) }
    }

    // MARK: Tabs

    /// Shows a file: switches to its tab, or opens one (replacing a clean preview tab).
    func open(_ path: String, preview: Bool = true, line: Int? = nil) async {
        if let existing = tabs.first(where: { $0.path == path }) {
            if !preview { existing.isPreview = false }
            existing.revealLine = line
            await activate(existing)
            return
        }
        let doc = OpenDocument(path: path)
        doc.isPreview = preview
        doc.revealLine = line
        if preview, let i = tabs.firstIndex(where: { $0.isPreview && !$0.isDirty && !$0.isEditing }) { tabs[i] = doc } else { tabs.append(doc) }
        await activate(doc)
    }

    func activate(_ doc: OpenDocument) async {
        activeID = doc.id
        inlineImages = [:]
        if case .unloaded = doc.kind { await load(doc) } else if case .markdown = doc.kind { await loadImages(for: doc) }
        remember()
    }

    /// Closes a tab (the caller asks about unsaved changes first). Activates a neighbour.
    func close(_ doc: OpenDocument) async {
        guard let i = tabs.firstIndex(where: { $0.id == doc.id }) else { return }
        tabs.remove(at: i)
        if activeID == doc.id {
            if let next = tabs.indices.contains(i) ? tabs[i] : tabs.last { await activate(next) } else { activeID = nil }
        }
        remember()
    }

    func keepOpen(_ doc: OpenDocument) { doc.isPreview = false }

    // MARK: Loading

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "tif", "bmp", "ico"]
    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd"]

    func load(_ doc: OpenDocument, limit: Int? = nil) async {
        doc.kind = .loading
        let ext = PathReference.fileExtension(of: doc.path)
        let isImage = Self.imageExtensions.contains(ext)
        do {
            let file = try await files.read(doc.path, limit: limit ?? (isImage ? Self.imageLimit : Self.textLimit))
            Self.fill(doc, from: file, ext: ext)
            if case .markdown = doc.kind, doc.id == activeID { await loadImages(for: doc) }
        } catch {
            doc.kind = .failure(error.localizedDescription)
        }
    }

    /// Reads the rest of a big file (up to `fullLimit`).
    func loadAll(_ doc: OpenDocument) async { await load(doc, limit: Self.fullLimit) }

    static func fill(_ doc: OpenDocument, from file: RemoteFileContent, ext: String) {
        doc.version = file.version
        doc.truncatedFrom = nil
        if imageExtensions.contains(ext), !file.isTruncated, let image = NSImage(data: file.data) { doc.kind = .image(image); return }
        if file.data.prefix(8000).contains(0), !file.data.starts(with: [0xFF, 0xFE]), !file.data.starts(with: [0xFE, 0xFF]) { doc.kind = .binary(file.size); return }
        let (text, encoding) = TextEncoding.decode(file.data)
        doc.adopt(text: text, encoding: encoding, version: file.version)
        doc.truncatedFrom = file.isTruncated ? file.size : nil
        doc.language = SyntaxLanguage.name(forPath: doc.path)
        doc.kind = markdownExtensions.contains(ext) ? .markdown : .text
    }

    /// Fetches images referenced by relative paths in a Markdown file so the preview can show them (as data URIs).
    private func loadImages(for doc: OpenDocument) async {
        let base = PathReference.parentPath(of: doc.path)
        for src in MarkdownImages.relativeSources(in: doc.text).prefix(12) where inlineImages[src] == nil {
            let resolved = PathReference(path: src.removingPercentEncoding ?? src).resolved(in: base)
            guard let file = try? await files.read(resolved, limit: 6 * 1024 * 1024), !file.isTruncated, activeID == doc.id else { continue }
            let ext = PathReference.fileExtension(of: resolved)
            let mime = ext == "svg" ? "image/svg+xml" : (ext == "jpg" ? "image/jpeg" : "image/\(ext)")
            inlineImages[src] = "data:\(mime);base64," + file.data.base64EncodedString()
        }
    }

    // MARK: Editing and saving (#84)

    func beginEditing(_ doc: OpenDocument) {
        guard doc.canEdit else { return }
        doc.isEditing = true
        doc.isPreview = false
    }

    func endEditing(_ doc: OpenDocument) { doc.isEditing = false }

    /// Writes the buffer back. Refuses (and records a conflict) if the server's copy changed since it was read,
    /// unless `overwrite` is set.
    func save(_ doc: OpenDocument, overwrite: Bool = false) async {
        guard doc.isTextual, doc.isDirty || overwrite, !doc.isSaving else { return }
        var encoding = doc.encoding
        var data = encoding.encode(doc.text)
        if data == nil {   // e.g. a character outside Latin-1: switch the file to UTF-8
            encoding = TextEncoding(kind: .utf8, hasBOM: false, crlf: doc.encoding.crlf)
            data = encoding.encode(doc.text)
            doc.notice = "Saved as UTF-8 (the original encoding cannot hold some characters)."
        }
        guard let data else { doc.saveError = "The text could not be encoded."; return }
        doc.isSaving = true
        doc.saveError = nil
        defer { doc.isSaving = false }
        do {
            let version = try await files.write(doc.path, data: data, expecting: overwrite ? nil : doc.version)
            doc.encoding = encoding
            doc.markSaved(version: version)
            doc.revealLine = nil
        } catch RemoteFileError.conflict(let current) {
            doc.conflict = .some(current)
        } catch {
            doc.saveError = error.localizedDescription
        }
    }

    /// Discards edits and re-reads the file.
    func revert(_ doc: OpenDocument) async {
        doc.isEditing = false
        doc.conflict = nil
        doc.changedOnServer = nil
        await load(doc)
    }

    /// The user chose to keep their text although the server's copy changed: the next save overwrites it.
    func keepMine(_ doc: OpenDocument) {
        if let current = doc.changedOnServer ?? (doc.conflict ?? nil) { doc.version = current }
        doc.changedOnServer = nil
        doc.conflict = nil
    }

    // MARK: Managing files

    /// A name for a new entry must be a single path component.
    static func validName(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n != ".", n != "..", !n.contains("/"), !n.contains("\n") else { return nil }
        return n
    }

    private func refresh(folder path: String) async {
        if directory?.path == path { await list(path) } else if childrenByDir[path] != nil { await loadChildren(of: path) }
    }

    /// Creates an empty file in `dir` and opens it for editing. Returns false (with `operationError` set) on failure.
    @discardableResult
    func createFile(named name: String, in dir: String) async -> Bool {
        guard let name = Self.validName(name) else { operationError = "That is not a valid file name."; return false }
        let path = Self.join(dir, name)
        do { try await files.write(path, data: Data(), expecting: nil, mustNotExist: true) }
        catch RemoteFileError.conflict { operationError = RemoteFileError.alreadyExists(path).localizedDescription; return false }
        catch { operationError = error.localizedDescription; return false }
        expanded.insert(dir)
        await refresh(folder: dir)
        await open(path, preview: false)
        if let doc = active, doc.path == path { beginEditing(doc) }
        return true
    }

    @discardableResult
    func createFolder(named name: String, in dir: String) async -> Bool {
        guard let name = Self.validName(name) else { operationError = "That is not a valid folder name."; return false }
        let path = Self.join(dir, name)
        do { try await files.makeDirectory(path) } catch { operationError = error.localizedDescription; return false }
        expanded.insert(dir)
        await refresh(folder: dir)
        expanded.insert(path)
        childrenByDir[path] = []
        return true
    }

    /// Renames within the same folder. Open tabs follow the new name.
    @discardableResult
    func rename(_ path: String, to name: String) async -> Bool {
        guard let name = Self.validName(name) else { operationError = "That is not a valid name."; return false }
        let parent = PathReference.parentPath(of: path)
        let target = Self.join(parent, name)
        guard target != path else { return true }
        if let dirty = tabs.first(where: { ($0.path == path || $0.path.hasPrefix(path + "/")) && $0.isDirty }) {
            operationError = "“\(dirty.name)” has unsaved changes. Save or close it first."
            return false
        }
        do { try await files.rename(path, to: target) } catch { operationError = error.localizedDescription; return false }
        for doc in tabs where doc.path == path || doc.path.hasPrefix(path + "/") { doc.path = target + doc.path.dropFirst(path.count) }
        if expanded.remove(path) != nil { expanded.insert(target) }
        childrenByDir[path] = nil
        await refresh(folder: parent)
        remember()
        return true
    }

    /// Deletes a file or an empty folder (the view has asked first). Open tabs for it are closed.
    @discardableResult
    func delete(_ path: String) async -> Bool {
        do { try await files.remove(path) } catch { operationError = error.localizedDescription; return false }
        for doc in tabs where doc.path == path || doc.path.hasPrefix(path + "/") { await close(doc) }
        expanded.remove(path)
        childrenByDir[path] = nil
        await refresh(folder: PathReference.parentPath(of: path))
        return true
    }

    // MARK: Watching (#85)

    /// Polls the open file's size and modification time and reacts to changes made elsewhere. Runs until cancelled.
    func watch() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: watchInterval)
            guard let doc = active, doc.isTextual || { if case .image = doc.kind { return true }; return false }(),
                  !doc.isSaving, let known = doc.version else { continue }
            guard let current = try? await files.stat(doc.path), current != known, doc.id == activeID, !doc.isSaving else {
                if (try? await files.stat(doc.path)) == nil, doc.version != nil, doc.changedOnServer == nil, doc.isDirty { /* deleted while editing */ }
                continue
            }
            if doc.isDirty {
                doc.changedOnServer = current
            } else {
                await load(doc)
                doc.notice = "Reloaded: the file changed on the server."
            }
        }
    }
}

/// Finding relative image paths in Markdown (`![alt](path)` and `<img src="path">`).
enum MarkdownImages {
    static func relativeSources(in markdown: String) -> [String] {
        var found: [String] = []
        let patterns = [#"!\[[^\]]*\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"]*")?\s*\)"#, #"<img[^>]+src=["']([^"']+)["']"#]
        for pattern in patterns {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let ns = markdown as NSString
            for m in re.matches(in: markdown, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges > 1 {
                let s = ns.substring(with: m.range(at: 1))
                let lower = s.lowercased()
                if lower.hasPrefix("http:") || lower.hasPrefix("https:") || lower.hasPrefix("data:") || lower.hasPrefix("//") { continue }
                if !found.contains(s) { found.append(s) }
            }
        }
        return found
    }

    /// Replaces the `src` of images we fetched with their data URIs.
    static func inline(_ html: String, images: [String: String]) -> String {
        var out = html
        for (src, uri) in images {
            let escaped = src.replacingOccurrences(of: "&", with: "&amp;")
            out = out.replacingOccurrences(of: "src=\"\(escaped)\"", with: "src=\"\(uri)\"")
        }
        return out
    }
}

/// File name or extension to highlight.js language.
enum SyntaxLanguage {
    static func name(forPath path: String) -> String? {
        let file = (path as NSString).lastPathComponent
        switch file {
        case "Makefile", "makefile", "GNUmakefile": return "makefile"
        case "Dockerfile": return "dockerfile"
        case "CMakeLists.txt": return "cmake"
        default: break
        }
        let map: [String: String] = [
            "swift": "swift", "py": "python", "js": "javascript", "mjs": "javascript", "jsx": "javascript", "ts": "typescript", "tsx": "typescript",
            "json": "json", "yaml": "yaml", "yml": "yaml", "toml": "ini", "ini": "ini", "conf": "ini", "cfg": "ini",
            "sh": "bash", "bash": "bash", "zsh": "bash", "c": "c", "h": "c", "cpp": "cpp", "cc": "cpp", "hpp": "cpp", "cxx": "cpp",
            "java": "java", "go": "go", "rs": "rust", "rb": "ruby", "php": "php", "html": "xml", "htm": "xml", "xml": "xml", "plist": "xml",
            "css": "css", "scss": "scss", "sql": "sql", "r": "r", "lua": "lua", "kt": "kotlin", "cs": "csharp", "tex": "latex",
            "diff": "diff", "patch": "diff", "md": "markdown", "markdown": "markdown", "pl": "perl", "m": "objectivec", "mm": "objectivec",
            "dockerfile": "dockerfile", "mk": "makefile", "nix": "nix", "vue": "xml",
        ]
        return map[PathReference.fileExtension(of: path)]
    }
}
