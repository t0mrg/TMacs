import AppKit
import SwiftUI

/// A terminal colour scheme. Chrome colours (tab bar, dividers, overlays) are derived from it.
public struct TerminalTheme: Identifiable, Equatable, Sendable {
    public let id: String
    public let isDark: Bool
    let bg: UInt32, fg: UInt32
    /// The 16 ANSI colours (0-7 normal, 8-15 bright), as 0xRRGGBB.
    public let ansi: [UInt32]

    public var name: String { id }
    public var backgroundColor: NSColor { Self.color(bg) }
    public var foregroundColor: NSColor { Self.color(fg) }
    public var ansiColors: [NSColor] { ansi.map(Self.color) }

    /// Tab bar: a little further from the foreground than the terminal background.
    public var tabBarColor: NSColor { backgroundColor.blended(withFraction: isDark ? 0.35 : 0.06, of: .black) ?? backgroundColor }
    public var dividerColor: NSColor { backgroundColor.blended(withFraction: 0.22, of: foregroundColor) ?? foregroundColor }
    /// Text colours for chrome over `tabBarColor`.
    public var textColor: NSColor { foregroundColor.blended(withFraction: 0.05, of: backgroundColor) ?? foregroundColor }
    public var dimColor: NSColor { foregroundColor.blended(withFraction: 0.40, of: backgroundColor) ?? foregroundColor }
    public var faintColor: NSColor { foregroundColor.blended(withFraction: 0.60, of: backgroundColor) ?? foregroundColor }

    static func color(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 0xff) / 255, green: CGFloat((rgb >> 8) & 0xff) / 255, blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }

    public static let tmacsDark = TerminalTheme(id: "TMacs Dark", isDark: true, bg: 0x1E2025, fg: 0xD6DBE6, ansi: [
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

    public static var scheme: TerminalTheme { lock.withLock { _scheme } }

    static func update(scheme: TerminalTheme, fontName: String, fontSize: CGFloat, opacity: CGFloat, blur: Bool) {
        lock.withLock { _scheme = scheme; _fontName = fontName; _fontSize = fontSize; _opacity = opacity; _blur = blur }
    }

    /// Window background opacity (1 = opaque). Below 1 the window is see-through, blurred if `blur` is on.
    public static var opacity: CGFloat { lock.withLock { _opacity } }
    public static var blur: Bool { lock.withLock { _blur } }
    public static var isTranslucent: Bool { opacity < 0.999 }

    /// Theme background including the window opacity (what terminals and bars paint).
    public static var background: NSColor { scheme.backgroundColor.withAlphaComponent(opacity) }
    public static var foreground: NSColor { scheme.foregroundColor }
    public static var divider: NSColor { scheme.dividerColor }
    public static let accent = NSColor.controlAccentColor
    public static var tabBarBackground: NSColor { scheme.tabBarColor.withAlphaComponent(opacity) }

    /// The terminal font: the chosen family, or the system monospaced font.
    public static var font: NSFont {
        let (name, size) = lock.withLock { (_fontName, _fontSize) }
        if !name.isEmpty, let f = NSFont(name: name, size: size) { return f }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }
}
