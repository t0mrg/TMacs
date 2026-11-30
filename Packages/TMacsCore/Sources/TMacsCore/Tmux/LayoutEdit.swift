import Foundation

/// Where to put a dragged pane relative to a target pane.
public enum PaneDropZone: Equatable, Sendable { case left, right, top, bottom, center }

/// Client-side layout surgery for moving panes. `join-pane` cannot move a pane inside its own window on older tmux
/// ("can't join a pane to its own window"), so the move is computed here and applied with `swap-pane` (to put the
/// panes in the right cells) followed by `select-layout` — both available in every tmux version.
public enum LayoutEdit {
    public struct Plan: Equatable, Sendable {
        /// The layout to apply with `select-layout`.
        public var layout: Layout
        /// `swap-pane -s a -t b` pairs that bring the panes into the new layout's cell order.
        public var swaps: [(PaneID, PaneID)]

        public static func == (a: Plan, b: Plan) -> Bool {
            a.layout == b.layout && a.swaps.count == b.swaps.count && zip(a.swaps, b.swaps).allSatisfy { $0 == $1 }
        }

        /// tmux commands, in order, that carry out the plan.
        public var commands: [String] {
            swaps.map { "swap-pane -d -s \($0.0) -t \($0.1)" } + ["select-layout \"\(layout.serialized())\""]
        }
    }

    /// Plans moving `source` next to `target` (edge zones). Returns nil if the move is impossible or pointless.
    /// The centre zone is not handled here: use `swap-pane`.
    public static func planMove(_ layout: Layout, source: PaneID, target: PaneID, zone: PaneDropZone) -> Plan? {
        guard zone != .center, source != target else { return nil }
        let ids = layout.root.paneIDs
        guard ids.contains(source), ids.contains(target) else { return nil }

        guard var root = remove(source, from: layout.root) else { return nil }
        guard root.paneIDs.contains(target) else { return nil }
        let axis: LayoutAxis = (zone == .left || zone == .right) ? .horizontal : .vertical
        let before = (zone == .left || zone == .top)
        guard let inserted = insert(source, beside: target, axis: axis, before: before, into: root) else { return nil }
        root = inserted
        root = reflow(root, to: layout.root.rect)

        let new = Layout(root: root)
        let order = root.paneIDs
        if sameShape(root, layout.root) { return nil }   // dropped where it already is

        // Permute panes among cells with swaps so the cell order matches the new layout's leaf order.
        var current = ids
        var swaps: [(PaneID, PaneID)] = []
        for i in 0..<order.count where current[i] != order[i] {
            guard let j = current.firstIndex(of: order[i]) else { return nil }
            swaps.append((current[i], current[j]))
            current.swapAt(i, j)
        }
        return Plan(layout: new, swaps: swaps)
    }

    // MARK: Tree surgery

    /// Removes a leaf; its space goes to the neighbouring sibling. Single-child splits collapse.
    static func remove(_ id: PaneID, from node: LayoutNode) -> LayoutNode? {
        guard case .split(let axis, let rect, var kids) = node else { return nil }   // a lone pane cannot be removed
        if let i = kids.firstIndex(where: { if case .pane(id, _) = $0 { true } else { false } }) {
            let freed = size(of: kids[i], axis) + 1
            kids.remove(at: i)
            let neighbour = i > 0 ? i - 1 : 0
            kids[neighbour] = resized(kids[neighbour], axis, by: freed)
            return collapse(axis, rect, kids)
        }
        for (i, kid) in kids.enumerated() where kid.paneIDs.contains(id) {
            guard case .split = kid, let replaced = remove(id, from: kid) else { return nil }
            kids[i] = replaced
            return collapse(axis, rect, kids)
        }
        return nil
    }

    private static func collapse(_ axis: LayoutAxis, _ rect: LayoutRect, _ kids: [LayoutNode]) -> LayoutNode {
        if kids.count == 1 { return kids[0] }
        // A child split with the parent's axis is merged into it (tmux never nests same-direction splits).
        var flat: [LayoutNode] = []
        for k in kids {
            if case .split(let a, _, let inner) = k, a == axis { flat += inner } else { flat.append(k) }
        }
        return .split(axis, rect, flat)
    }

    /// Splits the target leaf in two, the new pane taking half of it.
    static func insert(_ id: PaneID, beside target: PaneID, axis: LayoutAxis, before: Bool, into node: LayoutNode) -> LayoutNode? {
        switch node {
        case .pane(let pid, let r):
            guard pid == target else { return nil }
            let total = axis == .horizontal ? r.cols : r.rows
            guard total >= 3 else { return nil }
            let newSize = (total - 1) / 2
            let oldSize = total - 1 - newSize
            func rect(_ n: Int) -> LayoutRect { axis == .horizontal ? LayoutRect(x: r.x, y: r.y, cols: n, rows: r.rows) : LayoutRect(x: r.x, y: r.y, cols: r.cols, rows: n) }
            let moved = LayoutNode.pane(id, rect(newSize)), stay = LayoutNode.pane(pid, rect(oldSize))
            return .split(axis, r, before ? [moved, stay] : [stay, moved])
        case .split(let a, let r, let kids):
            for (i, kid) in kids.enumerated() where kid.paneIDs.contains(target) {
                // Target is a direct child leaf of a split along the same axis: add a sibling instead of nesting.
                if a == axis, case .pane(let pid, let kr) = kid, pid == target {
                    let total = a == .horizontal ? kr.cols : kr.rows
                    guard total >= 3 else { return nil }
                    let newSize = (total - 1) / 2, oldSize = total - 1 - newSize
                    func rect(_ n: Int) -> LayoutRect { a == .horizontal ? LayoutRect(x: kr.x, y: kr.y, cols: n, rows: kr.rows) : LayoutRect(x: kr.x, y: kr.y, cols: kr.cols, rows: n) }
                    let moved = LayoutNode.pane(id, rect(newSize)), stay = LayoutNode.pane(pid, rect(oldSize))
                    var out = kids
                    out.replaceSubrange(i...i, with: before ? [moved, stay] : [stay, moved])
                    return .split(a, r, out)
                }
                guard let replaced = insert(id, beside: target, axis: axis, before: before, into: kid) else { return nil }
                var out = kids
                out[i] = replaced
                return .split(a, r, out)
            }
            return nil
        }
    }

    // MARK: Geometry

    static func size(of node: LayoutNode, _ axis: LayoutAxis) -> Int {
        axis == .horizontal ? node.rect.cols : node.rect.rows
    }

    /// Grows (or shrinks) a node along `axis`; children are fixed up by `reflow`.
    static func resized(_ node: LayoutNode, _ axis: LayoutAxis, by delta: Int) -> LayoutNode {
        func grow(_ r: LayoutRect) -> LayoutRect {
            axis == .horizontal ? LayoutRect(x: r.x, y: r.y, cols: r.cols + delta, rows: r.rows) : LayoutRect(x: r.x, y: r.y, cols: r.cols, rows: r.rows + delta)
        }
        switch node {
        case .pane(let id, let r): return .pane(id, grow(r))
        case .split(let a, let r, var kids):
            if a == axis, !kids.isEmpty {
                kids[kids.count - 1] = resized(kids[kids.count - 1], axis, by: delta)   // same-axis split: last child absorbs it
            }
            return .split(a, grow(r), kids)
        }
    }

    /// Recomputes every rectangle top-down so children tile their parent exactly (one cell between siblings).
    static func reflow(_ node: LayoutNode, to rect: LayoutRect) -> LayoutNode {
        switch node {
        case .pane(let id, _): return .pane(id, rect)
        case .split(let axis, _, let kids):
            let total = axis == .horizontal ? rect.cols : rect.rows
            var sizes = kids.map { size(of: $0, axis) }
            // Make the sizes sum to the available space: the last child absorbs any difference.
            let want = total - (kids.count - 1)
            let diff = want - sizes.reduce(0, +)
            if diff != 0 { sizes[sizes.count - 1] += diff }
            var out: [LayoutNode] = []
            var cursor = axis == .horizontal ? rect.x : rect.y
            for (kid, s) in zip(kids, sizes) {
                let r = axis == .horizontal ? LayoutRect(x: cursor, y: rect.y, cols: s, rows: rect.rows)
                                            : LayoutRect(x: rect.x, y: cursor, cols: rect.cols, rows: s)
                out.append(reflow(kid, to: r))
                cursor += s + 1
            }
            return .split(axis, rect, out)
        }
    }

    /// True if both trees nest the same way with the same panes in the same order (sizes are ignored).
    private static func sameShape(_ a: LayoutNode, _ b: LayoutNode) -> Bool {
        switch (a, b) {
        case (.pane(let x, _), .pane(let y, _)): return x == y
        case (.split(let ax, _, let ka), .split(let bx, _, let kb)):
            return ax == bx && ka.count == kb.count && zip(ka, kb).allSatisfy { sameShape($0, $1) }
        default: return false
        }
    }
}
