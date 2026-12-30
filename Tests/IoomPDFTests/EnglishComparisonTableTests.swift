import CoreGraphics
import Foundation
import XCTest
@testable import IoomPDF

final class EnglishComparisonTableTests: XCTestCase {
    private typealias Field = (String, Int)
    private func recognize(_ rows: [[Field]], rules: [Int], groups: Bool = false) throws -> PaperTable {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 360, height: 320)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        if groups {
            context.fill(CGRect(x: 10, y: 289, width: 158, height: 2))
            context.fill(CGRect(x: 180, y: 289, width: 168, height: 2))
        }
        context.endPDFPage()
        context.closePDF()
        let provider = try XCTUnwrap(CGDataProvider(data: data))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        let geometry = try PageGeometry(reference: XCTUnwrap(document.page(at: 1)), index: 0)
        var glyphs: [SpatialCharacter] = []
        for (i, row) in rows.enumerated() {
            for (text, center) in row {
                let width = text.count * 4
                let bounds = CGRect(x: center - width / 2, y: 15 + i * 20, width: width, height: 10)
                glyphs.append(.init(text: text, bounds: bounds, followsSpace: false, offset: glyphs.count))
            }
        }
        let lines = glyphs.compactMap { TextLine(text: $0.text, bounds: $0.bounds) }
        let layout = PageLayout(lines: lines, size: geometry.size)
        let strokes = rules.map { PDFGridRules.Line(position: CGFloat(10 + $0 * 20), span: 5...355) }
        return try XCTUnwrap(layout.recognizeTable(in: box, ink: InkMap(geometry: geometry),
                                                    characters: glyphs, marks: PDFTableMarks(geometry: geometry),
                                                    ruledGrids: { [] }, horizontalRules: { strokes }))
    }

    func testFullRuleClosesGroupedHeaderBeforeSparseRecords() throws {
        let rows: [[Field]] = [
            [("Method", 50), ("Valid", 160), ("Held-out", 280)],
            [("Acc", 130), ("Recall", 190), ("Acc", 250), ("Recall", 310)],
            [("First", 50), ("0.4", 130)],
            [("Next", 50), ("0.5", 130), ("0.6", 190), ("0.7", 250), ("0.8", 310)],
            [("Last", 50), ("0.1", 130), ("0.2", 190), ("0.3", 250), ("0.4", 310)]
        ]
        let table = try recognize(rows, rules: [2])
        XCTAssertEqual(table.rows.map(\.role), [.header, .header, .data, .data, .data])
        XCTAssertEqual(table.rows[0].cells.map(\.columnSpan), [1, 2, 2])
        XCTAssertEqual(table.rows[0].cells.map(\.text), ["Method", "Valid", "Held-out"])
        XCTAssertEqual(table.rows.prefix(2).map { $0.cells[0].rowSpan }, [2, 0])
        XCTAssertEqual(table.rectangularRows[2], ["First", "0.4", "", "", ""])
        let plain = try recognize(rows, rules: [])
        XCTAssertTrue(plain.rows[0].cells.allSatisfy { $0.columnSpan == 1 })
        var numeric = rows
        numeric[1] = [("1", 130), ("2", 190), ("3", 250), ("4", 310)]
        let values = try recognize(numeric, rules: [2])
        XCTAssertTrue(values.rows[0].cells.allSatisfy { $0.columnSpan == 1 })
    }

    func testNestedLabelNeedsBothChildrenWithinTheSameParent() throws {
        let data: [Field] = [("10", 25), ("30", 85), ("60", 145), ("0.8", 205), ("0.9", 265), ("0.7", 325)]
        var rows: [[Field]] = [
            [("Input", 85), ("Development", 265)],
            [("A", 25), ("B", 85), ("C", 145), ("Valid", 205), ("Test", 295)],
            [("Base", 205), ("Slow", 265), ("Fast", 325)],
            data, data, data
        ]
        let table = try recognize(rows, rules: [3], groups: true)
        XCTAssertEqual(table.rows[0].cells.map(\.columnSpan), [3, 3])
        XCTAssertEqual(table.rows[1].cells.map(\.columnSpan), [1, 1, 1, 1, 2])
        XCTAssertEqual(table.rows[1].cells.last?.text, "Test")
        rows[2].removeLast()
        let missing = try recognize(rows, rules: [3], groups: true)
        XCTAssertTrue(missing.rows[1].cells.allSatisfy { $0.columnSpan == 1 })
    }

    func testDenseBaselineRecoversSparseSettingsAndMergedLabel() throws {
        let rows: [[Field]] = [
            [("Size", 85), ("Rate", 145), ("Width", 205), ("Loss", 265), ("Score", 325)],
            [("Std", 25), ("1", 85), ("2", 145), ("3", 205), ("4", 265), ("5", 325)],
            [("8", 85), ("4.1", 265), ("5.2", 325)],
            [("Run", 25)],
            [("0.1", 145), ("4.2", 265), ("5.3", 325)],
            [("16", 205), ("4.3", 265), ("5.4", 325)],
            [("32", 205), ("4.4", 265), ("5.5", 325)]
        ]
        let table = try recognize(rows, rules: [1, 2, 5])
        XCTAssertEqual(table.columnCount, 6)
        XCTAssertEqual(table.rows.count, 6)
        XCTAssertEqual(table.rectangularRows[2], ["Run", "8", "", "", "4.1", "5.2"])
        XCTAssertEqual(table.rectangularRows[3], ["", "", "0.1", "", "4.2", "5.3"])
        XCTAssertEqual(table.rows[2...3].map { $0.cells[0].rowSpan }, [2, 0])
        let replacement: [Field] = [("Alt", 25), ("Different training settings here", 145),
                                    ("4.5", 265), ("5.6", 325)]
        let extended = try recognize(rows + [replacement], rules: [1, 2, 5, 7])
        XCTAssertEqual(extended.rows.last?.cells.map(\.columnSpan), [1, 3, 1, 1])
        XCTAssertEqual(extended.rectangularRows.last, ["Alt", replacement[1].0, "", "", "4.5", "5.6"])
        let plain = try recognize(rows, rules: [])
        XCTAssertNotEqual(plain.columnCount, 6)
        var missing = rows
        missing[4][0] = ("7", 85)
        let unsupported = try recognize(missing, rules: [1, 2, 5])
        XCTAssertNotEqual(unsupported.columnCount, 6)
    }
}
