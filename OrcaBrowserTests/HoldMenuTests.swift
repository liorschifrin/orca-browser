import CoreGraphics
import Testing
@testable import OrcaBrowser

@MainActor
struct HoldMenuTests {
    @Test func theListFitsTheScreenAndReadsTopDown() {
        let screen = CGRect(x: 0, y: 60, width: 400, height: 750)
        let above = HoldMenu.frame(rows: 3, anchor: CGRect(x: 20, y: 700, width: 44, height: 44), in: screen)
        #expect(above.minX == 20 && above.maxY == 692)
        let below = HoldMenu.frame(rows: 3, anchor: CGRect(x: 0, y: 150, width: 400, height: 14), in: screen)
        #expect(below.minY == 172 && below.midX == 200)
        for frame in [above, below] {
            #expect(screen.contains(frame))
            #expect(HoldMenu.row(at: CGPoint(x: frame.midX, y: frame.minY + 5), in: frame, rows: 3) == 0)
            #expect(HoldMenu.row(at: CGPoint(x: frame.midX, y: frame.maxY - 5), in: frame, rows: 3) == 2)
        }
    }
}
