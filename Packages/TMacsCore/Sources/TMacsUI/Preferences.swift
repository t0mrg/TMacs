import AppKit
import Observation

/// User preferences, persisted in UserDefaults. Changing a value updates every open workspace immediately.
@MainActor @Observable
public final class Preferences {
    public static let shared = Preferences(defaults: .standard)

    public enum CursorShape: String, CaseIterable, Identifiable, Sendable {
        case block, underline, bar
        public var id: String { rawValue }
    }

    /// What the terminal does when a program rings the bell (BEL). Off by default.
    public enum BellMode: String, CaseIterable, Identifiable, Sendable {
        case off, sound, visual, both
        public var id: String { rawValue }
        public var title: String {
            switch self { case .off: "Off"; case .sound: "Sound"; case .visual: "Visual flash"; case .both: "Sound and flash" }
        }
    }

    private let defaults: UserDefaults

    public var themeName: String { didSet { save(themeName, "themeName"); push() } }
    /// Font family; empty means the system monospaced font.
    public var fontName: String { didSet { save(fontName, "fontName"); push() } }
    public var fontSize: Double { didSet { save(fontSize, "fontSize"); push() } }
    public var cursorShape: CursorShape { didSet { save(cursorShape.rawValue, "cursorShape") } }
    public var cursorBlink: Bool { didSet { save(cursorBlink, "cursorBlink") } }
    /// Lines of history each pane keeps in the app (in addition to tmux's own).
    public var scrollbackLines: Int { didSet { save(scrollbackLines, "scrollbackLines") } }
    /// Window background opacity, 0.3...1. Below 1 the window is translucent.
    public var windowOpacity: Double { didSet { save(windowOpacity, "windowOpacity"); push() } }
    /// Blur what is behind a translucent window.
    public var windowBlur: Bool { didSet { save(windowBlur, "windowBlur"); push() } }
    /// Minimum contrast ratio between text and its background (1 = leave colours as programs set them).
    public var textContrast: Double { didSet { save(textContrast, "textContrast") } }
    /// How strongly panes are separated by the gutter and their borders: 0 (subtle) to 1 (very strong).
    public var paneContrast: Double { didSet { save(paneContrast, "paneContrast"); push() } }
    public var bell: BellMode { didSet { save(bell.rawValue, "bell") } }
    public var optionAsMeta: Bool { didSet { save(optionAsMeta, "optionAsMeta") } }
    public var confirmClose: Bool { didSet { save(confirmClose, "confirmClose") } }

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        themeName = defaults.string(forKey: "themeName") ?? TerminalTheme.tmacsDark.id
        fontName = defaults.string(forKey: "fontName") ?? ""
        let size = defaults.double(forKey: "fontSize")
        fontSize = size >= 8 ? min(size, 36) : 13
        cursorShape = CursorShape(rawValue: defaults.string(forKey: "cursorShape") ?? "") ?? .block
        cursorBlink = defaults.object(forKey: "cursorBlink") as? Bool ?? true
        let sb = defaults.integer(forKey: "scrollbackLines")
        scrollbackLines = sb > 0 ? sb : 10_000
        let op = defaults.object(forKey: "windowOpacity") as? Double ?? 1
        windowOpacity = min(1, max(0.3, op))
        windowBlur = defaults.object(forKey: "windowBlur") as? Bool ?? true
        paneContrast = min(1, max(0, defaults.object(forKey: "paneContrast") as? Double ?? TerminalTheme.defaultSeparation))
        let tc = defaults.object(forKey: "textContrast") as? Double ?? 4.5
        textContrast = min(7, max(1, tc))
        bell = BellMode(rawValue: defaults.string(forKey: "bell") ?? "") ?? .off
        optionAsMeta = defaults.object(forKey: "optionAsMeta") as? Bool ?? true
        confirmClose = defaults.object(forKey: "confirmClose") as? Bool ?? false
        push()
    }

    public var theme: TerminalTheme { TerminalTheme.named(themeName) }

    private func save(_ value: Any, _ key: String) { defaults.set(value, forKey: key) }
    private func push() { Theme.update(scheme: theme, fontName: fontName, fontSize: CGFloat(fontSize), opacity: CGFloat(windowOpacity), blur: windowBlur, separation: paneContrast) }

    public func resetToDefaults() {
        themeName = TerminalTheme.tmacsDark.id; fontName = ""; fontSize = 13
        windowOpacity = 1; windowBlur = true; textContrast = 4.5; paneContrast = TerminalTheme.defaultSeparation; bell = .off; cursorShape = .block; cursorBlink = true; scrollbackLines = 10_000; optionAsMeta = true; confirmClose = false
    }

    /// Installed fixed-width font families (computed once; this walks every font).
    public static let monospacedFamilies: [String] = {
        let fm = NSFontManager.shared
        return fm.availableFontFamilies.filter { family in
            guard let member = fm.availableMembers(ofFontFamily: family)?.first, let name = member.first as? String,
                  let font = NSFont(name: name, size: 12) else { return false }
            return font.isFixedPitch
        }
    }()
}
