import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedPanelsTests: XCTestCase {
    private func line(_ text: String, x: Int, y: Int) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: 12, height: 6))!
    }

    private func recognize(label: String = "(b)", bothRules: Bool = true,
                           damaged: Bool = false, outer: Bool = false, missingLast: Bool = false) throws -> [PaperTablePanel]? {
        let frame = CGRect(x: 0, y: 0, width: 300, height: 75)
        let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 75, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.translateBy(x: 0, y: 75)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(frame)
        context.setFillColor(gray: 0, alpha: 1)
        var words: [TextLine] = []
        var rules: [CGRect] = []
        for x in [5, 105] {
            let rule = CGRect(x: CGFloat(x) + (outer ? 0.25 : 0), y: 19, width: 88, height: 1)
            if outer {
                context.fill(CGRect(x: x, y: 10, width: 1, height: 38))
                context.fill(CGRect(x: x + 87, y: 10, width: 1, height: 38))
            }
            if x == 5 || bothRules { rules.append(rule) }
            context.fill(CGRect(x: x + 28, y: 10, width: 1, height: 38))
            words.append(line("Name", x: x + 4, y: 11))
            words.append(line("A", x: x + 39, y: 11))
            words.append(line("B", x: x + 66, y: 11))
            for y in [23, 35] {
                words.append(line(y == 23 ? "Foo" : "Bar", x: x + 5, y: y))
                words.append(line("9", x: x + 39, y: y))
                words.append(line(damaged && x == 105 ? "text" : "10", x: x + 66, y: y))
            }
            words.append(line(x == 5 ? "(a)" : label, x: x, y: 54))
            words.append(line(x == 5 ? "Test" : "Train", x: x + 18, y: 54))
        }
        if missingLast {
            rules.append(CGRect(x: 205, y: 19, width: 88, height: 1))
            words.append(line("Other", x: 218, y: 54))
        }
        let view = try XCTUnwrap(ScannedCellContent(image: context.makeImage(), size: frame.size))
        return view.panels(in: frame, lines: Array(words.reversed()), rules: rules)
    }

    func testIndependentPanelsRoundTripWithoutInventingParentGrid() throws {
        let panels = try XCTUnwrap(recognize())
        XCTAssertEqual(panels.map(\.label), ["a", "b"])
        XCTAssertEqual(panels.map(\.caption), ["(a) Test", "(b) Train"])
        XCTAssertEqual(panels.map(\.table.columnCount), [3, 3])
        XCTAssertEqual(panels[1].table.rectangularRows[2], ["Bar", "9", "10"])
        XCTAssertFalse(panels[0].bounds.intersects(panels[1].bounds))
        let block = PaperBlock(.table, bounds: CGRect(x: 0, y: 0, width: 300, height: 75),
                               text: "Table 1. Results", tablePanels: panels)
        let data = try JSONEncoder().encode(block)
        let decoded = try JSONDecoder().decode(PaperBlock.self, from: data)
        XCTAssertNil(decoded.table)
        XCTAssertNil(decoded.tableRows)
        XCTAssertEqual(decoded.tablePanels?.map(\.label), ["a", "b"])
        let prior = PaperBlock(.table, bounds: block.bounds, text: "Table 2. Results")
        let old = try JSONEncoder().encode(prior)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("tablePanels"))
        XCTAssertNil(try JSONDecoder().decode(PaperBlock.self, from: old).tablePanels)
    }

    func testIncompletePanelsPreserveTheCrop() throws {
        XCTAssertNil(try recognize(label: "(c)"))
        XCTAssertNil(try recognize(label: "(a)"))
        XCTAssertNil(try recognize(bothRules: false))
        XCTAssertNil(try recognize(damaged: true))
        XCTAssertNil(try recognize(missingLast: true))
    }

    func testFractionalEdgesDoNotTurnOuterBordersIntoDividers() throws {
        XCTAssertEqual(try recognize(outer: true)?.map(\.table.columnCount), [3, 3])
    }

    func testAmbiguousTableNumberRequiresTwoSeparateReferences() {
        func detect(_ values: [String]) -> Int? {
            PageLayout.damagedTableLabel(in: values.enumerated().map { line($0.element, x: 0, y: $0.offset * 12) })
        }
        let caption = "Table |. Results on the test set"
        XCTAssertEqual(detect(["As shown in Table 1.", caption, "See Table 1 for details."]), 1)
        XCTAssertNil(detect([caption, "See Table 1."]))
        XCTAssertNil(detect([caption, "See Table 1.", "See Table 10."]))
        XCTAssertNil(detect([caption, "See Table 1.", "See Table 1.", "See Table I."]))
        XCTAssertNil(detect([caption, "See Table 1.", "See Table 1.", "Table 1. Other data"]))
    }
}
