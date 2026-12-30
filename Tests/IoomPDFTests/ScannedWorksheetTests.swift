import CoreGraphics
import Foundation
import XCTest
@testable import IoomPDF

final class ScannedWorksheetTests: XCTestCase {
    private let size = CGSize(width: 300, height: 200)

    private func raster(_ draw: (CGContext) -> Void = { _ in }) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        context.translateBy(x: 0, y: 400)
        context.scaleBy(x: 2, y: -2)
        context.setFillColor(gray: 0, alpha: 1)
        draw(context)
        return try XCTUnwrap(context.makeImage())
    }

    private func line(_ text: String, _ x: Int, _ y: Int, _ width: Int = 22) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 7))!
    }

    func testPaleWorksheetRetainsEmptyFieldsAndWrappedLabels() throws {
        let image = try raster { ctx in
            ctx.setFillColor(gray: 0.90, alpha: 1)
            // The upper-left corner is open, internal rules stop short.
            ctx.fill(CGRect(x: 110, y: 30, width: 170, height: 1))
            for y in [50, 80, 100, 120] {
                ctx.fill(CGRect(x: 20, y: y, width: y == 80 || y == 100 ? 175 : 260, height: 1))
            }
            for x in [110, 195] { ctx.fill(CGRect(x: x, y: 30, width: 1, height: 90)) }
        }
        let lines = [line("Bikes", 115, 36), line("Cars", 200, 36), line("Running", 25, 55), line("cost", 25, 67),
                     line("Range", 25, 86), line("Mass", 25, 106)]
        let tables = ScannedTable.worksheets(in: image, size: size, lines: lines.reversed(), excluding: [])
        XCTAssertEqual(tables.count, 1)
        XCTAssertEqual(tables.first?.recognize(lines)?.rectangularRows,
                       [["", "Bikes", "Cars"], ["Running cost", "", ""], ["Range", "", ""], ["Mass", "", ""]])
        XCTAssertTrue(ScannedTable.worksheets(in: image, size: size, lines: lines, excluding: tables).isEmpty)
        XCTAssertTrue(ScannedTable.worksheets(in: try raster(), size: size, lines: lines, excluding: []).isEmpty)
    }

    func testSingleRecordNeedsMatchedLabelsAndNumericEvidence() throws {
        let image = try raster { ctx in
            for y in [30, 48, 66] { ctx.fill(CGRect(x: 20, y: y, width: 250, height: 1)) }
        }
        let labels = [line("West", 25, 35), line("East", 105, 35), line("North", 185, 35)]
        let fields = [line("54", 25, 54), line("–", 105, 54), line("0.32", 185, 54)]
        let result = ScannedTable.worksheets(in: image, size: size, lines: labels + fields, excluding: [])
        XCTAssertEqual(result.first?.inferred?.rectangularRows, [["West", "East", "North"], ["54", "–", "0.32"]])
        var prose = fields
        prose[0] = line("total", 25, 54)
        XCTAssertTrue(ScannedTable.worksheets(in: image, size: size, lines: labels + prose, excluding: []).isEmpty)
        var shifted = fields
        shifted[2] = line("0.32", 225, 54)
        XCTAssertTrue(ScannedTable.worksheets(in: image, size: size, lines: labels + shifted, excluding: []).isEmpty)
    }

    func testVerticalDividersAllowRepeatedCenteredRecordsButNotWrappedText() throws {
        let image = try raster { ctx in
            for y in [40, 56, 88] { ctx.fill(CGRect(x: 20, y: y, width: 240, height: 1)) }
            for x in [100, 180] { ctx.fill(CGRect(x: x, y: 40, width: 1, height: 48)) }
        }
        let caption = line("Table 1. Letters", 20, 20, 90)
        let fields = [line("West", 25, 45), line("East", 105, 45), line("North", 185, 45),
                      line("A", 56, 61, 8), line("B", 136, 61, 8), line("C", 216, 61, 8),
                      line("D", 56, 77, 8), line("E", 136, 77, 8), line("F", 216, 77, 8)]
        func rows(_ lines: [TextLine]) -> [[String]]? {
            ScannedTable.worksheets(in: image, size: size, lines: lines, excluding: [])
                .first?.inferred?.rectangularRows
        }
        XCTAssertEqual(rows([caption] + fields), [["West", "East", "North"], ["A", "B", "C"], ["D", "E", "F"]])
        XCTAssertEqual(rows([caption] + fields.dropLast())?.last, ["A D", "B E", "C"])
        XCTAssertEqual(rows(fields)?.count, 2)
    }

    func testTwoColumnVerticalRuleWithRepeatedNumericRecords() throws {
        let image = try raster { ctx in
            for y in [40, 56, 104] { ctx.fill(CGRect(x: 20, y: y, width: 240, height: 1)) }
            ctx.fill(CGRect(x: 145, y: 40, width: 1, height: 64))
        }
        var labels = [line("Area", 25, 45), line("Rate", 155, 45)]
        for y in [61, 77, 93] {
            labels += [line("West", 25, y), line("4.5", 175, y)]
        }
        let parsed = ScannedTable.worksheets(in: image, size: size, lines: labels, excluding: [])
        XCTAssertEqual(parsed.first?.inferred?.rows.count, 4)
        labels[5] = line("a note", 175, 77)
        let wrapped = ScannedTable.worksheets(in: image, size: size, lines: labels, excluding: [])
        XCTAssertEqual(wrapped.first?.inferred?.rows.count, 2)
    }

    func testTwoRulesRequireCaptionAndRegularRecords() throws {
        let image = try raster { ctx in
            for y in [40, 130] { ctx.fill(CGRect(x: 20, y: y, width: 250, height: 1)) }
        }
        let fields = [line("Team", 25, 46), line("Score", 105, 46), line("Red", 25, 64),
                      line("Blue", 25, 82), line("White", 25, 100), line("Green", 25, 118)]
        let lines = [line("Table 4. Teams", 20, 18, 75)] + fields
        let result = ScannedTable.worksheets(in: image, size: size, lines: lines, excluding: [])
        XCTAssertEqual(result.first?.inferred?.rectangularRows,
                       [["Team", "Score"], ["Red", ""], ["Blue", ""], ["White", ""], ["Green", ""]])
        XCTAssertTrue(ScannedTable.worksheets(in: image, size: size, lines: fields, excluding: []).isEmpty)
        var uneven = lines
        uneven[4] = line("Blue", 25, 90)
        XCTAssertTrue(ScannedTable.worksheets(in: image, size: size, lines: uneven, excluding: []).isEmpty)
    }

    func testSingleColumnIdentifiersKeepPrintedOrientationAndRequireCaption() throws {
        let image = try raster { ctx in
            for y in [20, 40, 120] { ctx.fill(CGRect(x: 20, y: y, width: 165, height: 1)) }
        }
        let caption = line("Table 9. Devices", 20, 129, 85)
        let records = [line("Serial number", 26, 26, 67), line("SN01", 26, 46), line("SN02", 26, 66),
                       line("SN03", 26, 86), line("SN04", 26, 106)]
        let result = ScannedTable.worksheets(in: image, size: size, lines: records + [caption], excluding: [])
        XCTAssertEqual(result.first?.inferred?.rectangularRows, [["Serial number"], ["SN01"], ["SN02"], ["SN03"], ["SN04"]])
        XCTAssertTrue(ScannedTable.worksheets(in: image, size: size, lines: records, excluding: []).isEmpty)
    }

    func testDoNotExtractTwoRowsOfALargerGridOrShadedBlock() throws {
        let header = [line("Name", 25, 35), line("Role", 165, 35)]
        let first = [line("Emma", 25, 55), line("Editor", 165, 55)]
        let second = [line("Jill", 25, 75), line("Author", 165, 75)]
        func grid(_ extended: Bool) throws -> CGImage {
            try raster { ctx in
                for y in extended ? [30, 50, 70, 90] : [30, 50, 70] {
                    ctx.fill(CGRect(x: 20, y: y, width: 250, height: 1))
                }
                for x in [20, 155, 270] {
                    ctx.fill(CGRect(x: x, y: 30, width: 1, height: extended ? 60 : 40))
                }
            }
        }
        let result = ScannedTable.worksheets(in: try grid(false), size: size, lines: header + first, excluding: [])
        XCTAssertEqual(result.first?.inferred?.rectangularRows, [["Name", "Role"], ["Emma", "Editor"]])
        let larger = ScannedTable.worksheets(in: try grid(true), size: size, lines: header + first + second, excluding: [])
        XCTAssertTrue(larger.isEmpty)
        let shaded = try raster { ctx in
            ctx.setFillColor(gray: 0.8, alpha: 1)
            ctx.fill(CGRect(x: 20, y: 20, width: 250, height: 100))
        }
        let caption = line("Table 1. Figures", 20, 5, 75)
        let stub = [line("One", 25, 55), line("Two", 25, 75), line("Three", 25, 95), line("Four", 25, 115)]
        XCTAssertTrue(ScannedTable.worksheets(in: shaded, size: size, lines: [caption] + header + stub, excluding: []).isEmpty)
    }

    func testRepeatedHeaderUsesNewColumnPositions() throws {
        let image = try raster()
        let original = [line("Town", 25, 10), line("Rain days", 120, 10, 50), line("High", 220, 10),
                        line("Lake", 25, 28), line("5", 120, 28), line("31", 220, 28)]
        var joined = line("Town Rain days High", 35, 90, 170)
        joined.wordBoxes = [35, 90, 115, 180].map { CGRect(x: $0, y: 90, width: 21, height: 7) }
        let repeated = [joined, line("Bay", 35, 104), line("8", 90, 104), line("21", 180, 104)]
        let result = ScannedTable.worksheets(in: image, size: size, lines: original + repeated, excluding: [])
        XCTAssertEqual(result.first?.inferred?.rectangularRows, [["Town", "Rain days", "High"], ["Bay", "8", "21"]])
        XCTAssertTrue(ScannedTable.worksheets(in: image, size: size, lines: repeated, excluding: []).isEmpty)
    }
}
