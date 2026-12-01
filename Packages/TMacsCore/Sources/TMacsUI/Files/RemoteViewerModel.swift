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

/// What the viewer's content pane shows.
enum ViewerContent {
    case none
    case loading(String)
    case text(path: String, text: String, language: String?, truncatedFrom: Int64?)
    case markdown(path: String, source: String, truncatedFrom: Int64?)
    case image(path: String, NSImage)
    case binary(path: String, size: Int64)
    case failure(String)
}

/// State of one remote file window: the directory being browsed and the file being viewed.
@MainActor @Observable
final class RemoteViewerModel {
    let host: String
    private let files: RemoteFiles

    private(set) var directory: RemoteDirectory?
    private(set) var listingError: String?
    private(set) var isListing = false
    var showHidden = false
    private(set) var selectedFile: String?
    private(set) var content: ViewerContent = .none
    /// Line to reveal in the text view (from `file:line`); consumed once shown.
    var revealLine: Int?
    var markdownMode: MarkdownMode = .preview
    /// Markdown preview HTML body images already fetched, keyed by resolved remote path (data URIs).
    private(set) var inlineImages: [String: String] = [:]

    enum MarkdownMode: String, CaseIterable { case preview = "Preview", source = "Source" }

    static let textLimit = 2 * 1024 * 1024
    static let imageLimit = 20 * 1024 * 1024

    init(host: String, files: RemoteFiles) { self.host = host; self.files = files }

    var visibleEntries: [RemoteEntry] {
        let all = directory?.entries ?? []
        let shown = showHidden ? all : all.filter { !$0.isHidden }
        return shown.sorted {
            if ($0.kind == .directory) != ($1.kind == .directory) { return $0.kind == .directory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    // MARK: Navigation

    /// Opens the request: a directory is listed; a file lists its directory and shows the file.
    func start(_ request: RemoteFileRequest) async {
        revealLine = request.line
        if let dir = try? await files.list(request.path) {
            apply(dir)
            return
        }
        // Not a directory: show the file and browse the directory it lives in.
        let parent = PathReference.parentPath(of: request.path)
        await list(parent)
        await open(request.path)
    }

    func list(_ path: String) async {
        isListing = true
        defer { isListing = false }
        do { apply(try await files.list(path)) } catch { listingError = error.localizedDescription }
    }

    private func apply(_ dir: RemoteDirectory) {
        directory = dir
        listingError = nil
    }

    func goUp() async {
        guard let dir = directory?.path, dir != "/" else { return }
        await list(PathReference.parentPath(of: dir))
    }

    func reload() async {
        if let dir = directory?.path { await list(dir) }
        if let f = selectedFile { await open(f) }
    }

    /// Activates an entry of the current listing: directories navigate, files open.
    func activate(_ entry: RemoteEntry) async {
        guard let dir = directory?.path else { return }
        let path = (dir == "/" ? "" : dir) + "/" + entry.name
        if entry.kind == .directory { await list(path) } else { await open(path) }
    }

    /// Follows a link from a Markdown file: relative to the file's directory, `#fragment` and queries dropped.
    func follow(link: String) async {
        guard let file = selectedFile, !link.hasPrefix("#") else { return }
        var target = link
        if let hash = target.firstIndex(of: "#") { target = String(target[..<hash]) }
        if let q = target.firstIndex(of: "?") { target = String(target[..<q]) }
        target = target.removingPercentEncoding ?? target
        guard !target.isEmpty else { return }
        let resolved = PathReference(path: target, line: nil, column: nil).resolved(in: PathReference.parentPath(of: file))
        if let dir = try? await files.list(resolved) { apply(dir) } else { await open(resolved) }
    }

    // MARK: Viewing

    func open(_ path: String) async {
        selectedFile = path
        content = .loading(path)
        inlineImages = [:]
        let ext = PathReference.fileExtension(of: path)
        let isImage = Self.imageExtensions.contains(ext)
        do {
            let file = try await files.read(path, limit: isImage ? Self.imageLimit : Self.textLimit)
            guard selectedFile == path else { return }   // the user moved on while this was loading
            content = Self.classify(file, ext: ext)
            if case .markdown(_, let source, _) = content { await loadImages(in: source, markdownPath: path) }
        } catch {
            guard selectedFile == path else { return }
            content = .failure(error.localizedDescription)
        }
    }

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "tif", "bmp", "ico"]
    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd"]

    static func classify(_ file: RemoteFileContent, ext: String) -> ViewerContent {
        if imageExtensions.contains(ext), !file.isTruncated, let image = NSImage(data: file.data) { return .image(path: file.path, image) }
        if file.data.prefix(8000).contains(0) { return .binary(path: file.path, size: file.size) }
        let text = String(data: file.data, encoding: .utf8) ?? String(data: file.data, encoding: .isoLatin1) ?? ""
        let cut: Int64? = file.isTruncated ? file.size : nil
        if markdownExtensions.contains(ext) { return .markdown(path: file.path, source: text, truncatedFrom: cut) }
        return .text(path: file.path, text: text, language: SyntaxLanguage.name(forPath: file.path), truncatedFrom: cut)
    }

    /// Fetches images referenced by relative paths in a Markdown file so the preview can show them (as data URIs).
    private func loadImages(in markdown: String, markdownPath: String) async {
        let base = PathReference.parentPath(of: markdownPath)
        let sources = MarkdownImages.relativeSources(in: markdown).prefix(12)
        for src in sources {
            let resolved = PathReference(path: src.removingPercentEncoding ?? src, line: nil, column: nil).resolved(in: base)
            guard let file = try? await files.read(resolved, limit: 6 * 1024 * 1024), !file.isTruncated, selectedFile == markdownPath else { continue }
            let ext = PathReference.fileExtension(of: resolved)
            let mime = ext == "svg" ? "image/svg+xml" : (ext == "jpg" ? "image/jpeg" : "image/\(ext)")
            inlineImages[src] = "data:\(mime);base64," + file.data.base64EncodedString()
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
            // cmark escapes `&` etc. in attribute values; match on the escaped form too.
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
