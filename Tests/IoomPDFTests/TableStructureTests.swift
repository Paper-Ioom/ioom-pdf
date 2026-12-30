import CoreGraphics
import Foundation
import XCTest
@testable import IoomPDF

final class TableStructureTests: XCTestCase {
    private func page(draw: (CGContext) -> Void = { _ in }) throws -> PageGeometry {
        var box = CGRect(x: 0, y: 0, width: 400, height: 300)
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.translateBy(x: 0, y: box.height)
        context.scaleBy(x: 1, y: -1)
        draw(context)
        context.endPDFPage()
        context.closePDF()
        let provider = try XCTUnwrap(CGDataProvider(data: data))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        return try PageGeometry(reference: XCTUnwrap(document.page(at: 1)), index: 0)
    }

    private func openGrid(labels: [Int] = [1, 2, 3, 4], thirdEnd: CGFloat = 200,
                          fullRule: Bool = false, continuation: String = "change") throws -> PaperTable? {
        let geometry = try page()
        var rules = PDFGridRules()
        rules.horizontal = [.init(position: 60, span: fullRule ? 40...340 : 100...260),
                            .init(position: 80, span: 40...340)]
        rules.vertical = [.init(position: 100, span: 40...200), .init(position: 180, span: 60...200),
                          .init(position: 260, span: 40...thirdEnd)]
        let grid = try XCTUnwrap(TableGrid.ruled(from: rules).first)
        XCTAssertEqual(grid.rows, [40, 60, 80])
        var letters: [SpatialCharacter] = []
        func add(_ text: String, _ x: CGFloat, _ y: CGFloat) {
            let box = CGRect(x: x, y: y, width: CGFloat(text.count) * 5, height: 10)
            letters.append(SpatialCharacter(text: text, bounds: box, followsSpace: true, offset: letters.count))
        }
        add("No.", 50, 45)
        add("Combined", 160, 45)
        add("Total", 275, 49)
        add(continuation, 275, 61)
        add("Left", 120, 63)
        add("Right", 210, 63)
        for (i, number) in labels.enumerated() {
            let y = CGFloat(90 + i * 30)
            add(String(number), 60, y)
            add("A", 120, y)
            add("B", 210, y)
            add("C", 275, y)
        }
        let layout = PageLayout(lines: [], size: geometry.size)
        let frame = CGRect(x: 40, y: 40, width: 300, height: 160)
        return try layout.recognizeTable(in: frame, ink: InkMap(geometry: geometry), characters: letters,
                                         marks: PDFTableMarks(geometry: geometry), ruledGrids: { [grid] })
    }

    func testOpenBottomUsesNumberedRecordsAndPreservesTwoTierHeader() throws {
        let table = try XCTUnwrap(openGrid())
        XCTAssertEqual(table.rows.count, 6)
        XCTAssertEqual(table.rows.prefix(2).map(\.role), [.header, .header])
        XCTAssertEqual(table.rows[0].cells.map(\.columnSpan), [1, 2, 1])
        XCTAssertEqual(table.rows[0].cells.map(\.rowSpan), [2, nil, 2])
        XCTAssertEqual(table.rows[1].cells.map(\.rowSpan), [0, nil, nil, 0])
        XCTAssertEqual(table.rectangularRows[0], ["No.", "Combined", "", "Total change"])
        XCTAssertEqual(table.rectangularRows[1], ["", "Left", "Right", ""])
        XCTAssertEqual(table.rectangularRows.last, ["4", "A", "B", "C"])
    }

    func testRejectsOpenBottomWithoutCorroboratingEvidence() throws {
        XCTAssertNil(try openGrid(labels: [10, 11, 13, 14]))
        XCTAssertNil(try openGrid(thirdEnd: 190))
    }

    func testPreservesSeparateCellsAcrossFullRulesAndNumericLabels() throws {
        let full = try XCTUnwrap(openGrid(fullRule: true))
        XCTAssertEqual(full.rectangularRows[0].last, "Total")
        XCTAssertEqual(full.rectangularRows[1].last, "change")
        let numeric = try XCTUnwrap(openGrid(continuation: "42"))
        XCTAssertEqual(numeric.rectangularRows[1].last, "42")
    }

    private func captioned(_ rows: [[(String, Int, Int)]],
                           rules: [PDFGridRules.Line] = []) throws -> PaperTable {
        let geometry = try page()
        var letters: [SpatialCharacter] = []
        for (i, row) in rows.enumerated() {
            for (text, x, width) in row {
                let box = CGRect(x: x, y: 35 + i * 20, width: width, height: 10)
                letters.append(.init(text: text, bounds: box, followsSpace: false, offset: letters.count))
            }
        }
        let lines = letters.compactMap { TextLine(text: $0.text, bounds: $0.bounds) }
        let layout = PageLayout(lines: lines, size: geometry.size)
        return try XCTUnwrap(layout.recognizeTable(in: geometry.bounds, ink: InkMap(geometry: geometry),
                                                    characters: letters, marks: PDFTableMarks(geometry: geometry),
                                                    ruledGrids: { [] }, horizontalRules: { rules }))
    }

    func testPartialRulesRecoverNestedHeaderAndKeepUnequalLabelsIntact() throws {
        let rows = [
            [("Summary", 185, 50)],
            [("Label", 20, 30), ("Day", 113, 14), ("Night", 265, 30)],
            [("Minimum", 67, 46), ("Maximum", 138, 24), ("First", 212, 56), ("Second", 310, 20)],
            [("A", 30, 10), ("1", 85, 10), ("2", 145, 10), ("3", 235, 10), ("4", 315, 10)],
            [("B", 30, 10), ("5", 85, 10), ("6", 145, 10), ("7", 235, 10), ("8", 315, 10)]
        ]
        let table = try captioned(rows, rules: [.init(position: 70, span: 65...175),
                                                .init(position: 70, span: 205...355)])
        XCTAssertEqual(table.rows[0].cells.map(\.columnSpan), [1, 4])
        XCTAssertEqual(table.rows[1].cells.map(\.columnSpan), [1, 2, 2])
        XCTAssertEqual(table.rows.prefix(3).map { $0.cells.first?.rowSpan }, [3, 0, 0])
        XCTAssertEqual(table.rectangularRows[0], ["Label", "Summary", "", "", ""])
        XCTAssertEqual(table.rectangularRows[2], ["", "Minimum", "Maximum", "First", "Second"])
        let plain = try captioned(rows)
        XCTAssertTrue(plain.rows.allSatisfy { $0.cells.allSatisfy { $0.rowSpan == nil } })
    }

    func testWrappedOuterColumnDoesNotAddRowsToTwoTierHeader() throws {
        let rows = [
            [("Growth", 100, 40), ("Total", 210, 40)],
            [("Region", 10, 40), ("amount", 205, 50)],
            [("Early", 66, 54), ("Late", 124, 52)],
            [("USD", 215, 30)],
            [("A", 25, 10), ("1", 88, 10), ("2", 145, 10), ("3", 225, 10)],
            [("B", 25, 10), ("4", 88, 10), ("5", 145, 10), ("6", 225, 10)]
        ]
        let table = try captioned(rows, rules: [.init(position: 50, span: 65...175)])
        XCTAssertEqual(table.rows.count, 4)
        XCTAssertEqual(table.rows[0].cells.map(\.rowSpan), [2, nil, 2])
        XCTAssertEqual(table.rectangularRows[0], ["Region", "Growth", "", "Total amount USD"])
        XCTAssertEqual(table.rectangularRows[1], ["", "Early", "Late", ""])
    }

    func testTouchingOversizedGlyphsCanObscureRepeatedColumnGap() throws {
        let table = try captioned([
            [("Name", 35, 20), ("Size", 115, 15), ("Score", 180, 30)],
            [("A", 35, 45), ("B", 80, 50), ("1", 190, 10)],
            [("C", 35, 40), ("D", 75, 55), ("2", 190, 10)]
        ])
        XCTAssertEqual(table.rectangularRows, [["Name", "Size", "Score"], ["A", "B", "1"], ["C", "D", "2"]])
    }

    func testTouchingColumnGapsAndEquidistantGlyphKeepEarlierMatch() throws {
        let geometry = try page()
        // Equal support at x=120 and x=180. Only the former keeps the
        // first row's value on the correct side of the column boundary.
        var glyphs: [SpatialCharacter] = []
        for i in 0..<3 {
            let label = CGRect(x: 40, y: 45 + i * 10, width: 20 + i * 60, height: 10)
            let value = CGRect(x: 120 + i * 60, y: 45 + i * 10, width: 10, height: 10)
            glyphs.append(.init(text: "Row", bounds: label, followsSpace: true, offset: i * 2))
            glyphs.append(.init(text: String(i), bounds: value, followsSpace: true, offset: i * 2 + 1))
        }
        let lines = glyphs.compactMap { TextLine(text: $0.text, bounds: $0.bounds) }
        let layout = PageLayout(lines: lines, size: geometry.size)
        glyphs.append(.init(text: "*", bounds: CGRect(x: 130, y: 50, width: 2, height: 10),
                            followsSpace: false, offset: 6))
        let table = try XCTUnwrap(layout.recognizeTable(in: geometry.bounds, ink: InkMap(geometry: geometry),
                                                        characters: glyphs, marks: PDFTableMarks(geometry: geometry),
                                                        ruledGrids: { [] }))
        XCTAssertEqual(table.rectangularRows, [["Row", "0*"], ["Row", "1"], ["Row", "2"]])
    }

    func testPluralSourcesAndMatchedStarAreSeparateFromTableBody() throws {
        let geometry = try page { context in
            for y in [80, 100, 120, 140] {
                context.move(to: CGPoint(x: 40, y: y))
                context.addLine(to: CGPoint(x: 340, y: y))
            }
            for x in [40, 190, 340] {
                context.move(to: CGPoint(x: x, y: 80))
                context.addLine(to: CGPoint(x: x, y: 140))
            }
            context.strokePath()
        }
        var glyphs: [SpatialCharacter] = []
        for (i, text) in ["Category", "Count", "A", "1", "B", "2"].enumerated() {
            let box = CGRect(x: 50 + i % 2 * 150, y: 85 + i / 2 * 20, width: 40, height: 10)
            glyphs.append(SpatialCharacter(text: text, bounds: box, followsSpace: true, offset: i))
        }
        func detect(_ note: String, star: Bool) throws -> PaperBlock {
            var lines = glyphs.compactMap { TextLine(text: $0.text, bounds: $0.bounds) }
            let title = "Table 1. Counts" + (star ? "*" : "")
            lines.append(try XCTUnwrap(TextLine(text: title, bounds: CGRect(x: 40, y: 55, width: 90, height: 10))))
            lines.append(try XCTUnwrap(TextLine(text: note, bounds: CGRect(x: 40, y: 145, width: 100, height: 8))))
            let page = PageLayout(lines: lines, size: geometry.size)
            let visuals = try page.findVisuals(geometry: geometry, cellText: nil, characters: nil,
                                               tableCharacters: { box in glyphs.filter { box.contains($0.bounds.center) } },
                                               hasContentsTitle: false, marks: { PDFTableMarks(geometry: geometry) })
            return try XCTUnwrap(visuals.first(where: { $0.kind == .table }))
        }
        let table = try detect("Sources: Survey", star: false)
        XCTAssertEqual(table.note, "Sources: Survey")
        XCTAssertEqual(table.tableRows, [["Category", "Count"], ["A", "1"], ["B", "2"]])
        XCTAssertEqual(try detect("* Preliminary", star: true).note, "* Preliminary")
        XCTAssertNil(try detect("* Preliminary", star: false).note)
    }
}
