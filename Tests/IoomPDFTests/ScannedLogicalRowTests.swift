import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedLogicalRowTests: XCTestCase {
    private func word(_ value: String, _ x: Int, _ y: Int, width: Int = 22) -> TextLine {
        TextLine(text: value, bounds: CGRect(x: x, y: y, width: width, height: 8))!
    }

    private func rule(_ y: Int) -> CGRect { CGRect(x: 0, y: y, width: 250, height: 1) }

    private func shared(_ anchorY: Int, missing: Bool = false, wrap: Bool = false) -> PaperTable? {
        var words = [word("Family", 6, 4), word("Item", 70, 4), word("Status", 158, 4),
                     word("shared", 6, anchorY)]
        for (i, y) in [22, 36, 50, 72].enumerated() {
            words.append(word("item\(i)", 70, y))
            if !missing || i != 1 { words.append(word("entry\(i)", 158, y)) }
            if wrap { words.append(word("part", 182, y)) }
        }
        words.append(word("other", 6, 72))
        return ScannedRecordTable.recognize(in: CGRect(x: 0, y: 0, width: 250, height: 88),
                                            lines: words.reversed(), segments: [1, 17, 65, 86].map(rule))?.table
    }

    func testCenteredLabelSpansSeveralOtherwiseCompleteRecords() throws {
        let result = try XCTUnwrap(shared(36))
        XCTAssertEqual(result.rectangularRows, [["Family", "Item", "Status"], ["shared", "item0", "entry0"],
                                               ["", "item1", "entry1"], ["", "item2", "entry2"],
                                               ["other", "item3", "entry3"]])
        XCTAssertEqual(result.rows.map { $0.cells[0].rowSpan }, [nil, 3, 0, 0, nil])
        XCTAssertEqual(result.rows[1].cells[0].bounds?.minY, 36)
        XCTAssertNil(result.rows[2].cells[0].bounds)
        XCTAssertEqual(result.rows[2].bounds.minY, 36)
    }

    func testLeadingLabelAloneCannotForceASpan() throws {
        for result in [shared(22), shared(36, missing: true), shared(36, wrap: true)] {
            let table = try XCTUnwrap(result)
            XCTAssertEqual(table.rows.count, 3)
            XCTAssertNil(table.rows[1].cells[0].rowSpan)
            XCTAssertEqual(table.rows[1].cells[1].text, "item0 item1 item2")
        }
    }

    func testParentTitleCanCrossBodyGutterAndLowerLabelsCanWrap() throws {
        var words = [word("Name", 4, 4), word("Group", 56, 4), word("Results", 121, 4, width: 106),
                     word("First", 116, 18), word("Second", 188, 18), word("units", 116, 31)]
        for y in [46, 60, 74, 88] {
            words += [word("key", 4, y), word("meaning", 56, y), word("0.8", 116, y), word("0.5", 188, y)]
        }
        func read(_ words: [TextLine]) -> PaperTable? {
            ScannedRecordTable.recognize(in: CGRect(x: 0, y: 0, width: 250, height: 103), lines: words,
                                         segments: [1, 41, 101].map(rule))?.table
        }
        let table = try XCTUnwrap(read(words))
        XCTAssertEqual(table.rows.count, 6)
        XCTAssertEqual(table.rows[0].cells.map(\.columnSpan), [1, 1, 2])
        XCTAssertEqual(table.rows[0].cells.map(\.rowSpan), [2, 2, nil])
        XCTAssertEqual(table.rows[1].cells.map(\.rowSpan), [0, 0, nil, nil])
        XCTAssertEqual(table.rectangularRows[1], ["", "", "First units", "Second"])
        words[2] = word("Title", 118, 4)
        XCTAssertNotEqual(read(words)?.rows.first?.cells.last?.columnSpan, 2)
    }

    func testAdjacentParentTitlesRespectDistinctChildColumns() throws {
        let x = [4, 54, 99, 144, 189]
        var bands = [
            ScanBand([word("Key", 4, 4), word("Alpha", 60, 4, width: 54), word("Beta", 151, 4, width: 54)]),
            ScanBand(zip(["min", "max", "min", "max"], x.dropFirst()).map { word($0, $1, 18) })
        ]
        for y in [32, 46, 60, 74] {
            bands.append(ScanBand(x.map { word("data", $0, y) }))
        }
        let result = try XCTUnwrap(ScannedLogicalRows.tiered(bands, header: 2, height: 8))
        XCTAssertEqual(result.rows[0].cells.map(\.columnSpan), [1, 2, 2])
        XCTAssertEqual(result.rows[0].cells.map(\.text), ["Key", "Alpha", "Beta"])
        XCTAssertEqual(result.rows[0].cells.first?.rowSpan, 2)
        XCTAssertEqual(result.rows[1].cells.first?.rowSpan, 0)
        // A gap spanning several possible dividers cannot choose a unique grouping.
        bands[0] = ScanBand([word("Key", 4, 4), word("Alpha", 54, 4), word("Beta", 189, 4)])
        XCTAssertNil(ScannedLogicalRows.tiered(bands, header: 2, height: 8))
    }

    func testListsInOneTallBodyNeedParallelAlignedRecords() throws {
        let grid = TableGrid(columns: [0, 100, 240], rows: [0, 14, 127], verticalRules: nil)
        let cell = PaperTable.Cell(runs: [.init(text: "x", isBold: false, isUnderlined: false)], columnSpan: 1, bounds: nil)
        let header = PaperTable.Row(cells: [cell, cell], role: .header, bounds: grid.bounds)
        let row = PaperTable.Row(cells: [cell, cell], role: .data, bounds: grid.bounds)
        let initial = PaperTable(columnCount: 2, rows: [header, row])
        let lines = (0..<8).flatMap { i -> [TextLine] in
            [word("key\(i)", 5, 17 + i * 14), word("field\(i)", 110, 17 + i * 14)]
        }
        func read(_ words: [TextLine]) -> PaperTable? {
            ScannedLogicalRows.pairedList(initial, grid: grid, lines: words)
        }
        let table = try XCTUnwrap(read(lines))
        XCTAssertEqual(table.rows.count, 9)
        XCTAssertEqual(table.rectangularRows[6], ["key5", "field5"])
        XCTAssertNil(read(Array(lines.dropLast())))
        XCTAssertEqual(read(lines + [word("outside", 185, 130)])?.rows.count, 9)
        XCTAssertNil(read(lines + [word("unrelated", 185, 108)]))
    }

    func testEmptySymbolSlotsRequireLocalInkAndNeverSupplyGuessedText() throws {
        func parse(skip: Int?) throws -> PaperTable? {
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 180, height: 108, bitsPerComponent: 8,
                                             bytesPerRow: 192, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            let plane = try XCTUnwrap(ctx.data?.assumingMemoryBound(to: UInt8.self))
            plane.initialize(repeating: 255, count: 192 * 108)
            var lines = [word("Name", 8, 4), word("Symbol", 100, 4)]
            for i in 0..<6 {
                let y = 19 + i * 15
                lines.append(word("value", 8, y))
                if skip != i {
                    for j in y + 1...y + 5 {
                        for x in 108...113 { plane[j * 192 + x] = 0 }
                    }
                }
            }
            let frame = CGRect(x: 0, y: 0, width: 180, height: 108)
            let content = try XCTUnwrap(ScannedCellContent(image: ctx.makeImage(), size: frame.size))
            return ScannedRecordTable.recognize(in: frame, lines: lines, segments: [], content: content)?.table
        }
        let result = try XCTUnwrap(parse(skip: nil))
        XCTAssertEqual(result.rows.count, 7)
        XCTAssertTrue(result.rows.dropFirst().allSatisfy { $0.cells[1].runs.isEmpty && $0.cells[1].bounds != nil })
        XCTAssertNil(try parse(skip: 3))
    }
}

extension ScannedLogicalRowTests {
    func testNumericKeysRepeatAcrossCompleteRecordsOnly() throws {
        for period in 2...4 {
            var bands: [ScanBand] = []
            for i in 0..<(4 * period) {
                let y = 6 + i * 13
                let key = i % period == 0 ? [word("key\(i)", 6, y)] : []
                bands.append(ScanBand(key + [word("11", 72, y), word("1.2", 130, y), word("15", 186, y)]))
            }
            let table = try XCTUnwrap(ScannedLogicalRows.repeatedLabels(bands, height: 8, rules: []))
            XCTAssertEqual(table.rows.count, 4 * period)
            XCTAssertEqual(table.rows[period].cells[0].rowSpan, period)
            XCTAssertEqual(table.rows[period + 1].cells[0].rowSpan, 0)
            XCTAssertEqual(table.rectangularRows[1], ["", "11", "1.2", "15"])
            XCTAssertNil(ScannedLogicalRows.repeatedLabels(bands, height: 8, rules: [16]))
            bands[1] = ScanBand(Array(bands[1].words.dropLast()))
            XCTAssertNil(ScannedLogicalRows.repeatedLabels(bands, height: 8, rules: []))
        }
    }

    func testShortGroupHeadingNeedsAnUnderlineAndAlignedChildren() throws {
        var words = [word("Rate", 158, 4), word("Name", 5, 19), word("Type", 53, 19),
                     word("low", 100, 19), word("mid", 150, 19), word("high", 204, 19)]
        for y in [36, 62, 76, 90] {
            words += [word("item", 5, y), word("label", 53, y), word("2", 100, y),
                      word("3", 150, y), word("4", 204, y)]
        }
        words.append(word("wrap", 53, 49))
        func read(_ x: Int) -> PaperTable? {
            let segments = [1, 31, 101].map(rule) + [CGRect(x: x, y: 15, width: 246 - x, height: 1)]
            return ScannedRecordTable.recognize(in: CGRect(x: 0, y: 0, width: 250, height: 103),
                                                 lines: words, segments: segments)?.table
        }
        let table = try XCTUnwrap(read(96))
        XCTAssertEqual(table.rows.count, 6)
        XCTAssertEqual(table.rows[0].cells.map(\.columnSpan), [1, 1, 3])
        XCTAssertEqual(table.rows[0].cells.map(\.rowSpan), [2, 2, nil])
        XCTAssertEqual(table.rectangularRows[2], ["item", "label wrap", "2", "3", "4"])
        XCTAssertNil(read(116))
    }

    func testAlignedThreeRowTextNeedsHeadingGapAndAllFields() throws {
        func row(_ y: Int) -> ScanBand {
            ScanBand([word("A", 8, y), word("B", 58, y), word("C", 108, y)])
        }
        let table = try XCTUnwrap(ScannedLogicalRows.spacedHeader([row(2), row(25), row(38)], height: 8))
        XCTAssertEqual(table.rows.map(\.role), [.header, .data, .data])
        XCTAssertNil(ScannedLogicalRows.spacedHeader([row(12), row(25), row(38)], height: 8))
        let incomplete = ScanBand([word("A", 8, 38), word("B", 58, 38)])
        XCTAssertNil(ScannedLogicalRows.spacedHeader([row(2), row(25), incomplete], height: 8))
    }

    func testMeasuredGridRequiresContinuousRailsAndNoCrossingWords() throws {
        let columns: [CGFloat] = [0, 80, 160, 250]
        let rows: [CGFloat] = [0, 16, 32, 48, 64]
        let rules = rows.map { rule(Int($0)) }
        let rails = columns.map { PDFGridRules.Line(position: $0, span: 0...64) }
        var words: [TextLine] = []
        for y in [4, 20, 36, 52] {
            words += [word("A", 8, y), word("B", 90, y), word("C", 180, y)]
        }
        func read(_ lines: [PDFGridRules.Line]) -> PaperTable? {
            let grid = TableGrid(columns: columns, rows: rows, verticalRules: lines)
            return ScannedLogicalRows.closedGrid(grid, scan: ScanBand(words), rules: rules)
        }
        XCTAssertEqual(read(rails)?.rows.count, 4)
        XCTAssertNil(read([rails[0], rails[1], rails[3]]))
        words += [word("|", 1, 4, width: 1), word("|", 81, 4, width: 1), word("|", 126, 4, width: 1)]
        XCTAssertEqual(read(rails)?.rectangularRows.first, ["A", "B |", "C"])
        words[1] = word("cross", 72, 4)
        XCTAssertNil(read(rails))
    }
}

extension ScannedLogicalRowTests {
    private func legend(changingKey: Bool = false, short: Bool = false, touching: Bool = false,
                        missing: Bool = false) -> PaperTable? {
        let columns: [CGFloat] = [0, 50, 120, 190, 260, 330]
        let rails = columns.map { x in
            PDFGridRules.Line(position: x, span: (x == 120 || x == 260 ? 14 : 0)...110)
        }
        let grid = TableGrid(columns: columns, rows: [0, 14, 60, 110], verticalRules: rails)
        let source = ScannedTable(grid: grid, strokes: [], shadedRows: [], lightText: [])
        var lines = [word("Alpha", 100, 3), word("Beta", 240, 3)]
        for y in [16, 64] {
            lines.append(word("Icon", 8, y + 10))
            lines.append(word(changingKey && y == 64 ? "Data" : "Name", 8, y + 28))
            for x in [60, 130, 200, 270] {
                let height = short ? 8 : (touching ? 28 : 20)
                let mark = CGRect(x: x, y: y, width: 18, height: height)
                lines.append(TextLine(text: "g", bounds: mark)!)
                if missing && y == 64 && x == 200 { continue }
                lines.append(word("label", x, y + 28))
            }
        }
        return source.recognize(lines.reversed())
    }

    func testRepeatedStubsSeparateSymbolsAndNamesUnderGroupedHeadings() throws {
        let table = try XCTUnwrap(legend())
        XCTAssertEqual(table.rows.count, 5)
        XCTAssertEqual(table.rows[0].cells.map(\.columnSpan), [1, 2, 2])
        XCTAssertEqual(table.rows.map { $0.cells[0].text }, ["", "Icon", "Name", "Icon", "Name"])
        XCTAssertEqual(table.rows[1].cells[1].bounds?.height, 20)
        XCTAssertLessThan(table.rows[1].bounds.maxY, table.rows[2].bounds.minY)
    }

    func testAmbiguousLegendsPreservePhysicalRows() throws {
        for candidate in [legend(changingKey: true), legend(short: true), legend(touching: true), legend(missing: true)] {
            let table = try XCTUnwrap(candidate)
            XCTAssertEqual(table.rows.count, 3)
            XCTAssertEqual(table.rows[1].cells[0].text, "Icon Name")
        }
    }
}
