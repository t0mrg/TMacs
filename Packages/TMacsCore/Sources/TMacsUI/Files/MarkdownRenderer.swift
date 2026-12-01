import Foundation
import cmark_gfm
import cmark_gfm_extensions

/// GitHub-flavoured Markdown (tables, task lists, strikethrough, autolinks) to an HTML fragment.
/// Raw HTML in the document is not passed through (cmark's safe mode), so a file from a remote server cannot inject
/// markup or scripts into the preview.
enum MarkdownRenderer {
    static func html(from markdown: String) -> String {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT | CMARK_OPT_FOOTNOTES) else { return "" }
        defer { cmark_parser_free(parser) }
        for name in ["table", "strikethrough", "autolink", "tasklist"] {
            if let ext = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, ext) }
        }
        markdown.withCString { cmark_parser_feed(parser, $0, strlen($0)) }
        guard let doc = cmark_parser_finish(parser) else { return "" }
        defer { cmark_node_free(doc) }
        guard let cString = cmark_render_html(doc, CMARK_OPT_DEFAULT | CMARK_OPT_FOOTNOTES, cmark_parser_get_syntax_extensions(parser)) else { return "" }
        defer { free(cString) }
        return String(cString: cString)
    }

    /// A complete page for a WKWebView: the fragment plus theme-aware CSS. No JavaScript is needed (or allowed).
    static func page(from markdown: String, theme: TerminalTheme, fontSize: CGFloat = 15) -> String {
        page(body: html(from: markdown), theme: theme, fontSize: fontSize)
    }

    /// The same page around an already rendered body.
    static func page(body: String, theme: TerminalTheme, fontSize: CGFloat = 15) -> String {
        func hex(_ c: UInt32) -> String { String(format: "#%06X", c) }
        let bg = hex(theme.bg), fg = hex(theme.fg)
        let dim = hex(ColorMix.mix(theme.bg, theme.fg, 0.55))
        let rule = hex(ColorMix.mix(theme.bg, theme.fg, 0.25))
        let code = hex(ColorMix.mix(theme.bg, theme.fg, 0.10))
        let link = theme.isDark ? "#6CB6FF" : "#0B5FD1"
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="color-scheme" content="\(theme.isDark ? "dark" : "light")">
        <style>
        :root { color-scheme: \(theme.isDark ? "dark" : "light"); }
        body { background: \(bg); color: \(fg); font: \(Int(fontSize))px/1.6 -apple-system, "Helvetica Neue", sans-serif; margin: 0; padding: 24px 32px 64px; }
        .page { max-width: 860px; margin: 0 auto; }
        h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.6em 0 0.6em; }
        h1 { font-size: 2em; padding-bottom: .3em; border-bottom: 1px solid \(rule); } h2 { font-size: 1.5em; padding-bottom: .3em; border-bottom: 1px solid \(rule); }
        a { color: \(link); text-decoration: none; } a:hover { text-decoration: underline; }
        p, ul, ol, blockquote, pre, table { margin: 0 0 1em; }
        code, pre { font: 0.9em ui-monospace, "SF Mono", Menlo, monospace; }
        code { background: \(code); padding: .15em .35em; border-radius: 4px; }
        pre { background: \(code); padding: 14px 16px; border-radius: 8px; overflow-x: auto; } pre code { background: none; padding: 0; }
        blockquote { color: \(dim); border-left: 4px solid \(rule); padding: 0 1em; margin-left: 0; }
        table { border-collapse: collapse; display: block; overflow-x: auto; } th, td { border: 1px solid \(rule); padding: 6px 13px; } th { background: \(code); }
        hr { border: 0; border-top: 1px solid \(rule); margin: 1.5em 0; }
        img { max-width: 100%; } ul.contains-task-list, li.task-list-item { list-style: none; } input[type=checkbox] { margin-right: .5em; }
        </style></head><body><div class="page">\(body)</div></body></html>
        """
    }
}

/// Mixes two 0xRRGGBB colours (gamma space), `t` of the way from `a` to `b`.
enum ColorMix {
    static func mix(_ a: UInt32, _ b: UInt32, _ t: Double) -> UInt32 {
        func ch(_ shift: UInt32) -> UInt32 {
            let x = Double((a >> shift) & 0xff), y = Double((b >> shift) & 0xff)
            return UInt32((x + (y - x) * t).rounded())
        }
        return (ch(16) << 16) | (ch(8) << 8) | ch(0)
    }
}
