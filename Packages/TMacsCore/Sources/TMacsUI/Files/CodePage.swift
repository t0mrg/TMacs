import AppKit
import SwiftUI
import TMacsCore
import WebKit

/// Converts syntax-highlighted attributed text into HTML spans (colour, bold, italic), escaping everything.
enum HighlightedHTML {
    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count + s.utf8.count / 8)
        for ch in s.unicodeScalars {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            default: out.unicodeScalars.append(ch)
            }
        }
        return out
    }

    static func hex(_ c: NSColor) -> String? {
        guard let s = c.usingColorSpace(.sRGB) else { return nil }
        return String(format: "#%02X%02X%02X", Int((s.redComponent * 255).rounded()), Int((s.greenComponent * 255).rounded()), Int((s.blueComponent * 255).rounded()))
    }

    /// `background` (0xRRGGBB): colours with too little contrast against it are moved just far enough (see `TerminalTheme`),
    /// so a highlighter theme never produces text that is hard to read on the page.
    static func html(from attributed: NSAttributedString, background: UInt32? = nil) -> String {
        var out = ""
        let ns = attributed.string as NSString
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length)) { attrs, range, _ in
            let text = escape(ns.substring(with: range))
            var style = ""
            if let c = attrs[.foregroundColor] as? NSColor, let s = c.usingColorSpace(.sRGB) {
                var rgb = (UInt32((s.redComponent * 255).rounded()) << 16) | (UInt32((s.greenComponent * 255).rounded()) << 8) | UInt32((s.blueComponent * 255).rounded())
                if let background { rgb = TerminalTheme.ensureContrast(rgb, against: background, atLeast: 4.5) }
                style += String(format: "color:#%06X;", rgb)
            }
            if let f = attrs[.font] as? NSFont {
                let traits = f.fontDescriptor.symbolicTraits
                if traits.contains(.bold) { style += "font-weight:bold;" }
                if traits.contains(.italic) { style += "font-style:italic;" }
            }
            out += style.isEmpty ? text : "<span style=\"\(style)\">\(text)</span>"
        }
        return out
    }
}

/// The page behind the code viewer and editor: a transparent `<textarea>` over a syntax-coloured `<pre>` (so typing,
/// selection, undo and the caret are the browser's own), line numbers on the left. It is built entirely by the app; the
/// only script on it is below, and file text only ever reaches it as JSON-quoted strings.
enum CodePage {
    static func page(theme: TerminalTheme, fontFamily: String, fontSize: CGFloat) -> String {
        func hex(_ c: UInt32) -> String { String(format: "#%06X", c) }
        let bg = hex(theme.bg), fg = hex(theme.fg)
        let gutter = hex(ColorMix.mix(theme.bg, theme.fg, 0.07)), gutterFg = hex(ColorMix.mix(theme.bg, theme.fg, 0.45)), rule = hex(ColorMix.mix(theme.bg, theme.fg, 0.20))
        let selection = hex(ColorMix.mix(theme.bg, theme.fg, 0.30))
        let family = fontFamily.isEmpty ? "ui-monospace, 'SF Mono', Menlo, monospace" : "'\(fontFamily.replacingOccurrences(of: "'", with: ""))', ui-monospace, Menlo, monospace"
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="color-scheme" content="\(theme.isDark ? "dark" : "light")">
        <style>
        :root { color-scheme: \(theme.isDark ? "dark" : "light"); --bg: \(bg); --fg: \(fg); --gutter: \(gutter); --gutter-fg: \(gutterFg); --rule: \(rule); --sel: \(selection); }
        html, body { margin: 0; height: 100%; background: var(--bg); overflow: hidden; }
        .box { position: absolute; inset: 0; background: var(--bg); }
        pre, textarea { font: \(Int(fontSize))px/1.45 \(family); tab-size: 4; margin: 0; letter-spacing: 0; white-space: pre; }
        #gut { position: absolute; left: 0; top: 0; bottom: 0; width: 52px; box-sizing: border-box; padding: 10px 10px 10px 0; text-align: right; color: var(--gutter-fg);
               background: var(--gutter); border-right: 1px solid var(--rule); overflow: hidden; user-select: none; -webkit-user-select: none; }
        #under { position: absolute; left: 52px; right: 0; top: 0; bottom: 0; padding: 10px 12px; box-sizing: border-box; overflow: hidden; color: var(--fg); pointer-events: none; }
        #ta { position: absolute; left: 52px; right: 0; top: 0; bottom: 0; width: calc(100% - 52px); height: 100%; box-sizing: border-box; padding: 10px 12px; border: 0; outline: 0; resize: none;
              background: transparent; color: transparent; caret-color: var(--fg); overflow: auto; }
        #ta::selection { background: var(--sel); color: transparent; }
        </style></head><body><div class="box"><pre id="gut">1</pre><pre id="under"><code id="code"></code></pre>
        <textarea id="ta" spellcheck="false" autocomplete="off" autocorrect="off" autocapitalize="off" wrap="off"></textarea></div>
        <script>
        (function () {
          var ta = document.getElementById('ta'), code = document.getElementById('code'), under = document.getElementById('under'), gut = document.getElementById('gut');
          var version = 0, lines = 0, hard = false;
          window.onerror = function (message, src, line) { post({ type: 'error', message: String(message) + ' @' + line }); };
          function post(m) { try { window.webkit.messageHandlers.tmacs.postMessage(m); } catch (e) {} }
          function esc(s) { return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;'); }
          function numbers() {
            var n = ta.value.split('\\n').length;
            if (n === lines) return; lines = n;
            var out = new Array(n); for (var i = 0; i < n; i++) out[i] = i + 1; gut.textContent = out.join('\\n');
          }
          function sync() { under.scrollTop = ta.scrollTop; under.scrollLeft = ta.scrollLeft; gut.scrollTop = ta.scrollTop; }
          function plain() { code.innerHTML = esc(ta.value) + '\\n'; }
          ta.addEventListener('scroll', sync);
          ta.addEventListener('input', function () { version++; plain(); numbers(); sync(); post({ type: 'input', text: ta.value, version: version }); });
          ta.addEventListener('keydown', function (e) {
            if (ta.readOnly || e.metaKey || e.ctrlKey || e.altKey) return;
            var s = ta.selectionStart, t = ta.value;
            if (e.key === 'Tab' && !e.shiftKey) {
              e.preventDefault();
              var col = s - (t.lastIndexOf('\\n', s - 1) + 1);
              document.execCommand('insertText', false, hard ? '\\t' : ' '.repeat(4 - col % 4));
            } else if (e.key === 'Tab' && e.shiftKey) {
              e.preventDefault();
              var ls = t.lastIndexOf('\\n', s - 1) + 1, k = 0;
              while (k < 4 && t[ls + k] === ' ') k++;
              if (k === 0 && t[ls] === '\\t') k = 1;
              if (k > 0) { ta.setSelectionRange(ls, ls + k); document.execCommand('delete'); }
            } else if (e.key === 'Enter' && !e.shiftKey) {
              e.preventDefault();
              var line = t.substring(t.lastIndexOf('\\n', s - 1) + 1, s), indent = /^[ \\t]*/.exec(line)[0];
              document.execCommand('insertText', false, '\\n' + indent);
            }
          });
          window.tmacs = {
            setContent: function (text, html, editable, useTabs, v) {
              version = v; hard = useTabs; ta.value = text; ta.readOnly = !editable;
              code.innerHTML = html + '\\n'; lines = 0; numbers(); ta.scrollTop = 0; ta.scrollLeft = 0; sync();
            },
            setHighlight: function (html, v) { if (v === version) { code.innerHTML = html + '\\n'; sync(); } },
            setEditable: function (editable) { ta.readOnly = !editable; },
            reveal: function (line) {
              var t = ta.value, idx = 0;
              for (var i = 1; i < line; i++) { var n = t.indexOf('\\n', idx); if (n < 0) break; idx = n + 1; }
              var end = t.indexOf('\\n', idx); if (end < 0) end = t.length;
              var lh = parseFloat(getComputedStyle(ta).lineHeight) || 18;
              ta.setSelectionRange(idx, end); ta.scrollTop = Math.max(0, (line - 4) * lh); sync();
            },
            focus: function () { ta.focus(); },
            text: function () { return ta.value; },
            lineCount: function () { return lines; }
          };
          post({ type: 'ready' });
        })();
        </script></body></html>
        """
    }
}

/// Diagnostics for the code page (read by the developer probe).
public enum CodePageDebug {
    nonisolated(unsafe) public static var log: [String] = []
    static func note(_ s: String) { log.append(s); if log.count > 200 { log.removeFirst(100) } }
}

/// Read-only or editable, syntax-coloured text in a WKWebView. Editing writes to `document.text`; outside changes
/// (reload, revert) are pushed in. JavaScript is enabled for this page only: it is the app's own static page, it never
/// loads anything, and all navigation is cancelled.
struct CodeWebView: NSViewRepresentable {
    let document: OpenDocument
    let editable: Bool

    func makeCoordinator() -> Coordinator { Coordinator(document) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WKWebView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 400, height: proposal.height ?? 300)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = MarkdownWebView.makeConfiguration()
        configuration.userContentController.add(WeakScriptHandler(context.coordinator), name: "tmacs")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        context.coordinator.webView = view
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let c = context.coordinator
        c.document = document
        c.editable = editable
        // Read what the page mirrors up front, so SwiftUI re-runs this method when it changes (reads made only after the
        // page is ready would register no dependency while it is still loading).
        _ = (document.text, document.revealLine, document.language)
        let prefs = Preferences.shared
        let style = "\(prefs.themeName)|\(prefs.fontName)|\(prefs.fontSize)"
        if c.style != style {
            c.style = style
            c.ready = false
            c.jsText = nil
            CodePageDebug.note("load page style=\(style)")
            view.loadHTMLString(CodePage.page(theme: prefs.theme, fontFamily: prefs.fontName, fontSize: CGFloat(prefs.fontSize)), baseURL: MarkdownWebView.baseURL)
        }
        c.push()
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "tmacs")
    }

    /// WebKit retains script handlers strongly; this keeps the coordinator from being retained by the web view.
    final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
        weak var target: Coordinator?
        init(_ target: Coordinator) { self.target = target }
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) { target?.receive(message) }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var document: OpenDocument
        var editable = false
        weak var webView: WKWebView?
        var style = ""
        var ready = false
        /// The text the page currently holds (nil until the first push) and the edit counter it reports.
        var jsText: String?
        var version = 0
        private var revealed = ""
        private var highlightTask: Task<Void, Never>?
        private var pushedEditable: Bool?

        init(_ document: OpenDocument) { self.document = document }

        func receive(_ message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "ready":
                CodePageDebug.note("ready (document \(document.name), \(document.text.count) chars, jsText=\(jsText?.count ?? -1))")
                ready = true
                push()
            case "input":
                guard let text = body["text"] as? String else { return }
                version = (body["version"] as? Int) ?? version + 1
                jsText = text
                if document.text != text { document.text = text }
                scheduleHighlight(delayed: true)
            case "error":
                scriptErrors.append((body["message"] as? String) ?? "?")
                CodePageDebug.note("script error: \(body["message"] ?? "?")")
            default: break
            }
        }

        /// Errors the page's script reported (for diagnostics and tests).
        var scriptErrors: [String] = []

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            // Only the page we load ourselves; links and everything else are refused.
            decisionHandler(navigationAction.navigationType == .other ? .allow : .cancel)
        }

        private func json(_ s: String) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: [s]), let text = String(data: data, encoding: .utf8) else { return "\"\"" }
            return String(text.dropFirst().dropLast())
        }

        /// Brings the page in line with the document (content, editability, line to show).
        func push() {
            guard ready, let view = webView else { return }
            let text = document.text
            if jsText != text {
                jsText = text
                version += 1
                revealed = ""
                let hard = document.language == "makefile" || document.path.hasSuffix("Makefile")
                pushedEditable = editable
                CodePageDebug.note("push setContent \(text.count) chars editable=\(editable)")
                view.evaluateJavaScript("tmacs.setContent(\(json(text)), \(json(HighlightedHTML.escape(text))), \(editable), \(hard), \(version));") { _, error in
                    if let error { CodePageDebug.note("setContent failed: \(error)") }
                    view.evaluateJavaScript("tmacs.lineCount() + ' lines, ' + document.getElementById('ta').value.length + ' chars'") { value, error in
                        CodePageDebug.note("after setContent: \(String(describing: value)) \(error.map { "\($0)" } ?? "") url=\(view.url?.absoluteString ?? "-") loading=\(view.isLoading)")
                    }
                }
                scheduleHighlight(delayed: false)
            } else if pushedEditable != editable {
                pushedEditable = editable
                view.evaluateJavaScript("tmacs.setEditable(\(editable));", completionHandler: nil)
                if editable { view.evaluateJavaScript("tmacs.focus();", completionHandler: nil) }
            }
            if let line = document.revealLine, revealed != "\(document.id)|\(line)" {
                revealed = "\(document.id)|\(line)"
                view.evaluateJavaScript("tmacs.reveal(\(line));", completionHandler: nil)
            }
        }

        private func scheduleHighlight(delayed: Bool) {
            highlightTask?.cancel()
            let snapshot = jsText ?? document.text
            let mine = version
            let theme = Preferences.shared.theme
            let themeBackground = theme.bg
            let (fontName, fontSize) = (Preferences.shared.fontName, CGFloat(Preferences.shared.fontSize))
            let language = document.language
            highlightTask = Task { @MainActor [weak self] in
                if delayed { try? await Task.sleep(for: .milliseconds(250)) }
                guard !Task.isCancelled, let owner = self else { return }
                HighlightEngine.shared.highlight(snapshot, language: language, dark: theme.isDark, fontName: fontName, fontSize: fontSize, foreground: theme.foregroundColor) { output in
                    guard let output else { return }
                    let html = HighlightedHTML.html(from: output.string, background: themeBackground)
                    Task { @MainActor in
                        guard owner.version == mine, owner.jsText == snapshot, let view = owner.webView else { return }
                        let script = "tmacs.setHighlight(\(owner.json(html)), \(mine));"
                        view.evaluateJavaScript(script, completionHandler: nil)
                    }
                }
            }
        }
    }
}
