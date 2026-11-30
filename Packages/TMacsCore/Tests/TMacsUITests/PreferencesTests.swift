import AppKit
import Foundation
import Testing
import TMacsCore
@testable import TMacsUI

@MainActor
@Suite(.serialUI) struct PreferencesTests {
    private func freshDefaults() -> UserDefaults {
        let name = "tmacs-test-" + UUID().uuidString
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func defaultsAndPersistence() {
        let d = freshDefaults()
        let p = Preferences(defaults: d)
        #expect(p.themeName == "TMacs Dark" && p.fontName == "" && p.fontSize == 13 && p.scrollbackLines == 10_000)
        #expect(p.cursorShape == .block && p.cursorBlink && p.optionAsMeta && !p.confirmClose)
        p.themeName = "Nord"; p.fontSize = 15; p.cursorShape = .bar; p.scrollbackLines = 50_000; p.confirmClose = true
        let q = Preferences(defaults: d)
        #expect(q.themeName == "Nord" && q.fontSize == 15 && q.cursorShape == .bar && q.scrollbackLines == 50_000 && q.confirmClose)
        q.resetToDefaults()
        #expect(Preferences(defaults: d).themeName == "TMacs Dark")
        // Nonsense stored values fall back instead of breaking the UI.
        d.set("No Such Theme", forKey: "themeName"); d.set(2.0, forKey: "fontSize"); d.set("zigzag", forKey: "cursorShape")
        let r = Preferences(defaults: d)
        #expect(r.theme.id == "TMacs Dark" && r.fontSize == 13 && r.cursorShape == .block)
        Preferences.shared.themeName = Preferences.shared.themeName   // restore the global theme state the init above overwrote
    }

    @Test func builtInThemesAreDistinctAndReadable() {
        let all = TerminalTheme.all
        #expect(Set(all.map(\.id)).count == all.count && all.count >= 6)
        func luminance(_ c: NSColor) -> CGFloat {
            let s = c.usingColorSpace(.sRGB)!
            return 0.2126 * s.redComponent + 0.7152 * s.greenComponent + 0.0722 * s.blueComponent
        }
        for t in all {
            #expect(t.ansi.count == 16, "\(t.id)")
            #expect(abs(luminance(t.backgroundColor) - luminance(t.foregroundColor)) > 0.35, "\(t.id) foreground/background contrast")
            #expect((luminance(t.backgroundColor) < 0.5) == t.isDark, "\(t.id) isDark flag")
            // Chrome text must stay readable over the tab bar.
            #expect(abs(luminance(t.tabBarColor) - luminance(t.dimColor)) > 0.2, "\(t.id) dim chrome text")
        }
        #expect(TerminalTheme.named("nope") == .tmacsDark)
    }

    @Test func fontLookup() {
        #expect(!Preferences.monospacedFamilies.isEmpty)
        let saved = (Preferences.shared.fontName, Preferences.shared.fontSize)
        defer { Preferences.shared.fontName = saved.0; Preferences.shared.fontSize = saved.1 }
        Preferences.shared.fontName = "Menlo"; Preferences.shared.fontSize = 17
        #expect(Theme.font.familyName == "Menlo" && Theme.font.pointSize == 17)
        Preferences.shared.fontName = "No Such Font"
        #expect(Theme.font.isFixedPitch)   // falls back to the system monospaced font
    }

    @Test func terminalFollowsPreferences() async throws {
        _ = NSApplication.shared
        let p = Preferences.shared
        let saved = (p.themeName, p.cursorShape, p.scrollbackLines)
        defer { p.themeName = saved.0; p.cursorShape = saved.1; p.scrollbackLines = saved.2 }
        let t = PaneTerminal(id: PaneID(1))
        p.themeName = "Solarized Light"
        for _ in 0..<50 where t.view.nativeBackgroundColor != TerminalTheme.named("Solarized Light").backgroundColor { try await Task.sleep(for: .milliseconds(20)) }
        #expect(t.view.nativeBackgroundColor == TerminalTheme.named("Solarized Light").backgroundColor)
        #expect(t.view.nativeForegroundColor == TerminalTheme.named("Solarized Light").foregroundColor)
    }
}
