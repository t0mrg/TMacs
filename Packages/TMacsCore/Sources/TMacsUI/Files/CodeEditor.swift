import AppKit
import Highlightr
import SwiftUI
import TMacsCore

/// Syntax highlighting helpers shared by the read-only viewer and the editor.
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

    /// Selects and shows a 1-based line.
    static func scroll(_ tv: NSTextView, toLine line: Int) {
        let ns = tv.string as NSString
        var index = 0, current = 1
        while current < line, index < ns.length {
            index = NSMaxRange(ns.lineRange(for: NSRange(location: index, length: 0))); current += 1
        }
        guard ns.length > 0 else { return }
        let range = ns.lineRange(for: NSRange(location: min(index, ns.length - 1), length: 0))
        tv.setSelectedRange(range)
        tv.scrollRangeToVisible(range)
        tv.showFindIndicator(for: range)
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

/// NSTextView with the few editor behaviours worth having: auto-indent, soft tabs and outdent.
final class EditorTextView: NSTextView {
    var usesHardTabs = false
    var indentWidth = 4

    private func currentLineIndent() -> String {
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: min(selectedRange().location, ns.length), length: 0))
        var indent = ""
        for ch in ns.substring(with: line) { if ch == " " || ch == "\t" { indent.append(ch) } else { break } }
        return indent
    }

    override func insertNewline(_ sender: Any?) {
        guard isEditable else { return super.insertNewline(sender) }
        let indent = currentLineIndent()
        super.insertNewline(sender)
        if !indent.isEmpty { insertText(indent, replacementRange: selectedRange()) }
    }

    override func insertTab(_ sender: Any?) {
        guard isEditable, !usesHardTabs else { return super.insertTab(sender) }
        let col = selectedColumn()
        insertText(String(repeating: " ", count: indentWidth - col % indentWidth), replacementRange: selectedRange())
    }

    override func insertBacktab(_ sender: Any?) {
        guard isEditable else { return super.insertBacktab(sender) }
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: min(selectedRange().location, ns.length), length: 0))
        var remove = 0
        for ch in ns.substring(with: line) {
            if ch == "\t" && remove == 0 { remove = 1; break }
            if ch == " " && remove < indentWidth { remove += 1 } else { break }
        }
        guard remove > 0, shouldChangeText(in: NSRange(location: line.location, length: remove), replacementString: "") else { return }
        replaceCharacters(in: NSRange(location: line.location, length: remove), with: "")
        didChangeText()
    }

    private func selectedColumn() -> Int {
        let ns = string as NSString
        let loc = min(selectedRange().location, ns.length)
        return loc - ns.lineRange(for: NSRange(location: loc, length: 0)).location
    }
}

/// Line numbers beside a text view.
final class LineNumberRuler: NSRulerView {
    private weak var textView: NSTextView?

    init(textView: NSTextView, scrollView: NSScrollView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 48
    }

    required init(coder: NSCoder) { fatalError() }

    func invalidate() { needsDisplay = true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer, let scroll = scrollView else { return }
        let theme = Preferences.shared.theme
        let gutter = theme.backgroundColor.blended(withFraction: 0.07, of: theme.foregroundColor) ?? theme.backgroundColor
        gutter.setFill(); rect.fill()
        theme.borderColor.setFill()
        NSRect(x: bounds.maxX - 1, y: rect.minY, width: 1, height: rect.height).fill()

        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: max(9, Theme.font.pointSize - 2), weight: .regular),
                                                    .foregroundColor: theme.faintColor]
        let ns = tv.string as NSString
        let visible = scroll.contentView.bounds
        func draw(_ number: Int, atY y: CGFloat, height: CGFloat) {
            let label = NSAttributedString(string: "\(number)", attributes: attrs)
            let size = label.size()
            let point = convert(NSPoint(x: 0, y: y), from: tv)
            label.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: point.y + (height - size.height) / 2))
        }
        guard ns.length > 0 else { draw(1, atY: tv.textContainerInset.height, height: Theme.font.pointSize * 1.3); return }

        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var index = ns.lineRange(for: NSRange(location: chars.location, length: 0)).location
        // Line number of `index`: count the newlines before it.
        var line = 1
        ns.enumerateSubstrings(in: NSRange(location: 0, length: index), options: [.byLines, .substringNotRequired]) { _, _, _, _ in line += 1 }
        if index > 0, ns.character(at: index - 1) != 10 { line -= 1 }   // (byLines counts the partial last line too)
        while index < ns.length, index <= NSMaxRange(chars) {
            let lineRange = ns.lineRange(for: NSRange(location: index, length: 0))
            let glyph = lm.glyphIndexForCharacter(at: index)
            let r = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            draw(line, atY: r.minY + tv.textContainerInset.height, height: r.height)
            index = NSMaxRange(lineRange)
            line += 1
        }
        // A trailing newline leaves one more (empty) line at the end.
        if ns.character(at: ns.length - 1) == 10 {
            let r = lm.extraLineFragmentRect
            if !r.isEmpty { draw(line, atY: r.minY + tv.textContainerInset.height, height: r.height) }
        }
    }
}

/// Syntax-highlighted text that can be edited. Editing writes to `document.text`; the view follows external changes.
struct CodeEditorView: NSViewRepresentable {
    let document: OpenDocument
    let editable: Bool
    var language: String? { document.language }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.drawsBackground = true
        let tv = EditorTextView(frame: .zero)
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = true
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isRichText = false          // the buffer is plain text; colours come from highlighting
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.textContainerInset = NSSize(width: 8, height: 10)
        tv.delegate = context.coordinator
        scroll.documentView = tv
        let ruler = LineNumberRuler(textView: tv, scrollView: scroll)
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        context.coordinator.textView = tv
        context.coordinator.ruler = ruler
        return scroll
    }

    func makeCoordinator() -> Coordinator { Coordinator(document) }

    /// Takes whatever space it is offered (a long file must scroll inside the view, never size the view).
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 400, height: proposal.height ?? 300)
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        guard let tv = c.textView else { return }
        c.document = document
        tv.isEditable = editable
        tv.isSelectable = true
        tv.usesHardTabs = language == "makefile" || document.path.hasSuffix("Makefile")
        let theme = Preferences.shared.theme
        let key = "\(language ?? "")|\(theme.id)|\(Preferences.shared.fontName)|\(Preferences.shared.fontSize)|\(document.id)"
        let styleChanged = c.key != key
        let textChanged = tv.string != document.text
        if textChanged {
            // An outside change (reload, revert): replace the buffer, keep the caret where it was if possible.
            let selection = tv.selectedRange()
            c.programmatic = true
            tv.string = document.text
            c.programmatic = false
            tv.setSelectedRange(NSRange(location: min(selection.location, (tv.string as NSString).length), length: 0))
            if styleChanged || c.key.isEmpty { tv.undoManager?.removeAllActions() }
        }
        if styleChanged || textChanged {
            c.key = key
            tv.font = Theme.font
            tv.textColor = theme.foregroundColor
            tv.typingAttributes = [.font: Theme.font, .foregroundColor: theme.foregroundColor]
            tv.insertionPointColor = theme.foregroundColor
            tv.selectedTextAttributes = [.backgroundColor: theme.selectionColor, .foregroundColor: theme.foregroundColor]
            c.highlight(background: true)
        }
        c.ruler?.invalidate()
        if let line = document.revealLine, c.revealedFor != "\(document.id)|\(line)" {
            c.revealedFor = "\(document.id)|\(line)"
            CodeHighlighting.scroll(tv, toLine: line)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var document: OpenDocument
        weak var textView: EditorTextView?
        var ruler: LineNumberRuler?
        var key = ""
        var revealedFor = ""
        var programmatic = false
        private var pending: Task<Void, Never>?

        init(_ document: OpenDocument) { self.document = document }

        func textDidChange(_ notification: Notification) {
            guard !programmatic, let tv = textView else { return }
            document.text = tv.string
            ruler?.invalidate()
            highlight(background: false)
        }

        private var generation = 0

        /// Re-applies syntax colours to the whole buffer (debounced while typing). The work happens on the highlight
        /// thread; if the text changed meanwhile the result is dropped (the next pass will colour it).
        func highlight(background initial: Bool) {
            pending?.cancel()
            generation += 1
            let mine = generation
            let theme = Preferences.shared.theme
            let (fontName, fontSize) = (Preferences.shared.fontName, CGFloat(Preferences.shared.fontSize))
            if let tv = textView {
                tv.backgroundColor = theme.backgroundColor
                tv.enclosingScrollView?.backgroundColor = theme.backgroundColor
            }
            pending = Task { @MainActor [weak self] in
                if !initial { try? await Task.sleep(for: .milliseconds(250)) }
                guard let self, !Task.isCancelled, let tv = self.textView else { return }
                let snapshot = tv.string
                HighlightEngine.shared.highlight(snapshot, language: self.document.language, dark: theme.isDark, fontName: fontName, fontSize: fontSize,
                                                 foreground: theme.foregroundColor) { output in
                    Task { @MainActor [weak self] in
                        guard let self, mine == self.generation, let output, let tv = self.textView, let storage = tv.textStorage,
                              tv.string == snapshot, output.string.length == storage.length else { return }
                        if let bg = output.background { tv.backgroundColor = bg; tv.enclosingScrollView?.backgroundColor = bg }
                        // One bulk replacement (the text is identical, only the colours differ): applying thousands of
                        // attribute runs one by one made TextKit re-layout after each.
                        let selection = tv.selectedRanges
                        let origin = tv.enclosingScrollView?.contentView.bounds.origin
                        self.programmatic = true
                        storage.setAttributedString(output.string)
                        self.programmatic = false
                        tv.selectedRanges = selection
                        if let origin { tv.enclosingScrollView?.contentView.scroll(to: origin) }
                    }
                }
            }
        }
    }
}
