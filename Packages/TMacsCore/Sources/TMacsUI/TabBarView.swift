import SwiftUI
import TMacsCore

/// tmux windows as tabs: select, rename (double-click), close, add.
struct TabBarView: View {
    var controller: WorkspaceController

    var body: some View {
        HStack(spacing: 4) {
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
                        cancelRename: { controller.renamingWindow = nil })
            }
            Button { controller.newWindow() } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("New Window")
            Spacer(minLength: 0)
            Text(controller.state.name)
                .font(.system(size: 11)).foregroundStyle(.tertiary)
                .padding(.trailing, 8)
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .background(Color(nsColor: Theme.tabBarBackground))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1) }
    }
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

    @State private var hovering = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text("\(window.index + 1)")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.tertiary)
            if isRenaming {
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 110)
                    .focused($fieldFocused)
                    .onSubmit { commitRename(draft) }
                    .onExitCommand { cancelRename() }
                    .onAppear { draft = window.name; fieldFocused = true }
            } else {
                Text(window.name.isEmpty ? "window" : window.name)
                    .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(isActive ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 160)
            }
            indicator
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.white.opacity(hovering ? 0.10 : 0)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(hovering || isActive ? 1 : 0)
            .help("Close Window")
        }
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(isActive ? 0.11 : (hovering ? 0.05 : 0))))
        .contentShape(RoundedRectangle(cornerRadius: 7))
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: beginRename)
        .onTapGesture(perform: select)
        .contextMenu {
            Button("Rename…", action: beginRename)
            Button("Close Window", action: close)
        }
    }

    @ViewBuilder private var indicator: some View {
        if window.hasBell {
            Circle().fill(Color.orange).frame(width: 6, height: 6).help("Bell")
        } else if window.hasActivity && !isActive {
            Circle().fill(Color.accentColor).frame(width: 6, height: 6).help("Activity")
        }
    }
}
