import SwiftUI
import TMacsCore

/// Frames (in the tab bar's own coordinate space) of everything in the bar that handles clicks. The rest of the bar
/// belongs to the window: dragging it moves the window, double-clicking it zooms the window.
struct HitFramesKey: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value += nextValue() }
}

extension View {
    func reportsHitFrame() -> some View {
        background(GeometryReader { g in Color.clear.preference(key: HitFramesKey.self, value: [g.frame(in: .named("tabbar"))]) })
    }
}

/// tmux windows as tabs: select, rename (double-click), close, add.
struct TabBarView: View {
    var controller: WorkspaceController
    /// Space reserved on the left for the window's traffic-light buttons (hidden title bar).
    var leadingInset: CGFloat = 0
    @State private var dropTarget: WindowID?

    var body: some View {
        let _ = Preferences.shared.themeName   // re-render when the theme changes
        HStack(spacing: 4) {
            Color.clear.frame(width: leadingInset, height: 1)
            ForEach(controller.state.orderedWindows) { window in
                TabItem(window: window,
                        isActive: controller.state.activeWindow == window.id,
                        isRenaming: controller.renamingWindow == window.id,
                        select: { controller.selectWindow(window.id) },
                        close: { controller.closeWindow(window.id) },
                        beginRename: { controller.renamingWindow = window.id },
                        commitRename: { name in
                            controller.renamingWindow = nil
                            controller.renameWindow(window.id, to: name)
                        },
                        cancelRename: { controller.renamingWindow = nil },
                        isDropTarget: dropTarget == window.id)
                    .reportsHitFrame()
                    .onDrag {
                        controller.draggingWindow = window.id
                        return NSItemProvider(object: "tmacs-window:\(window.id)" as NSString)
                    }
                    .onDrop(of: [.plainText], delegate: TabDropDelegate(target: window.id, controller: controller, hover: $dropTarget))
            }
            Button { controller.newWindow() } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(TabPalette.dim)
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("New Window")
            .reportsHitFrame()
            Spacer(minLength: 0)
            if let warning = controller.warningText {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11)).foregroundStyle(Color.orange).lineLimit(1).truncationMode(.tail)
                    .help(warning).padding(.trailing, 8)
            }
            Text(([controller.state.name, controller.statusText].filter { !$0.isEmpty }).joined(separator: " · "))
                .font(.system(size: 11)).foregroundStyle(TabPalette.faint).lineLimit(1)
                .padding(.trailing, 10)
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .coordinateSpace(name: "tabbar")
        .onPreferenceChange(HitFramesKey.self) { frames in
            MainActor.assumeIsolated { controller.tabBarHitFrames = frames }
        }
        .background(Color(nsColor: Theme.tabBarBackground))
        .overlay(alignment: .bottom) { Rectangle().fill(TabPalette.text.opacity(0.08)).frame(height: 1) }
        .environment(\.colorScheme, TabPalette.scheme)
        .ignoresSafeArea()
    }
}

/// Chrome colours derived from the active theme (read `Preferences.shared.themeName` in a view body to re-render on change).
enum TabPalette {
    static var text: Color { Color(nsColor: Theme.scheme.textColor) }
    static var dim: Color { Color(nsColor: Theme.scheme.dimColor) }
    static var faint: Color { Color(nsColor: Theme.scheme.faintColor) }
    static var scheme: ColorScheme { Theme.scheme.isDark ? .dark : .light }
}

private struct TabItem: View {
    let window: WindowState
    let isActive: Bool
    let isRenaming: Bool
    let select: () -> Void
    let close: () -> Void
    let beginRename: () -> Void
    let commitRename: (String) -> Void
    let cancelRename: () -> Void
    var isDropTarget = false

    @State private var hovering = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let _ = Preferences.shared.themeName
        HStack(spacing: 6) {
            Text("\(window.index + 1)")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(TabPalette.faint)
            if isRenaming {
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(TabPalette.text)
                    .frame(width: 110)
                    .focused($fieldFocused)
                    .onSubmit { commitRename(draft) }
                    .onExitCommand { cancelRename() }
                    .onAppear { draft = window.name; fieldFocused = true }
            } else {
                Text(window.name.isEmpty ? "window" : window.name)
                    .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(isActive ? TabPalette.text : TabPalette.dim)
                    .lineLimit(1)
                    .frame(maxWidth: 160)
            }
            indicator
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(TabPalette.dim)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(TabPalette.text.opacity(hovering ? 0.12 : 0)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(hovering || isActive ? 1 : 0)
            .help("Close Window")
        }
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 7).fill(TabPalette.text.opacity(isActive ? 0.13 : (hovering ? 0.06 : 0))))
        .contentShape(RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .leading) {
            if isDropTarget { Capsule().fill(Color.accentColor).frame(width: 3, height: 20).offset(x: -3) }
        }
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: beginRename)
        .onTapGesture(perform: select)
        .contextMenu {
            Button("Rename…", action: beginRename)
            Button("Close Window", action: close)
        }
    }

    @ViewBuilder private var indicator: some View {
        if window.isZoomed {
            Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(Color.accentColor).help("A pane is zoomed")
        }
        if window.hasBell {
            Circle().fill(Color.orange).frame(width: 6, height: 6).help("Bell")
        } else if window.hasActivity && !isActive {
            Circle().fill(Color.accentColor).frame(width: 6, height: 6).help("Activity")
        }
    }
}

/// Drop handling for tab reordering: the dragged tab takes the position of the tab it is dropped on.
private struct TabDropDelegate: DropDelegate {
    let target: WindowID
    let controller: WorkspaceController
    @Binding var hover: WindowID?

    func validateDrop(info: DropInfo) -> Bool { controller.draggingWindow != nil }
    func dropEntered(info: DropInfo) { if let d = controller.draggingWindow, d != target { hover = target } }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func dropExited(info: DropInfo) { if hover == target { hover = nil } }
    func performDrop(info: DropInfo) -> Bool {
        defer { hover = nil; controller.draggingWindow = nil }
        guard let source = controller.draggingWindow, source != target else { return false }
        controller.moveWindow(source, to: target)
        return true
    }
}
