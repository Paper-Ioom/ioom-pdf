import XCTest
@testable import IoomPDF

final class SpanningFragmentBoundsTests: XCTestCase {
    func testRedrawUsesOnlyAUniqueNativeFragmentInOneColumn() {
        let size = CGSize(width: 600, height: 800)
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> TextLine {
            TextLine(text: text, bounds: CGRect(x: x, y: y, width: w, height: h))!
        }
        var columns: [TextLine] = []
        for row in 0..<8 {
            for x in [50, 310] {
                columns.append(line("A line of ordinary text in this column.", CGFloat(x), CGFloat(80 + row * 15), 230, 11))
            }
        }
        let damaged = line("tion", 0, 100, 450, 680)
        let repaired = line("tion", 50, 193, 19, 11)
        let different = line("tions", 50, 193, 23, 11)
        let acrossGutter = line("tion", 230, 193, 140, 11)
        let input = columns + [damaged]
        XCTAssertEqual(PageLayout.recoverSpanningFragment(in: input, size: size) { [repaired] }.last?.bounds, repaired.bounds)
        for redrawn in [[], [repaired, repaired], [different], [acrossGutter]] {
            XCTAssertEqual(PageLayout.recoverSpanningFragment(in: input, size: size) { redrawn }.last?.bounds, damaged.bounds)
        }
        XCTAssertEqual(PageLayout.recoverSpanningFragment(in: input + [repaired], size: size) { [repaired] }[columns.count].bounds,
                       damaged.bounds)
        _ = PageLayout.recoverSpanningFragment(in: columns, size: size) {
            XCTFail("A normal page must not require a redraw")
            return []
        }
    }
}
