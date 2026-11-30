import CoreGraphics

/// A draggable separator between two siblings of a split (one cell wide/tall in tmux's grid).
public struct DividerSpec: Equatable, Sendable {
    public var rect: LayoutRect          // in cells
    public var axis: LayoutAxis          // axis of the parent split
    /// The two neighbouring children, as pane ids at the edge next to the divider (for resizing).
    public var before: PaneID
    public var after: PaneID
}

/// Pure geometry derived from a layout: pane frames and divider rects in cell units.
public enum LayoutGeometry {
    public static func paneFrames(_ node: LayoutNode) -> [(pane: PaneID, rect: LayoutRect)] {
        switch node {
        case .pane(let id, let r): [(id, r)]
        case .split(_, _, let kids): kids.flatMap(paneFrames)
        }
    }

    public static func dividers(_ node: LayoutNode) -> [DividerSpec] {
        guard case .split(let axis, let r, let kids) = node else { return [] }
        var out: [DividerSpec] = []
        for i in 0..<max(0, kids.count - 1) {
            let a = kids[i].rect, b = kids[i + 1].rect
            let rect: LayoutRect
            switch axis {
            case .horizontal: rect = LayoutRect(x: a.x + a.cols, y: r.y, cols: max(0, b.x - (a.x + a.cols)), rows: r.rows)
            case .vertical:   rect = LayoutRect(x: r.x, y: a.y + a.rows, cols: r.cols, rows: max(0, b.y - (a.y + a.rows)))
            }
            // The pane adjacent to the divider on each side (last of the left/top child, first of the right/bottom).
            if let before = kids[i].paneIDs.last, let after = kids[i + 1].paneIDs.first {
                out.append(DividerSpec(rect: rect, axis: axis, before: before, after: after))
            }
        }
        return out + kids.flatMap(dividers)
    }

    /// Converts a cell rect to points given the cell size (origin top-left).
    public static func points(_ r: LayoutRect, cell: CGSize) -> CGRect {
        CGRect(x: CGFloat(r.x) * cell.width, y: CGFloat(r.y) * cell.height,
               width: CGFloat(r.cols) * cell.width, height: CGFloat(r.rows) * cell.height)
    }

    /// Whole cells that fit in a viewport.
    public static func cells(fitting size: CGSize, cell: CGSize) -> (cols: Int, rows: Int) {
        guard cell.width > 0, cell.height > 0 else { return (0, 0) }
        return (max(0, Int((size.width / cell.width).rounded(.down))), max(0, Int((size.height / cell.height).rounded(.down))))
    }
}
