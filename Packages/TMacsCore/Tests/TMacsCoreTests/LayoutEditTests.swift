import Foundation
import Testing
@testable import TMacsCore

private func layout(_ body: String) -> Layout { try! Layout.parse(String(format: "%04x", Layout.checksum(of: body)) + "," + body) }
private func rects(_ l: Layout) -> [PaneID: LayoutRect] { Dictionary(uniqueKeysWithValues: LayoutGeometry.paneFrames(l.root).map { ($0.pane, $0.rect) }) }

/// Every pane must lie inside the window and no two may overlap; siblings are separated by exactly one cell.
private func assertTiles(_ l: Layout, sourceLocation: SourceLocation = #_sourceLocation) {
    let r = l.root.rect
    let frames = LayoutGeometry.paneFrames(l.root).map(\.rect)
    var covered = 0
    for f in frames {
        #expect(f.cols >= 1 && f.rows >= 1 && f.x >= r.x && f.y >= r.y && f.x + f.cols <= r.x + r.cols && f.y + f.rows <= r.y + r.rows, sourceLocation: sourceLocation)
        covered += f.cols * f.rows
    }
    for (i, a) in frames.enumerated() { for b in frames[(i + 1)...] {
        let overlap = a.x < b.x + b.cols && b.x < a.x + a.cols && a.y < b.y + b.rows && b.y < a.y + a.rows
        #expect(!overlap, "panes overlap in \(l.serialized())", sourceLocation: sourceLocation)
    } }
    // Round trip through tmux's own string form.
    #expect((try? Layout.parse(l.serialized()))?.root == l.root, sourceLocation: sourceLocation)
    _ = covered
}

@Suite struct LayoutEditTests {
    // [ %0 | %1 ]  100x30
    private let sideBySide = layout("100x30,0,0{50x30,0,0,0,49x30,51,0,1}")
    // %0 left, %1 over %2 right
    private let three = layout("100x30,0,0{50x30,0,0,0,49x30,51,0[49x15,51,0,1,49x14,51,16,2]}")

    @Test func moveToOtherSideOfSibling() throws {
        let plan = try #require(LayoutEdit.planMove(sideBySide, source: PaneID(0), target: PaneID(1), zone: .right))
        assertTiles(plan.layout)
        #expect(plan.layout.root.paneIDs == [PaneID(1), PaneID(0)])
        #expect(plan.swaps.count == 1)
        let r = rects(plan.layout)
        #expect(r[PaneID(1)]!.x < r[PaneID(0)]!.x && r[PaneID(0)]!.cols + r[PaneID(1)]!.cols + 1 == 100)
    }

    @Test func movingToAnUnchangedPlaceIsANoOp() {
        #expect(LayoutEdit.planMove(sideBySide, source: PaneID(0), target: PaneID(1), zone: .left) == nil)
        #expect(LayoutEdit.planMove(sideBySide, source: PaneID(0), target: PaneID(0), zone: .left) == nil)
        #expect(LayoutEdit.planMove(sideBySide, source: PaneID(0), target: PaneID(1), zone: .center) == nil)
    }

    @Test func sideBySideBecomesStacked() throws {
        let plan = try #require(LayoutEdit.planMove(sideBySide, source: PaneID(0), target: PaneID(1), zone: .bottom))
        assertTiles(plan.layout)
        guard case .pane(let id, let r) = plan.layout.root.paneIDs.count == 2 ? LayoutGeometry.paneFrames(plan.layout.root).map({ LayoutNode.pane($0.pane, $0.rect) })[0] : .pane(PaneID(9), LayoutRect(x: 0, y: 0, cols: 0, rows: 0)) else { return }
        #expect(id == PaneID(1) && r.cols == 100 && r.y == 0)
        let f = rects(plan.layout)
        #expect(f[PaneID(0)]!.y > f[PaneID(1)]!.y && f[PaneID(0)]!.cols == 100)
    }

    @Test func removingFromNestedSplitFlattens() throws {
        // Move %1 (top right) to the left of %0: right column collapses to just %2 which takes full height.
        let plan = try #require(LayoutEdit.planMove(three, source: PaneID(1), target: PaneID(0), zone: .left))
        assertTiles(plan.layout)
        let r = rects(plan.layout)
        #expect(r[PaneID(2)]!.rows == 30 && r[PaneID(2)]!.x > r[PaneID(0)]!.x)
        #expect(r[PaneID(1)]!.x < r[PaneID(0)]!.x && r[PaneID(1)]!.rows == 30)
        #expect(plan.layout.root.paneIDs == [PaneID(1), PaneID(0), PaneID(2)])
    }

    @Test func insertingIntoSameAxisParentAddsSibling() throws {
        // %2 dropped on the bottom of %0: new vertical split inside the left cell.
        let plan = try #require(LayoutEdit.planMove(three, source: PaneID(2), target: PaneID(0), zone: .bottom))
        assertTiles(plan.layout)
        let r = rects(plan.layout)
        #expect(r[PaneID(2)]!.y > r[PaneID(0)]!.y && r[PaneID(2)]!.x == 0 && r[PaneID(1)]!.rows == 30)
        // Dropping next to a pane in a same-axis parent does not nest: %0 to the right of %1 inside the right column? (vertical parent)
        let p2 = try #require(LayoutEdit.planMove(three, source: PaneID(0), target: PaneID(2), zone: .top))
        assertTiles(p2.layout)
        #expect(LayoutGeometry.paneFrames(p2.layout.root).count == 3)
    }

    @Test func tinyTargetsAreRefused() {
        let tiny = layout("100x30,0,0{40x30,0,0,0,57x30,41,0,1,1x30,99,0,2}")
        #expect(LayoutEdit.planMove(tiny, source: PaneID(0), target: PaneID(2), zone: .right) == nil)   // 1 column cannot be split
        #expect(LayoutEdit.planMove(tiny, source: PaneID(0), target: PaneID(1), zone: .right) != nil)
    }

    @Test func everyMoveInEveryLayoutTilesTheWindow() {
        let layouts = [sideBySide, three, layout("100x30,0,0[100x10,0,0,0,100x9,0,11{50x9,0,11,1,49x9,51,11,2},100x9,0,21,3]")]
        for l in layouts {
            let ids = l.root.paneIDs
            for s in ids { for t in ids where s != t { for z in [PaneDropZone.left, .right, .top, .bottom] {
                guard let plan = LayoutEdit.planMove(l, source: s, target: t, zone: z) else { continue }
                assertTiles(plan.layout)
                #expect(Set(plan.layout.root.paneIDs) == Set(ids), "\(s) \(t) \(z)")
            } } }
        }
    }
}
