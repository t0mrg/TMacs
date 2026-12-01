import AppKit
import Observation
import TMacsCore

/// How a text file is stored on the server, so it can be written back the way it was read.
struct TextEncoding: Equatable {
    enum Kind: Equatable { case utf8, utf16LE, utf16BE, latin1 }
    var kind: Kind = .utf8
    var hasBOM = false
    /// The file uses CRLF line endings (the editor works with LF and converts on save).
    var crlf = false

    var label: String {
        let name: String
        switch kind { case .utf8: name = hasBOM ? "UTF-8 BOM" : "UTF-8"; case .utf16LE: name = "UTF-16 LE"; case .utf16BE: name = "UTF-16 BE"; case .latin1: name = "Latin-1" }
        return name + " · " + (crlf ? "CRLF" : "LF")
    }

    static func decode(_ data: Data) -> (text: String, encoding: TextEncoding) {
        var enc = TextEncoding()
        var body = data
        var text: String
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { enc.hasBOM = true; body = data.dropFirst(3); text = String(decoding: body, as: UTF8.self) }
        else if data.starts(with: [0xFF, 0xFE]) { enc.kind = .utf16LE; enc.hasBOM = true; text = String(data: data.dropFirst(2), encoding: .utf16LittleEndian) ?? "" }
        else if data.starts(with: [0xFE, 0xFF]) { enc.kind = .utf16BE; enc.hasBOM = true; text = String(data: data.dropFirst(2), encoding: .utf16BigEndian) ?? "" }
        else if let utf8 = String(data: data, encoding: .utf8) { text = utf8 }
        else { enc.kind = .latin1; text = String(data: data, encoding: .isoLatin1) ?? "" }
        let crlf = text.components(separatedBy: "\r\n").count - 1
        let lf = text.components(separatedBy: "\n").count - 1
        if crlf > 0, crlf * 2 >= lf { enc.crlf = true; text = text.replacingOccurrences(of: "\r\n", with: "\n") }
        return (text, enc)
    }

    /// nil if the text cannot be represented (e.g. a character outside Latin-1 typed into a Latin-1 file).
    func encode(_ text: String) -> Data? {
        let s = crlf ? text.replacingOccurrences(of: "\n", with: "\r\n") : text
        switch kind {
        case .utf8: return (hasBOM ? Data([0xEF, 0xBB, 0xBF]) : Data()) + Data(s.utf8)
        case .utf16LE: return s.data(using: .utf16LittleEndian).map { Data([0xFF, 0xFE]) + $0 }
        case .utf16BE: return s.data(using: .utf16BigEndian).map { Data([0xFE, 0xFF]) + $0 }
        case .latin1: return s.data(using: .isoLatin1)
        }
    }
}

/// One open file (a tab): its content, whether it is being edited, and what is known about the server's copy.
@MainActor @Observable
final class OpenDocument: Identifiable {
    enum Kind {
        case unloaded           // restored from last session; loads when first shown
        case loading
        case text, markdown
        case image(NSImage)
        case binary(Int64)
        case failure(String)
    }

    let id = UUID()
    /// Changes when the file is renamed on the server.
    var path: String
    var kind: Kind = .unloaded
    /// The editor buffer (LF line endings).
    var text = "" { didSet { isDirty = text != savedText } }
    private(set) var savedText = ""
    private(set) var isDirty = false
    var language: String?
    var encoding = TextEncoding()
    /// What the server had when this was read or last saved.
    var version: RemoteFileVersion?
    /// Set when only the first part of a big file was read (the total size).
    var truncatedFrom: Int64?
    var isEditing = false
    /// A "preview" tab is replaced by the next file opened from the list; editing or double-clicking keeps it.
    var isPreview = true
    var isSaving = false
    var notice: String?
    var saveError: String?
    /// The server's copy changed while we have unsaved edits.
    var changedOnServer: RemoteFileVersion?
    /// A save was refused because the server's copy changed; the version it has now (nil: it was deleted).
    var conflict: RemoteFileVersion??
    var revealLine: Int?

    var name: String { (path as NSString).lastPathComponent }
    var isTextual: Bool { switch kind { case .text, .markdown: true; default: false } }
    var canEdit: Bool { isTextual && truncatedFrom == nil }

    init(path: String) { self.path = path }

    /// Replaces the buffer with the server's content (discarding edits).
    func adopt(text newText: String, encoding: TextEncoding, version: RemoteFileVersion) {
        savedText = newText
        text = newText
        isDirty = false
        self.encoding = encoding
        self.version = version
        changedOnServer = nil
        conflict = nil
    }

    func markSaved(version: RemoteFileVersion) {
        savedText = text
        isDirty = false
        self.version = version
        changedOnServer = nil
        conflict = nil
        saveError = nil
    }
}
