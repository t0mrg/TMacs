import AppKit
import Highlightr
import SwiftUI
import TMacsCore

/// Syntax highlighting helpers (the colours the code view and the editor show).
@MainActor enum CodeHighlighting {
    nonisolated static let limit = 250_000

    static func highlighted(_ text: String, language: String?, dark: Bool, font: NSFont) -> (string: NSAttributedString, background: NSColor?) {
        let plain = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: Preferences.shared.theme.foregroundColor])
        guard let language, text.utf8.count <= limit, let h = Highlightr() else { return (plain, nil) }
        h.setTheme(to: dark ? "atom-one-dark" : "atom-one-light")
        h.theme.setCodeFont(font)
        guard let result = h.highlight(text, as: language, fastRender: true) else { return (plain, nil) }
        return (result, h.theme.themeBackgroundColor)
    }
}

/// Runs syntax highlighting on its own thread. highlight.js can take many seconds on unlucky input (a 60 KB Markdown
/// file of long table-like lines took 17 s), so it must never run on the main thread: the text shows plain at once and
/// gets its colours when the work is done. A language that proves slow is skipped from then on.
final class HighlightEngine: @unchecked Sendable {
    static let shared = HighlightEngine()

    struct Output: @unchecked Sendable { let string: NSAttributedString; let background: NSColor? }

    private let queue = DispatchQueue(label: "tmacs.highlight", qos: .userInitiated)
    private var highlightr: Highlightr?
    private var slowLanguages = Set<String>()
    /// Largest input worth colouring; Markdown's grammar is the slowest, and colours there matter least.
    static func sizeLimit(for language: String) -> Int { language == "markdown" ? 40_000 : 250_000 }

    func highlight(_ text: String, language: String?, dark: Bool, fontName: String, fontSize: CGFloat, foreground: NSColor,
                   completion: @escaping @Sendable (Output?) -> Void) {
        guard let language, text.utf8.count <= Self.sizeLimit(for: language) else { completion(nil); return }
        queue.async { [self] in
            guard !slowLanguages.contains(language) else { completion(nil); return }
            let started = Date()
            if highlightr == nil { highlightr = Highlightr() }
            guard let h = highlightr else { completion(nil); return }
            let font = (fontName.isEmpty ? nil : NSFont(name: fontName, size: fontSize)) ?? NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
            h.setTheme(to: dark ? "atom-one-dark" : "atom-one-light")
            h.theme.setCodeFont(font)
            let result = h.highlight(text, as: language, fastRender: true)
            if Date().timeIntervalSince(started) > 3 { slowLanguages.insert(language) }
            completion(result.map { Output(string: $0, background: h.theme.themeBackgroundColor) })
        }
    }
}
