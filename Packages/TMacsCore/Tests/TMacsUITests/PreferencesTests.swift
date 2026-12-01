import AppKit
import Foundation
import Testing
import SwiftTerm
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
        #expect(p.bell == .off, "the bell must be off by default")
        #expect(p.cursorShape == .block && p.cursorBlink && p.optionAsMeta && !p.confirmClose && p.paneContrast == TerminalTheme.defaultSeparation)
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

    @Test func paletteIsReadableInEveryTheme() {
        for t in TerminalTheme.all {
            let bg = t.bg
            for (i, c) in t.ansi.enumerated() {
                #expect(TerminalTheme.contrast(c, bg) >= TerminalTheme.minimumANSIContrast - 0.05,
                        "\(t.id): ANSI \(i) (\(String(c, radix: 16))) has contrast \(TerminalTheme.contrast(c, bg)) on the background")
            }
            #expect(TerminalTheme.contrast(t.fg, bg) >= 7, "\(t.id) default text")
        }
        // The cases that were unreadable: white on a light theme, black on a dark one.
        let light = TerminalTheme.named("Solarized Light"), dark = TerminalTheme.tmacsDark
        #expect(TerminalTheme.contrast(light.ansi[7], light.bg) >= 3 && TerminalTheme.contrast(light.ansi[15], light.bg) >= 3)
        #expect(TerminalTheme.contrast(dark.ansi[0], dark.bg) >= 3)
        // Colours that were already readable are left alone.
        #expect(dark.ansi[1] == 0xCD3131)
    }

    @Test func tmacsDarkIsBlackAndPanesStandOutFromTheirBorders() {
        #expect(TerminalTheme.tmacsDark.bg == 0x000000)
        func rgb(_ c: NSColor) -> UInt32 {
            let s = c.usingColorSpace(.sRGB)!
            return (UInt32((s.redComponent * 255).rounded()) << 16) | (UInt32((s.greenComponent * 255).rounded()) << 8) | UInt32((s.blueComponent * 255).rounded())
        }
        for t in TerminalTheme.all {
            let gutter = rgb(t.gutterColor), border = rgb(t.borderColor), bg = t.bg
            #expect(TerminalTheme.contrast(gutter, bg) >= 1.25, "\(t.id): gutter vs pane background")
            #expect(TerminalTheme.contrast(border, gutter) >= 2.2, "\(t.id): pane border vs gutter")
            #expect(TerminalTheme.contrast(border, bg) >= 3.0, "\(t.id): pane border vs pane")
            #expect(TerminalTheme.contrast(rgb(t.tabBarColor), bg) >= 1.1, "\(t.id): tab bar vs pane")
        }
    }

    @Test func paneSeparationSliderStrengthensGutterAndBorders() {
        func rgb(_ c: NSColor) -> UInt32 {
            let s = c.usingColorSpace(.sRGB)!
            return (UInt32((s.redComponent * 255).rounded()) << 16) | (UInt32((s.greenComponent * 255).rounded()) << 8) | UInt32((s.blueComponent * 255).rounded())
        }
        for t in TerminalTheme.all {
            var last: (gutter: Double, border: Double) = (0, 0)
            for sep in [0.0, 0.3, 0.6, 1.0] {
                let g = rgb(t.gutterColor(separation: sep)), b = rgb(t.borderColor(separation: sep))
                let gutter = TerminalTheme.contrast(g, t.bg), border = TerminalTheme.contrast(b, g)
                #expect(gutter >= last.gutter - 0.01 && border >= last.border - 0.01, "\(t.id) at \(sep): gutter \(gutter) border \(border) should not weaken")
                last = (gutter, border)
            }
            // The default is clearly visible; the maximum is strong.
            let d = rgb(t.gutterColor(separation: 0.6))
            #expect(TerminalTheme.contrast(d, t.bg) >= 2.0, "\(t.id) default gutter")
            #expect(TerminalTheme.contrast(rgb(t.borderColor(separation: 0.6)), d) >= 2.9, "\(t.id) default border vs gutter")
            #expect(TerminalTheme.contrast(rgb(t.gutterColor(separation: 1)), t.bg) >= 2.9, "\(t.id) max gutter")
        }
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

    @Test func bellIsSilentByDefaultAndFollowsTheSetting() async throws {
        _ = NSApplication.shared
        let p = Preferences.shared
        let saved = p.bell
        defer { p.bell = saved }
        p.bell = .off
        let t = PaneTerminal(id: PaneID(1))
        #expect(t.view.bellStyle == .none)
        for (mode, style) in [(Preferences.BellMode.sound, BellStyle.sound), (.visual, .visual), (.both, .soundAndVisual), (.off, .none)] {
            p.bell = mode
            for _ in 0..<50 where t.view.bellStyle != style { try await Task.sleep(for: .milliseconds(20)) }
            #expect(t.view.bellStyle == style, "\(mode)")
        }
        // Unknown stored values fall back to off.
        let d = UserDefaults(suiteName: "tmacs-bell-" + UUID().uuidString)!
        d.set("loud", forKey: "bell")
        #expect(Preferences(defaults: d).bell == .off)
        Preferences.shared.themeName = Preferences.shared.themeName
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
        #expect(t.view.minimumContrastRatio == CGFloat(p.textContrast))
    }
}
