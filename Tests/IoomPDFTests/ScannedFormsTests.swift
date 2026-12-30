import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedFormsTests: XCTestCase {
    private let size = CGSize(width: 340, height: 220)

    private func raster(_ scale: Int, draw: (CGContext) -> Void) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 340 * scale, height: 220 * scale,
                                              bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        draw(context)
        return try XCTUnwrap(context.makeImage())
    }

    private func label(_ text: String, _ x: Int, _ y: Int) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: 32, height: 8))!
    }

    private func closedList(_ context: CGContext, x: Int, y: Int, width: Int, count: Int = 4) {
        context.setFillColor(gray: 0.83, alpha: 1)
        for i in 0...count { context.fill(CGRect(x: x, y: y + i * 16, width: width, height: 1)) }
        for side in [x, x + width - 1] {
            context.fill(CGRect(x: side, y: y, width: 1, height: count * 16))
        }
    }

    func testStackedBoxesWithMatchingEdgesKeepSeparateHeaders() throws {
        for gap in [16, 32] {
            let second = 10 + 64 + gap
            let image = try raster(2) { context in
                closedList(context, x: 24, y: 10, width: 285)
                closedList(context, x: 24, y: second, width: 285)
            }
            let firstRows = (0..<4).map { label("A\($0)", 40, 14 + $0 * 16) }
            let otherRows = (0..<4).map { label("B\($0)", 40, second + 4 + $0 * 16) }
            let lines = firstRows + otherRows
            let found = ScannedTable.forms(in: image, size: size, lines: lines, excluding: [])
            XCTAssertEqual(found.compactMap(\.inferred).map(\.rectangularRows),
                           [firstRows.map { [$0.text] }, otherRows.map { [$0.text] }])
            let next = ScannedTable.forms(in: image, size: size, lines: lines, excluding: Array(found.prefix(1)))
            XCTAssertEqual(next.first?.inferred?.rectangularRows, otherRows.map { [$0.text] })
        }
    }

    func testBlankRowsWithContinuousBordersStayInOneBox() throws {
        let image = try raster(2) { closedList($0, x: 24, y: 10, width: 285, count: 10) }
        let lines = (0..<10).filter { !(4...5).contains($0) }.map { label("Entry", 40, 14 + $0 * 16) }
        let found = ScannedTable.forms(in: image, size: size, lines: lines, excluding: [])
        XCTAssertEqual(found.count, 1)
        let rows = try XCTUnwrap(found.first?.inferred?.rectangularRows)
        XCTAssertEqual(rows.count, 10)
        XCTAssertEqual(rows.filter { $0 == [""] }.count, 2)
    }

    func testSideBySideBoxesRetainBothRulesOnEachScanline() throws {
        for scale in [1, 3] {
            let image = try raster(scale) { context in
                closedList(context, x: 12, y: 20, width: 101)
                closedList(context, x: 180, y: 20, width: 145)
            }
            let lines = (0..<4).flatMap { i in
                [label("Left", 24, 24 + i * 16), label("Right", 194, 24 + i * 16)]
            }
            let found = ScannedTable.forms(in: image, size: size, lines: lines, excluding: [])
            XCTAssertEqual(found.compactMap { $0.inferred?.rows.first?.cells.first?.text }, ["Left", "Right"])
        }
    }

    func testExpandedOpenGridCannotOverlapEarlierForm() throws {
        let image = try raster(2) { context in
            closedList(context, x: 24, y: 10, width: 151)
            for y in [86, 116, 146] { context.fill(CGRect(x: 24, y: y, width: 290, height: 1)) }
            for x in [110, 205] { context.fill(CGRect(x: x, y: 86, width: 1, height: 95)) }
        }
        let list = (0..<4).map { label("Label", 36, 14 + 16 * $0) }
        let records = [96, 126, 156].flatMap { y in
            [label("Code", 40, y), label("Type", 145, y), label("Value", 245, y)]
        }
        let found = ScannedTable.forms(in: image, size: size, lines: list + records, excluding: [])
        XCTAssertEqual(found.compactMap(\.inferred).map(\.columnCount), [1])
        XCTAssertTrue(ScannedTable.forms(in: image, size: size, lines: list + records, excluding: found).isEmpty)
    }

    func testTintedListNeedsBothSidesAndPopulatedBands() throws {
        let lines = (0..<5).map { label("Label \($0)", 50, 30 + $0 * 28) }
        for closed in [true, false] {
            let image = try raster(2) { context in
                context.setFillColor(gray: 0.88, alpha: 1)
                context.fill(CGRect(x: 40, y: 20, width: 240, height: 140))
                context.setFillColor(gray: 0.3, alpha: 1)
                for i in 0...5 { context.fill(CGRect(x: 40, y: 20 + 28 * i, width: 240, height: 1)) }
                if closed {
                    for x in [40, 279] { context.fill(CGRect(x: x, y: 20, width: 1, height: 140)) }
                }
            }
            let forms = ScannedTable.forms(in: image, size: size, lines: lines, excluding: [])
            XCTAssertEqual(forms.count, closed ? 1 : 0)
            if closed {
                XCTAssertEqual(forms.first?.inferred?.rectangularRows, lines.map { [$0.text] })
                XCTAssertTrue(ScannedTable.forms(in: image, size: size, lines: lines, excluding: forms).isEmpty)
                let sparse = Array(lines.prefix(2)) + [label("a", 30, 170), label("b", 30, 190)]
                XCTAssertTrue(ScannedTable.forms(in: image, size: size, lines: sparse, excluding: []).isEmpty)
            }
        }
    }

    func testPartialSeparatorsPreserveSpansAndSplitOCRWords() throws {
        let left = label("Class", 38, 28), right = label("Item", 170, 28)
        var header = TextLine(text: "Class Item", bounds: left.bounds.union(right.bounds))!
        header.wordBoxes = [left.bounds, right.bounds]
        let lines = [header, label("Group", 38, 71), label("Name", 38, 83),
                     label("A", 170, 58), label("B", 170, 88), label("Section", 136, 117),
                     label("Other", 38, 148), label("C", 170, 148)]
        for scale in [1, 2, 3] {
            let image = try raster(scale) { context in
                context.setFillColor(gray: 0.52, alpha: 1)
                context.fill(CGRect(x: 24, y: 20, width: 284, height: 30))
                context.setFillColor(gray: 0.45, alpha: 1)
                for y in [20, 50, 110, 140, 170] { context.fill(CGRect(x: 24, y: y, width: 285, height: 1)) }
                for x in [24, 308] { context.fill(CGRect(x: x, y: 20, width: 1, height: 150)) }
                context.fill(CGRect(x: 125, y: 50, width: 1, height: 60))
                context.fill(CGRect(x: 125, y: 140, width: 1, height: 30))
                context.fill(CGRect(x: 125, y: 80, width: 184, height: 1))
            }
            let form = try XCTUnwrap(ScannedTable.forms(in: image, size: size, lines: lines.reversed(),
                                                         excluding: []).first?.inferred)
            XCTAssertEqual(form.rectangularRows, [["Class", "Item"], ["Group Name", "A"], ["", "B"],
                                                  ["Section", ""], ["Other", "C"]])
            XCTAssertEqual(form.rows[1].cells[0].rowSpan, 2)
            XCTAssertEqual(form.rows[2].cells[0].rowSpan, 0)
            XCTAssertEqual(form.rows[3].cells[0].columnSpan, 2)
        }
    }

    func testFaintOpenGridRequiresRulesExtendingThroughLastRecord() throws {
        let lines = [28, 72, 110, 160].flatMap { y in
            [label("Code", 40, y), label("Type", 145, y), label("Value", 245, y)]
        }
        for short in [true, false] {
            let image = try raster(3) { context in
                context.setFillColor(gray: 0.93, alpha: 1)
                for y in [48, 96, 144] { context.fill(CGRect(x: 24, y: y, width: 290, height: 1)) }
                for x in [110, 205] {
                    context.fill(CGRect(x: x, y: 48, width: 1, height: short ? 96 : 135))
                }
            }
            let forms = ScannedTable.forms(in: image, size: size, lines: lines, excluding: [])
            XCTAssertEqual(forms.count, short ? 0 : 1)
            if !short {
                XCTAssertEqual(forms.first?.inferred?.rectangularRows,
                               Array(repeating: ["Code", "Type", "Value"], count: 4))
            }
        }
    }
}

extension ScannedFormsTests {
    func testInterruptedRuleAtSupportThresholdSurvivesEveryProbePhase() throws {
        let lines = (0..<4).map { label("Row \($0)", 42, 24 + $0 * 16) }
        for left in [16, 20, 24] {
            let image = try raster(2) { context in
                context.setFillColor(gray: 0, alpha: 1)
                for x in [left, left + 88] {
                    context.fill(CGRect(x: x, y: 20, width: 1, height: 65))
                }
                for y in [20, 36, 52, 68, 84] {
                    // Exactly 18 of 21 probes between the two rails hit.
                    for i in 0..<21 where ![5, 11, 16].contains(i) {
                        context.fill(CGRect(x: left + 4 * (i + 1), y: y, width: 1, height: 1))
                    }
                }
            }
            let result = ScannedTable.forms(in: image, size: size, lines: lines, excluding: [])
            XCTAssertEqual(result.first?.inferred?.rectangularRows, lines.map { [$0.text] })
        }
    }

    func testMinimumLengthVerticalRulesSurviveEverySamplingOffset() throws {
        // At one pixel per point the minimum is clamped to 28 pixels.
        for start in 8..<36 {
            let image = try raster(1) { context in
                context.setFillColor(gray: 0, alpha: 1)
                for y in [start, start + 13, start + 27] {
                    context.fill(CGRect(x: 20, y: y, width: 241, height: 1))
                }
                for x in [20, 80, 140, 200, 260] {
                    context.fill(CGRect(x: x, y: start, width: 1, height: 28))
                }
            }
            let tables = ScannedTable.detect(in: image, size: size)
            XCTAssertEqual(tables.first?.grid.columns.count, 5, "offset \(start)")
        }
    }

    func testFaintContinuationRequiresCommonRailStartsAndRegularPitch() throws {
        for scale in [1, 2, 4] {
            func detected(start: Int, uneven: Bool = false) throws -> [ScannedTable] {
                let image = try raster(scale) { context in
                    context.setFillColor(gray: 0.81, alpha: 1)
                    for y in [40, 60, uneven ? 86 : 80, 100, 120, 140] {
                        context.fill(CGRect(x: 20, y: y, width: 281, height: 1))
                    }
                    for x in [20, 140, 300] {
                        let y = x == 140 ? start : 20
                        context.fill(CGRect(x: x, y: y, width: 1, height: 141 - y))
                    }
                }
                return ScannedTable.detect(in: image, size: size)
            }
            let table = try XCTUnwrap(detected(start: 20).first)
            XCTAssertEqual(table.grid.columns.count, 3)
            XCTAssertEqual(table.grid.rows.count, 7)
            XCTAssertEqual(table.bounds.minY, 20, accuracy: 0.5)
            XCTAssertTrue(try detected(start: 30).isEmpty)
            XCTAssertTrue(try detected(start: 20, uneven: true).isEmpty)
        }
    }

    func testShortGridMustBeClosedWithMultipleIndependentColumns() throws {
        func detect(_ xs: [Int], broken: Bool = false) throws -> [ScannedTable] {
            let image = try raster(2) { context in
                context.setFillColor(gray: 0, alpha: 1)
                for y in [20, 40, 60] { context.fill(CGRect(x: 20, y: y, width: 241, height: 1)) }
                for x in xs {
                    context.fill(CGRect(x: x, y: 20, width: 1, height: broken && x == 80 ? 20 : 41))
                }
            }
            return ScannedTable.detect(in: image, size: size)
        }
        let rails = [20, 80, 140, 200, 260]
        let grid = try XCTUnwrap(detect(rails).first)
        XCTAssertTrue(try detect([20, 140, 260]).isEmpty)
        XCTAssertTrue(try detect(rails, broken: true).isEmpty)
        var words = [label("Key", 30, 24), label("Data", 90, 24), label("A", 30, 55), label("B", 90, 46)]
        XCTAssertEqual(grid.recognize(words)?.rows.count, 2)
        words[2] = label("A", 30, 37)
        XCTAssertNil(grid.recognize(words))
    }

    func testBandedRowsRequireAlignedTextAndDistinctBackgrounds() throws {
        let lines = [label("Style", 31, 26), label("Sample", 131, 26), label("Code", 230, 26),
                     label("plain", 31, 46), label("hello", 131, 46), label("A", 230, 46),
                     label("bold", 31, 66), label("world", 131, 66), label("B", 230, 66)]
        func find(_ levels: [CGFloat], words: [TextLine]) throws -> [ScannedTable] {
            let image = try raster(3) { context in
                for (i, level) in levels.enumerated() {
                    context.setFillColor(gray: level, alpha: 1)
                    context.fill(CGRect(x: 20, y: 20 + i * 20, width: 280, height: 20))
                }
            }
            return ScannedTable.forms(in: image, size: size, lines: words, excluding: [])
        }
        let fills: [CGFloat] = [0.65, 0.83, 0.93]
        let table = try XCTUnwrap(find(fills, words: lines.reversed()).first?.inferred)
        XCTAssertEqual(table.rectangularRows, [["Style", "Sample", "Code"], ["plain", "hello", "A"], ["bold", "world", "B"]])
        XCTAssertTrue(try find([0.65, 0.83, 0.83], words: lines).isEmpty)
        XCTAssertTrue(try find(fills, words: Array(lines.dropLast())).isEmpty)
    }
}

extension ScannedFormsTests {
    private func openSample(_ rules: [Int], ys: [Int], scale: Int = 3, missing: Int? = nil,
                            showColumn: Bool = true, caption: Bool = false) throws -> [ScannedTable] {
        var words = [TextLine]()
        let image = try raster(scale) { c in
            c.setFillColor(gray: 0, alpha: 1)
            for y in rules { c.fill(CGRect(x: 40, y: y, width: 240, height: 1)) }
            for (i, y) in ys.enumerated() {
                for (j, x) in [52, 124, 208].enumerated() {
                    let field = label("row\(i)c\(j)", x, y)
                    if j == missing {
                        if showColumn { c.fill(CGRect(x: x + 12, y: y, width: 5, height: 8)) }
                        continue
                    }
                    words.append(field)
                    c.fill(field.bounds)
                }
            }
        }
        if caption { words.append(label("Table 1: Values", 80, 2)) }
        return ScannedTable.forms(in: image, size: size, lines: words, excluding: [])
    }

    func testThreeRulesAcceptMissingCaptionAndRequireInkForSymbolTrack() throws {
        for scale in [2, 3, 4] {
            let lines = [19, 42, 60, 78]
            let tables = try openSample([12, 35, 93], ys: lines, scale: scale, missing: 1)
            let table = try XCTUnwrap(tables.first?.inferred)
            XCTAssertEqual(table.columnCount, 3)
            XCTAssertEqual(table.rectangularRows[2], ["row2c0", "", "row2c2"])
            XCTAssertEqual(table.rows.map(\.role), [.header, .data, .data, .data])
            let empty = try openSample([12, 35, 93], ys: lines, scale: scale, missing: 1, showColumn: false)
            XCTAssertEqual(empty.first?.inferred?.columnCount, 2)
        }
    }

    func testOpenTableSeparatesPanelsAndPreservesSharedRule() throws {
        let ys = [18, 40, 58, 81, 103, 121]
        let shared = try openSample([12, 34, 75, 97, 138], ys: ys)
        XCTAssertEqual(shared.count, 1)
        XCTAssertEqual(shared.first?.inferred?.rows.map(\.role), [.header, .data, .data, .header, .data, .data])
        let panels = try openSample([12, 34, 75, 105, 127, 168], ys: [18, 40, 58, 111, 133, 151])
        XCTAssertEqual(panels.compactMap { $0.inferred?.rows.count }, [3, 3])
        XCTAssertEqual(panels.last?.inferred?.rows.first?.cells.first?.text, "row3c0")
    }

    func testOpenTableKeepsWrappedHeaderAndRejectsUnsupportedRules() throws {
        let table = try openSample([12, 49, 104], ys: [18, 33, 56, 73, 90])
        XCTAssertEqual(table.first?.inferred?.rectangularRows.first?.first, "row0c0 row1c0")
        XCTAssertEqual(table.first?.inferred?.rows.count, 4)
        XCTAssertTrue(try openSample([12, 92], ys: [18, 40, 60]).isEmpty)
        XCTAssertTrue(try openSample([12, 35, 140], ys: [18, 40, 56, 109]).isEmpty)
        XCTAssertTrue(try openSample([12, 35, 90], ys: [18, 40, 60], caption: true).isEmpty)
        XCTAssertTrue(try openSample([12, 35, 90], ys: [46, 63]).isEmpty)
    }
}

extension ScannedFormsTests {
    private func dotPanel(missing: Bool = false, merged: Bool = false) throws -> PaperTable? {
        var words = [TextLine]()
        let image = try raster(3) { c in
            c.setFillColor(gray: 0, alpha: 1)
            for y in [12, 49, 110] { c.fill(CGRect(x: 36, y: y, width: 255, height: 1)) }
            for y in [25, 56, 75, 94] {
                words += [label("Item", 44, y), label("Value", 110, y)]
            }
            words.append(TextLine(text: "Available", bounds: CGRect(x: 179, y: 18, width: 86, height: 8))!)
            for (i, x) in [190, 222, 254].enumerated() {
                words.append(TextLine(text: "K\(i)", bounds: CGRect(x: x - 8, y: 34, width: 16, height: 8))!)
                for y in [56, 75, 94] where !(missing && i == 1 && y < 94) {
                    c.fill(CGRect(x: x - 2, y: y + 1, width: merged ? 21 : 4, height: 5))
                }
            }
            c.fill(words.map(\.bounds))
        }
        return ScannedTable.forms(in: image, size: size, lines: words, excluding: []).first?.inferred
    }

    func testSpanningTitleNeedsIndependentColumnEvidenceFromRepeatedMarks() throws {
        let table = try XCTUnwrap(dotPanel())
        XCTAssertEqual(table.columnCount, 5)
        XCTAssertEqual(table.rows.count, 5)
        XCTAssertEqual(table.rows[0].cells.map(\.columnSpan), [1, 1, 3])
        XCTAssertEqual(table.rows[0].cells.map(\.rowSpan), [2, 2, nil])
        XCTAssertEqual(table.rows[1].cells.map(\.rowSpan), [0, 0, nil, nil, nil])
        XCTAssertEqual(table.rectangularRows[1], ["", "", "K0", "K1", "K2"])
        XCTAssertEqual(table.rectangularRows[3], ["Item", "Value", "", "", ""])
        XCTAssertNotEqual(try dotPanel(missing: true)?.columnCount, 5)
        XCTAssertNotEqual(try dotPanel(merged: true)?.columnCount, 5)
    }
}
