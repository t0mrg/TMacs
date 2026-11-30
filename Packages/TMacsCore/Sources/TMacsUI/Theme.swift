import AppKit
import SwiftUI

/// Colours and fonts shared by the workspace. A real theme system arrives with #46.
public enum Theme {
    public static let background = NSColor(srgbRed: 0.118, green: 0.125, blue: 0.145, alpha: 1)
    public static let foreground = NSColor(srgbRed: 0.84, green: 0.86, blue: 0.90, alpha: 1)
    public static let divider = NSColor(srgbRed: 0.30, green: 0.32, blue: 0.37, alpha: 1)
    public static let accent = NSColor.controlAccentColor
    public static let tabBarBackground = NSColor(srgbRed: 0.09, green: 0.095, blue: 0.11, alpha: 1)

    public static var font: NSFont { NSFont.monospacedSystemFont(ofSize: 13, weight: .regular) }
}
