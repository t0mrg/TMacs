import AppKit
import SwiftUI
import TMacsCore

/// The home screen: saved connections as cards, with search, favourites and add/edit.
public struct HomeView: View {
    let model: AppModel
    let openWorkspace: (WorkspaceRequest) -> Void
    let openFiles: (RemoteFileRequest) -> Void

    @State private var query = ""
    @State private var picking: SSHHostEntry?
    @State private var editing: HostSheetRequest?
    @State private var deleting: SSHHostEntry?
    @State private var errorText: String?

    public init(model: AppModel, openWorkspace: @escaping (WorkspaceRequest) -> Void, openFiles: @escaping (RemoteFileRequest) -> Void = { _ in }) {
        self.model = model; self.openWorkspace = openWorkspace; self.openFiles = openFiles
    }

    private var hosts: [SSHHostEntry] { model.filteredHosts(query) }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let e = model.loadError {
                Text(e).foregroundStyle(.red).padding()
            }
            if hosts.isEmpty { emptyState } else { grid }
        }
        .frame(minWidth: 560, minHeight: 380)
        .sheet(item: $picking) { host in
            SessionPickerView(model: model, host: host) { sessions in
                model.markConnected(host.alias)
                for s in sessions { openWorkspace(WorkspaceRequest(host: host.alias, session: s)) }
            }
        }
        .sheet(item: $editing) { req in
            HostEditorView(model: model, request: req)
        }
        .confirmationDialog("Delete “\(deleting?.alias ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { host in
            Button("Delete Connection", role: .destructive) {
                do { try model.delete(host.alias) } catch { errorText = error.localizedDescription }
            }
        } message: { _ in Text("Removes the entry from your ssh config. Remote tmux sessions are not affected.") }
        .alert("Could not complete", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK") {}
        } message: { Text(errorText ?? "") }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search connections", text: $query).textFieldStyle(.plain)
            Spacer()
            Button { editing = HostSheetRequest(host: nil) } label: { Label("New Connection", systemImage: "plus") }
                .keyboardShortcut("n")
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 320), spacing: 14)], spacing: 14) {
                ForEach(hosts) { host in
                    HostCard(host: host, meta: model.meta(host.alias),
                             onConnect: { picking = host },
                             onFavorite: { model.toggleFavorite(host.alias) })
                        .contextMenu {
                            Button("Connect…") { picking = host }
                            Button("Browse Files…") { model.markConnected(host.alias); openFiles(RemoteFileRequest(host: host.alias, path: "~")) }
                            Button(model.meta(host.alias).isFavorite ? "Remove from Favorites" : "Add to Favorites") { model.toggleFavorite(host.alias) }
                            Divider()
                            Button(host.isManaged ? "Edit…" : "View Details…") { editing = HostSheetRequest(host: host) }
                            Button("Copy ssh Command") { copy("ssh \(host.alias)") }
                            if host.isManaged { Divider(); Button("Delete…", role: .destructive) { deleting = host } }
                        }
                }
            }
            .padding(16)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "rectangle.connected.to.line.below").font(.system(size: 40)).foregroundStyle(.secondary)
            Text(query.isEmpty ? "No connections yet" : "No matches").font(.title3.weight(.semibold))
            Text(query.isEmpty ? "Add a server, or define hosts in ~/.ssh/config and they appear here." : "Try a different search.")
                .foregroundStyle(.secondary)
            if query.isEmpty { Button("New Connection") { editing = HostSheetRequest(host: nil) } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

struct HostSheetRequest: Identifiable {
    let id = UUID()
    let host: SSHHostEntry?
}

struct HostCard: View {
    let host: SSHHostEntry
    let meta: HostMetadata
    let onConnect: () -> Void
    let onFavorite: () -> Void
    @State private var hovering = false

    private var accent: Color { Self.color(named: meta.colorName) ?? Color.accentColor }

    var body: some View {
        Button(action: onConnect) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Circle().fill(accent).frame(width: 9, height: 9)
                    Text(host.alias).font(.headline).lineLimit(1)
                    Spacer(minLength: 4)
                    Button(action: onFavorite) {
                        Image(systemName: meta.isFavorite ? "star.fill" : "star")
                            .foregroundStyle(meta.isFavorite ? Color.yellow : Color.secondary)
                            .opacity(meta.isFavorite || hovering ? 1 : 0.35)
                    }
                    .buttonStyle(.plain)
                    .help(meta.isFavorite ? "Remove from favorites" : "Add to favorites")
                }
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    if !host.isManaged { Label("ssh config", systemImage: "doc.text").labelStyle(.titleAndIcon) }
                    Spacer()
                    Text(lastText)
                }
                .font(.caption).foregroundStyle(.tertiary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(hovering ? accent.opacity(0.7) : Color.primary.opacity(0.08), lineWidth: hovering ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private var subtitle: String {
        var s = ""
        if let u = host.user, !u.isEmpty { s += u + "@" }
        s += host.hostName ?? host.alias
        if let p = host.port, p != 22 { s += ":\(p)" }
        return s
    }

    private var lastText: String {
        guard let d = meta.lastConnected else { return "Never connected" }
        return d.formatted(.relative(presentation: .named))
    }

    static func color(named name: String?) -> Color? {
        switch name {
        case "red": .red; case "orange": .orange; case "yellow": .yellow; case "green": .green
        case "teal": .teal; case "blue": .blue; case "purple": .purple; case "pink": .pink
        default: nil
        }
    }
}
