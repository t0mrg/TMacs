import CoreGraphics
import Testing
@testable import TMacsCore

@Suite struct LayoutGeometryTests {
    @Test func frames() throws {
        let l = try Layout.parse(LayoutTests.nested)
        let f = LayoutGeometry.paneFrames(l.root)
        #expect(f.map(\.pane) == [PaneID(0), PaneID(4), PaneID(3), PaneID(1), PaneID(2)])
        #expect(f[2].rect == LayoutRect(x: 40, y: 0, cols: 39, rows: 48))
    }

    @Test func dividersAreTheOneCellGaps() throws {
        let l = try Layout.parse(LayoutTests.nested)
        let d = LayoutGeometry.dividers(l.root)
        // top-level: two vertical gaps at x=39 and x=79; plus one horizontal gap inside each stacked column
        #expect(d.count == 4)
        #expect(d.contains(DividerSpec(rect: LayoutRect(x: 39, y: 0, cols: 1, rows: 48), axis: .horizontal, before: PaneID(4), after: PaneID(3))))
        #expect(d.contains(DividerSpec(rect: LayoutRect(x: 79, y: 0, cols: 1, rows: 48), axis: .horizontal, before: PaneID(3), after: PaneID(1))))
        #expect(d.contains(DividerSpec(rect: LayoutRect(x: 0, y: 24, cols: 39, rows: 1), axis: .vertical, before: PaneID(0), after: PaneID(4))))
        #expect(d.allSatisfy { $0.rect.cols == 1 || $0.rect.rows == 1 })
    }

    @Test func singlePaneHasNoDividers() throws {
        #expect(LayoutGeometry.dividers(try Layout.parse(LayoutTests.single).root).isEmpty)
    }

    @Test func pointsAndFitting() {
        let cell = CGSize(width: 8, height: 16)
        #expect(LayoutGeometry.points(LayoutRect(x: 2, y: 3, cols: 10, rows: 5), cell: cell) == CGRect(x: 16, y: 48, width: 80, height: 80))
        let c = LayoutGeometry.cells(fitting: CGSize(width: 805, height: 399), cell: cell)
        #expect(c.cols == 100 && c.rows == 24)
        #expect(LayoutGeometry.cells(fitting: CGSize(width: 100, height: 100), cell: .zero) == (0, 0))
    }
}
