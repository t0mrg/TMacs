import AppKit
import SwiftUI

/// A terminal colour scheme. Chrome colours (tab bar, dividers, overlays) are derived from it.
public struct TerminalTheme: Identifiable, Equatable, Sendable {
    public let id: String
    public let isDark: Bool
    let bg: UInt32, fg: UInt32
    /// The 16 ANSI colours (0-7 normal, 8-15 bright), as 0xRRGGBB, already adjusted to be readable on `bg`.
    public let ansi: [UInt32]

    /// Every ANSI colour is moved (only as far as needed) to at least this contrast against the background, so
    /// "white" is not invisible on a light theme nor "black" on a dark one.
    static let minimumANSIContrast = 3.0
    /// The default text colour is nudged to at least this contrast (WCAG AAA) against the background.
    static let minimumTextContrast = 7.0

    init(id: String, isDark: Bool, bg: UInt32, fg: UInt32, ansi: [UInt32]) {
        self.id = id; self.isDark = isDark; self.bg = bg
        self.fg = Self.ensureContrast(fg, against: bg, atLeast: Self.minimumTextContrast)
        self.ansi = ansi.map { Self.ensureContrast($0, against: bg, atLeast: Self.minimumANSIContrast) }
    }

    public var name: String { id }
    public var backgroundColor: NSColor { Self.color(bg) }
    public var foregroundColor: NSColor { Self.color(fg) }
    public var ansiColors: [NSColor] { ansi.map(Self.color) }

    /// Tab bar: distinct from the terminal background (darker, or lighter when the background is already black).
    public var tabBarColor: NSColor {
        isBlack ? (backgroundColor.blended(withFraction: 0.09, of: .white) ?? backgroundColor)
                : (backgroundColor.blended(withFraction: isDark ? 0.35 : 0.06, of: .black) ?? backgroundColor)
    }
    /// How strongly panes are separated by default (0 = subtle, 1 = very strong); see `Preferences.paneContrast`.
    public static let defaultSeparation = 0.6

    /// The gutter around and between panes: clearly different from the pane background so panes read as separate.
    public var gutterColor: NSColor { gutterColor(separation: Self.defaultSeparation) }
    /// Line drawn round each pane: strong against both the pane and the gutter.
    public var borderColor: NSColor { borderColor(separation: Self.defaultSeparation) }
    public func gutterColor(separation: Double) -> NSColor { Self.color(gutterRGB(separation: separation)) }
    public func borderColor(separation: Double) -> NSColor { Self.color(borderRGB(separation: separation)) }

    /// Gutter contrast against the pane background: 1.15:1 at separation 0 up to 3:1 at 1 (more would leave no room for a border that stands out from it).
    func gutterRGB(separation: Double) -> UInt32 {
        let want = 1.15 + 1.85 * min(1, max(0, separation))
        return Self.firstBlend(from: bg, toward: fg, fractions: stride(from: 0.05, through: 0.80, by: 0.01)) { Self.contrast($0, bg) >= want }
    }
    /// Border contrast: 3:1 (vs the pane) and 2.2:1 (vs the gutter) at separation 0, up to 9:1 and 3.5:1 at 1.
    func borderRGB(separation: Double) -> UInt32 {
        let t = min(1, max(0, separation))
        let gutter = gutterRGB(separation: separation)
        let vsPane = 3.0 + 6.0 * t, vsGutter = 2.2 + 1.3 * t
        // Toward pure white/black rather than the text colour: some themes' text is too close to their background
        // to leave room for a border that stands out from the gutter.
        return Self.firstBlend(from: bg, toward: isDark ? 0xFFFFFF : 0x000000, fractions: stride(from: 0.10, through: 1.0, by: 0.01)) {
            Self.contrast($0, bg) >= vsPane && Self.contrast($0, gutter) >= vsGutter
        }
    }

    /// Mixes `from` toward `toward` by the first fraction that satisfies `accept` (or the last one tried).
    static func firstBlend(from: UInt32, toward: UInt32, fractions: StrideThrough<Double>, accept: (UInt32) -> Bool) -> UInt32 {
        var result = from
        for f in fractions {
            func ch(_ shift: UInt32) -> UInt32 {
                let a = Double((from >> shift) & 0xff), b = Double((toward >> shift) & 0xff)
                return UInt32((a + (b - a) * f).rounded())
            }
            result = (ch(16) << 16) | (ch(8) << 8) | ch(0)
            if accept(result) { return result }
        }
        return result
    }
    /// Text colours for chrome over `tabBarColor`.
    public var textColor: NSColor { foregroundColor.blended(withFraction: 0.05, of: backgroundColor) ?? foregroundColor }
    public var dimColor: NSColor { foregroundColor.blended(withFraction: 0.40, of: backgroundColor) ?? foregroundColor }
    public var faintColor: NSColor { foregroundColor.blended(withFraction: 0.60, of: backgroundColor) ?? foregroundColor }
    /// Selection highlight and the text drawn on it.
    public var selectionColor: NSColor { backgroundColor.blended(withFraction: 0.35, of: foregroundColor) ?? foregroundColor }

    private var isBlack: Bool { bg == 0x000000 }

    static func color(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 0xff) / 255, green: CGFloat((rgb >> 8) & 0xff) / 255, blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }

    // MARK: Contrast (WCAG relative luminance)

    static func luminance(_ rgb: UInt32) -> Double {
        func lin(_ v: UInt32) -> Double { let c = Double(v) / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin((rgb >> 16) & 0xff) + 0.7152 * lin((rgb >> 8) & 0xff) + 0.0722 * lin(rgb & 0xff)
    }

    public static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// Moves `color` away from `background` (toward black or white, whichever reaches the ratio) just far enough.
    static func ensureContrast(_ color: UInt32, against background: UInt32, atLeast ratio: Double) -> UInt32 {
        guard contrast(color, background) < ratio else { return color }
        func mix(_ target: UInt32, _ t: Double) -> UInt32 {
            func ch(_ shift: UInt32) -> UInt32 {
                let a = Double((color >> shift) & 0xff), b = Double((target >> shift) & 0xff)
                return UInt32((a + (b - a) * t).rounded())
            }
            return (ch(16) << 16) | (ch(8) << 8) | ch(0)
        }
        // Prefer the direction away from the background; fall back to the other if it cannot reach the ratio.
        let towardWhite = luminance(background) < 0.5
        for target in (towardWhite ? [UInt32(0xFFFFFF), 0x000000] : [UInt32(0x000000), 0xFFFFFF]) {
            guard contrast(target, background) >= ratio else { continue }
            var lo = 0.0, hi = 1.0
            for _ in 0..<20 { let m = (lo + hi) / 2; if contrast(mix(target, m), background) >= ratio { hi = m } else { lo = m } }
            return mix(target, hi)
        }
        return color
    }

    public static let tmacsDark = TerminalTheme(id: "TMacs Dark", isDark: true, bg: 0x000000, fg: 0xE2E6EE, ansi: [
        0x000000, 0xCD3131, 0x0DBC79, 0xE5E510, 0x2472C8, 0xBC3FBC, 0x11A8CD, 0xE5E5E5,
        0x666666, 0xF14C4C, 0x23D18B, 0xF5F543, 0x3B8EEA, 0xD670D6, 0x29B8DB, 0xFFFFFF])
    static let solarized: [UInt32] = [
        0x073642, 0xDC322F, 0x859900, 0xB58900, 0x268BD2, 0xD33682, 0x2AA198, 0xEEE8D5,
        0x002B36, 0xCB4B16, 0x586E75, 0x657B83, 0x839496, 0x6C71C4, 0x93A1A1, 0xFDF6E3]

    public static let all: [TerminalTheme] = [
        tmacsDark,
        TerminalTheme(id: "Solarized Dark", isDark: true, bg: 0x002B36, fg: 0x839496, ansi: solarized),
        TerminalTheme(id: "Solarized Light", isDark: false, bg: 0xFDF6E3, fg: 0x657B83, ansi: solarized),
        TerminalTheme(id: "Dracula", isDark: true, bg: 0x282A36, fg: 0xF8F8F2, ansi: [
            0x21222C, 0xFF5555, 0x50FA7B, 0xF1FA8C, 0xBD93F9, 0xFF79C6, 0x8BE9FD, 0xF8F8F2,
            0x6272A4, 0xFF6E6E, 0x69FF94, 0xFFFFA5, 0xD6ACFF, 0xFF92DF, 0xA4FFFF, 0xFFFFFF]),
        TerminalTheme(id: "Nord", isDark: true, bg: 0x2E3440, fg: 0xD8DEE9, ansi: [
            0x3B4252, 0xBF616A, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xB48EAD, 0x88C0D0, 0xE5E9F0,
            0x4C566A, 0xBF616A, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xB48EAD, 0x8FBCBB, 0xECEFF4]),
        TerminalTheme(id: "Gruvbox Dark", isDark: true, bg: 0x282828, fg: 0xEBDBB2, ansi: [
            0x282828, 0xCC241D, 0x98971A, 0xD79921, 0x458588, 0xB16286, 0x689D6A, 0xA89984,
            0x928374, 0xFB4934, 0xB8BB26, 0xFABD2F, 0x83A598, 0xD3869B, 0x8EC07C, 0xEBDBB2]),
        TerminalTheme(id: "One Light", isDark: false, bg: 0xFAFAFA, fg: 0x383A42, ansi: [
            0x383A42, 0xE45649, 0x50A14F, 0xC18401, 0x4078F2, 0xA626A4, 0x0184BC, 0xA0A1A7,
            0x4F525E, 0xE06C75, 0x98C379, 0xE5C07B, 0x61AFEF, 0xC678DD, 0x56B6C2, 0xFFFFFF]),
    ]

    public static func named(_ name: String) -> TerminalTheme { all.first { $0.id == name } ?? tmacsDark }
}

/// The active theme and font, readable from any thread. `Preferences` is the only writer.
public enum Theme {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _scheme = TerminalTheme.tmacsDark
    nonisolated(unsafe) private static var _fontName = ""
    nonisolated(unsafe) private static var _fontSize: CGFloat = 13
    nonisolated(unsafe) private static var _opacity: CGFloat = 1
    nonisolated(unsafe) private static var _blur = true
    nonisolated(unsafe) private static var _separation = TerminalTheme.defaultSeparation

    public static var scheme: TerminalTheme { lock.withLock { _scheme } }

    static func update(scheme: TerminalTheme, fontName: String, fontSize: CGFloat, opacity: CGFloat, blur: Bool, separation: Double) {
        lock.withLock { _scheme = scheme; _fontName = fontName; _fontSize = fontSize; _opacity = opacity; _blur = blur; _separation = separation }
    }

    /// Window background opacity (1 = opaque). Below 1 the window is see-through, blurred if `blur` is on.
    public static var opacity: CGFloat { lock.withLock { _opacity } }
    public static var blur: Bool { lock.withLock { _blur } }
    public static var isTranslucent: Bool { opacity < 0.999 }

    /// Theme background including the window opacity (what terminals and bars paint).
    public static var background: NSColor { scheme.backgroundColor.withAlphaComponent(opacity) }
    public static var foreground: NSColor { scheme.foregroundColor }
    public static var separation: Double { lock.withLock { _separation } }
    public static var divider: NSColor { scheme.borderColor(separation: separation) }
    /// Gutter colour (with window opacity applied).
    public static var gutter: NSColor { scheme.gutterColor(separation: separation).withAlphaComponent(opacity) }
    public static let accent = NSColor.controlAccentColor
    public static var tabBarBackground: NSColor { scheme.tabBarColor.withAlphaComponent(opacity) }

    /// The terminal font: the chosen family, or the system monospaced font.
    public static var font: NSFont {
        let (name, size) = lock.withLock { (_fontName, _fontSize) }
        if !name.isEmpty, let f = NSFont(name: name, size: size) { return f }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }
}
