import AppKit
import SwiftUI

/// The Settings window: appearance, terminal behaviour, and a shortcut reference.
public struct PreferencesView: View {
    public init() {}

    public var body: some View {
        TabView {
            AppearancePane().tabItem { Label("Appearance", systemImage: "paintpalette") }
            TerminalPane().tabItem { Label("Terminal", systemImage: "terminal") }
            ShortcutsPane().tabItem { Label("Shortcuts", systemImage: "command") }
        }
        .frame(width: 560, height: 430)
    }
}

private struct AppearancePane: View {
    @State private var prefs = Preferences.shared
    private var families: [String] { Preferences.monospacedFamilies }

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Colour scheme").font(.headline)
                List(TerminalTheme.all, selection: Binding(get: { prefs.themeName }, set: { if let n = $0 { prefs.themeName = n } })) { theme in
                    HStack(spacing: 8) {
                        Swatch(theme: theme)
                        Text(theme.name)
                    }
                    .tag(theme.id)
                }
                .frame(width: 200)
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("Font").font(.headline)
                Picker("Family", selection: $prefs.fontName) {
                    Text("System Monospaced").tag("")
                    ForEach(families, id: \.self) { Text($0).tag($0) }
                }
                HStack {
                    Stepper("Size: \(Int(prefs.fontSize)) pt", value: $prefs.fontSize, in: 8...36, step: 1)
                }
                Text("Window").font(.headline).padding(.top, 4)
                HStack {
                    Text("Opacity")
                    Slider(value: $prefs.windowOpacity, in: 0.3...1)
                    Text("\(Int((prefs.windowOpacity * 100).rounded()))%").monospacedDigit().frame(width: 40, alignment: .trailing)
                }
                Toggle("Blur background", isOn: $prefs.windowBlur).disabled(prefs.windowOpacity >= 0.999)
                HStack {
                    Text("Text contrast")
                    Slider(value: $prefs.textContrast, in: 1...7)
                    Text(prefs.textContrast <= 1.05 ? "Off" : String(format: "%.1f", prefs.textContrast)).monospacedDigit().frame(width: 40, alignment: .trailing)
                }
                .help("Lightens or darkens text a program colours too close to its background, so it stays readable in every theme.")
                HStack {
                    Text("Pane separation")
                    Slider(value: $prefs.paneContrast, in: 0...1)
                    Text("\(Int((prefs.paneContrast * 100).rounded()))%").monospacedDigit().frame(width: 40, alignment: .trailing)
                }
                .help("How clearly the gutter and borders set panes apart. Raise it if inactive panes blend together.")
                Text("Preview").font(.headline).padding(.top, 6)
                Preview(themeName: prefs.themeName, fontName: prefs.fontName, size: prefs.fontSize)
                Spacer()
                HStack { Spacer(); Button("Reset to Defaults") { prefs.resetToDefaults() } }
            }
        }
        .padding(20)
    }
}

private struct Swatch: View {
    let theme: TerminalTheme
    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(Color(nsColor: theme.backgroundColor)).frame(width: 18)
            ForEach([1, 2, 3, 4, 5, 6], id: \.self) { i in Rectangle().fill(Color(nsColor: TerminalTheme.color(theme.ansi[i]))) .frame(width: 6) }
        }
        .frame(height: 16).clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
    }
}

private struct Preview: View {
    let themeName: String, fontName: String, size: Double
    var body: some View {
        let t = TerminalTheme.named(themeName)
        let font: Font = fontName.isEmpty ? .system(size: CGFloat(size), design: .monospaced) : .custom(fontName, size: CGFloat(size))
        func c(_ i: Int) -> Color { Color(nsColor: TerminalTheme.color(t.ansi[i])) }
        return VStack(alignment: .leading, spacing: 2) {
            (Text("me@host").foregroundColor(c(2)) + Text(":") + Text("~/src").foregroundColor(c(4)) + Text("$ ls -l"))
            (Text("drwxr-xr-x  ") + Text("docs").foregroundColor(c(4)))
            (Text("-rw-r--r--  ") + Text("README.md"))
            (Text("error: ").foregroundColor(c(1)) + Text("not found ") + Text("warning").foregroundColor(c(3)))
        }
        .font(font)
        .foregroundColor(Color(nsColor: t.foregroundColor))
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: t.backgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.15)))
    }
}

private struct TerminalPane: View {
    @State private var prefs = Preferences.shared

    var body: some View {
        Form {
            Picker("Cursor", selection: $prefs.cursorShape) {
                ForEach(Preferences.CursorShape.allCases) { Text($0.rawValue.capitalized).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("Blinking cursor", isOn: $prefs.cursorBlink)
            Picker("Scrollback", selection: $prefs.scrollbackLines) {
                ForEach([1_000, 5_000, 10_000, 50_000, 100_000], id: \.self) { Text("\($0.formatted()) lines").tag($0) }
            }
            Picker("Bell", selection: $prefs.bell) {
                ForEach(Preferences.BellMode.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Use Option as Meta key", isOn: $prefs.optionAsMeta)
            Toggle("Confirm before closing a pane or tab", isOn: $prefs.confirmClose)
            Text("Scrollback is what each pane keeps in TMacs, and it is also seeded from tmux's history when a pane is shown. Scroll with the trackpad or mouse wheel; select text with the mouse and copy with ⌘C; search with ⌘F.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .padding(10)
    }
}

private struct ShortcutsPane: View {
    private let rows: [(String, String)] = [
        ("New tab", "⌘T"), ("Close pane", "⌘W"), ("Close tab", "⇧⌘W"), ("Rename tab", "⇧⌘R"),
        ("Next / previous tab", "⇧⌘]  /  ⇧⌘["), ("Select tab 1–9", "⌘1 … ⌘9"),
        ("Split right", "⌘D"), ("Split down", "⇧⌘D"), ("Zoom pane", "⇧⌘↩"),
        ("Next / previous pane", "⌘]  /  ⌘["), ("Move between panes", "⌥⌘ + arrow keys"),
        ("Find in pane", "⌘F"), ("Find next / previous", "⌘G  /  ⇧⌘G"),
        ("tmux prefix commands", "Ctrl-B, then the key (uses your tmux key bindings)"),
    ]
    var body: some View {
        List(rows, id: \.0) { row in
            HStack { Text(row.0); Spacer(); Text(row.1).foregroundStyle(.secondary).font(.system(.body, design: .monospaced)) }
        }
        .padding(10)
    }
}
