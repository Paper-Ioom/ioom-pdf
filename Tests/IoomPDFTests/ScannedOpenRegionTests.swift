import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedOpenRegionTests: XCTestCase {
    private let size = CGSize(width: 340, height: 310)

    private func word(_ x: Int, _ y: Int, width: Int = 32, text: String = "text") -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 8))!
    }

    private func rows(_ ys: [Int], xs: [Int] = [30, 120, 210]) -> [TextLine] {
        ys.flatMap { y in xs.map { x in word(x, y, text: "\(x),\(y)") } }
    }

    private func detect(_ rules: [Int], _ words: [TextLine], scale: Int = 2, extra: [CGRect] = [],
                        previous: [ScannedTable] = []) throws -> [ScannedTable] {
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width) * scale, height: Int(size.height) * scale,
                                              bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(gray: 0, alpha: 1)
        for y in rules { context.fill(CGRect(x: 20, y: y, width: 280, height: 1)) }
        for box in extra { context.fill(box) }
        for line in words { context.fill(line.bounds) }
        var tables = previous
        ScannedTable.integrateForms(in: try XCTUnwrap(context.makeImage()), size: size,
                                    lines: words.reversed(), into: &tables)
        return tables
    }

    func testLargerTableMustConfirmTheContainedGrid() throws {
        let words = rows([18, 48, 80, 104, 124, 142, 158])
        let rules = [10, 35, 176]
        let table = try XCTUnwrap(detect(rules, words).first)
        let body = try XCTUnwrap(table.inferred)
        XCTAssertEqual(body.rows.count, 7)
        func expand(x: CGFloat, y: CGFloat, inferred: Bool = true) throws -> [ScannedTable] {
            let grid = TableGrid(columns: [25, x, 181, 265], rows: [118, y, 154, 170], verticalRules: nil)
            var part = ScannedTable(grid: grid, strokes: [], shadedRows: [], lightText: [])
            if inferred { part.inferred = .init(columnCount: 3, rows: Array(body.rows.suffix(3))) }
            return try detect(rules, words, previous: [part])
        }
        let replacement = try expand(x: 91, y: 137)
        XCTAssertEqual(replacement.count, 1)
        XCTAssertEqual(replacement.first?.grid.rows, table.grid.rows)
        XCTAssertEqual(try expand(x: 120, y: 137).first?.bounds.minY, 118)
        XCTAssertEqual(try expand(x: 91, y: 128).first?.bounds.minY, 118)
        XCTAssertEqual(try expand(x: 91, y: 137, inferred: false).first?.bounds.minY, 118)
    }

    func testMirroredRowsAndDistantSameWidthRules() throws {
        for scale in [1, 3] {
            let words = rows([15, 30, 47, 62])
            let result = try detect([10, 42, 74, 245, 263], words, scale: scale)
            let table = try XCTUnwrap(result.first?.inferred)
            XCTAssertEqual(result.count, 1)
            XCTAssertEqual(table.rectangularRows.map { $0[0] }, ["30,15", "30,30", "30,47", "30,62"])
            let below = try detect([10, 190, 222, 254], rows([195, 210, 227, 242]), scale: scale)
            XCTAssertEqual(below.first?.bounds.minY, 190)
        }
    }

    func testPartialHeaderRuleMustCoverMultipleChildrenWithCenteredParent() throws {
        let bar = CGRect(x: 110, y: 30, width: 140, height: 1)
        let rules = [10, 50, 115]
        let words = rows([37, 58, 78, 98])
        let found = try detect(rules, words + [word(164, 16, text: "类别")], extra: [bar])
        let table = try XCTUnwrap(found.first?.inferred)
        XCTAssertEqual(table.rows.count, 5)
        XCTAssertEqual(table.rows[0].cells.map(\.columnSpan), [1, 2])
        XCTAssertEqual(table.rectangularRows[0], ["", "类别", ""])
        XCTAssertEqual(table.rows[0].bounds.maxY, table.rows[1].bounds.minY)
        XCTAssertEqual(table.rows[1].cells[1].bounds?.minY, table.rows[1].bounds.minY)
        XCTAssertTrue(try detect(rules, words + [word(120, 16)], extra: [bar]).isEmpty)
    }

    func testHeaderSuffixAndSparseTracksRequireBodyEvidence() throws {
        let rules = [10, 35, 150]
        let words = rows([18, 42, 62]) + rows([82, 102, 122], xs: [30, 120])
        let suffix = word(69, 18, width: 5)
        let result = try detect(rules, words + [suffix])
        XCTAssertEqual(result.first?.inferred?.columnCount, 3)
        XCTAssertEqual(result.first?.inferred?.rows.count, 6)
        XCTAssertTrue(try detect(rules, words.filter { $0.text != "210,62" } + [suffix]).isEmpty)
        let symbols = [18, 42, 62, 82, 102, 122].map { word(69, $0, width: 5) }
        XCTAssertEqual(try detect(rules, words + symbols).first?.inferred?.columnCount, 4)
    }

    func testTwoRulesRequireUniqueAlignedRecordStartsAndAnEmptyGutter() throws {
        let words = rows([18, 38, 58], xs: [30, 148]) + [word(148, 78)]
        let rules = [10, 95]
        let table = try XCTUnwrap(detect(rules, words).first?.inferred)
        XCTAssertEqual(table.rows.map(\.role), [.data, .data, .data, .data])
        XCTAssertEqual(table.rectangularRows.last, ["", "text"])
        XCTAssertTrue(try detect(rules, Array(words.dropLast()) + [word(158, 78)]).isEmpty)
        XCTAssertTrue(try detect(rules, rows([18, 38, 58, 78])).isEmpty)
        let obstacle = CGRect(x: 100, y: 18, width: 12, height: 6)
        XCTAssertTrue(try detect(rules, words, extra: [obstacle]).isEmpty)
    }
}

extension ScannedOpenRegionTests {
    func testSideNotesDoNotCreateRowsInUniformDataColumns() throws {
        let lines = [10, 35, 100, 175, 245]
        let starts = [17, 43, 64, 83, 108, 130, 152, 183, 203, 226]
        let content = rows(starts, xs: [30, 100, 173])
        let notes = [17, 40, 53, 129, 141, 214].map { word(234, $0, text: "note") }
        let tables = try detect(lines, content + notes)
        let table = try XCTUnwrap(tables.first?.inferred)
        XCTAssertEqual(table.columnCount, 4)
        XCTAssertEqual(table.rows.count, starts.count)
        XCTAssertEqual(table.rectangularRows.map { $0[0] }, starts.map { "30,\($0)" })
        XCTAssertTrue(try detect(lines, content.filter { $0.text != "100,64" } + notes).isEmpty)
    }

    func testShortContinuationNeedsBothLongPrecedingValueAndEmptyKey() throws {
        let lines = [10, 34, 156]
        let rule = CGRect(x: 100, y: 10, width: 1, height: 146)
        let records = rows([18, 44, 84, 104, 124, 140], xs: [32, 120])
        let continuation = word(120, 64, width: 16, text: "tail")
        let wide = records.map { $0.text == "120,44" ? word(120, 44, width: 149, text: "long") : $0 }
        let result = try detect(lines, wide + [continuation], extra: [rule])
        let table = try XCTUnwrap(result.first?.inferred)
        XCTAssertEqual(table.rows.count, 6)
        XCTAssertEqual(table.rectangularRows[1], ["32,44", "long tail"])
        let next = try detect(lines, wide + [continuation, word(32, 64)], extra: [rule])
        XCTAssertEqual(next.first?.inferred?.rows.count, 7)
    }
}

extension ScannedOpenRegionTests {
    func testWiderGapSeparatesTwoTablesEvenWhenSecondHeaderIsDeep() throws {
        // All lower sections exceed 1.5 times the first heading's height.
        // The gap between tables also exceeds each table's full height.
        let first = rows([15, 34, 52])
        let second = rows([188, 218, 238, 258])
        let tables = try detect([10, 28, 74, 176, 212, 275], first + second)
        XCTAssertEqual(tables.count, 2)
        XCTAssertEqual(tables.compactMap { $0.inferred?.rows.count }, [3, 4])
    }

    func testRepeatedSmallTablesNeedActualSeparatorInk() throws {
        let keys = [6, 124, 242]
        let rows = keys.flatMap { y in
            [y+4, y+24, y+42].flatMap { v in [30, 56, 83].map { word($0, v, width: 9) } }
        }
        let edges = keys.flatMap { y in
            [y, y+54].map { CGRect(x: 23, y: $0, width: 78, height: 1) }
        } + keys.prefix(2).map { CGRect(x: 23, y: $0+18, width: 78, height: 1) }
        let dashes = (0..<10).map { CGRect(x: 24 + $0 * 8, y: 260, width: 3, height: 1) }
        let blank = try detect([], rows, extra: edges)
        XCTAssertEqual(blank.count, 2)
        let confirmed = try detect([], rows, extra: edges + dashes)
        XCTAssertEqual(confirmed.count, 3)
        XCTAssertEqual(confirmed.map { $0.grid.columns.count }, [4, 4, 4])
    }
}
