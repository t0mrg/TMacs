import SwiftUI

/// Floating controls shown over a pane on hover: title, split right/down, zoom, close.
struct PaneChrome: View {
    var title: String
    var isZoomed: Bool
    var onSplitRight: () -> Void
    var onSplitDown: () -> Void
    var onZoom: () -> Void
    var onClose: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            if !title.isEmpty {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: 170, alignment: .leading)
                    .padding(.leading, 8).padding(.trailing, 4)
            }
            chromeButton("rectangle.split.2x1", "Split Right", action: onSplitRight)
            chromeButton("rectangle.split.1x2", "Split Down", action: onSplitDown)
            chromeButton(isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                         isZoomed ? "Unzoom Pane" : "Zoom Pane", action: onZoom)
            chromeButton("xmark", "Close Pane", action: onClose)
        }
        .padding(.horizontal, 3).padding(.vertical, 3)
        .background(Capsule().fill(Color.black.opacity(0.62)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
        .fixedSize()
    }

    private func chromeButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
