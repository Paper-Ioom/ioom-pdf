import CoreGraphics
import Foundation
import XCTest
@testable import IoomPDF

final class ScannedAlignmentTests: XCTestCase {
    private let size = CGSize(width: 300, height: 200)

    private func raster(_ draw: (CGContext) -> Void = { _ in }) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 900, height: 600, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
        context.translateBy(x: 0, y: 600)
        context.scaleBy(x: 3, y: -3)
        context.setFillColor(gray: 0, alpha: 1)
        draw(context)
        return try XCTUnwrap(context.makeImage())
    }

    private func line(_ value: String, _ x: Int, _ y: Int, _ width: Int = 17) -> TextLine {
        TextLine(text: value, bounds: CGRect(x: x, y: y, width: width, height: 7))!
    }

    private func rows(_ entries: [[String]]) -> [TextLine] {
        entries.enumerated().map { i, words in
            let boxes = words.indices.map { CGRect(x: 20 + $0 * 50, y: 40 + i * 17, width: 22, height: 7) }
            var row = TextLine(text: words.joined(separator: " "), bounds: boxes.reduce(.null) { $0.union($1) })!
            row.wordBoxes = boxes
            return row
        }
    }

    func testBorderlessWordBoxesPreserveSparseFooterAndExcludePageNumber() throws {
        let image = try raster()
        let entries = [["Year", "First", "Last"], ["2019", "−1", "10%"], ["2020", "11", "21%"], ["2021", "13", "40%"]]
        let input = rows(entries) + [line("7", 120, 108)]
        let tables = ScannedTable.aligned(in: image, size: size, lines: input.reversed(), excluding: [])
        let table = try XCTUnwrap(tables.first?.recognize(input))
        XCTAssertEqual(table.rectangularRows, entries)
        XCTAssertEqual(table.rows.first?.role, .header)
        XCTAssertTrue(ScannedTable.aligned(in: image, size: size, lines: input, excluding: tables).isEmpty)
        let tail = rows(entries) + [line("15%", 70, 108), line("21%", 120, 108), line("22%", 120, 125)]
        let sparse = ScannedTable.aligned(in: image, size: size, lines: tail, excluding: [])
        XCTAssertEqual(sparse.first?.recognize(tail)?.rectangularRows.last, ["", "", "22%"])
    }

    func testOneDamagedTokenDoesNotTruncateAlignedPercentageRows() throws {
        let image = try raster()
        let input = rows([["Short", "Med", "Long"], ["57%", "31%", "15%"], ["36%", "21%", "13%"],
                          ["7%", "18%", "10%"], ["TAIN", "12%", "11%"]]) + [line("5%", 120, 125)]
        let candidate = ScannedTable.aligned(in: image, size: size, lines: input, excluding: []).first
        XCTAssertEqual(candidate?.inferred?.rows.count, 6)
        XCTAssertEqual(candidate?.inferred?.rectangularRows.last, ["", "", "5%"])
    }

    func testOriginalResolutionOnlyConsultedForTallDenseTables() throws {
        let image = try raster { ctx in
            for row in 1...4 {
                for col in 0...3 {
                    ctx.fill(CGRect(x: 32 + col * 70, y: 12 + row * 36, width: 3, height: 4))
                }
            }
        }
        let tall = CGSize(width: 600, height: 400)
        let grid = TableGrid(columns: [20, 160, 300, 450, 580], rows: [4, 76, 148, 220, 292, 364], verticalRules: [])
        XCTAssertFalse(ScanTextFallback.prefersDenseRead(image, size: tall, grid: grid, sourceDPI: { 144 }))
        XCTAssertTrue(ScanTextFallback.prefersDenseRead(image, size: tall, grid: grid, sourceDPI: { 216 }))
        let blank = try raster()
        XCTAssertFalse(ScanTextFallback.prefersDenseRead(blank, size: tall, grid: grid, sourceDPI: {
            XCTFail("A blank table should not traverse PDF image resources")
            return 0
        }))
    }

    func testRejectCodesProseAndMissingWordEvidence() throws {
        let image = try raster()
        let samples = [
            [["Code", "Name", "Key"], ["A1", "B2", "C3"], ["A2", "B3", "C4"], ["A3", "B4", "C5"]],
            [["Red", "Blue", "Black"], ["1", "2", "3"], ["4", "5", "6"]],
            [["Label", "Group", "Unit"], ["Number", "1", "2"], ["Note", "3", "4"], ["See", "5", "6"]]
        ]
        for entries in samples {
            XCTAssertTrue(ScannedTable.aligned(in: image, size: size, lines: rows(entries), excluding: []).isEmpty)
        }
        var joined = rows([["First", "Last", "Code"], ["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]])
        for i in joined.indices { joined[i].wordBoxes = [joined[i].bounds] }
        XCTAssertTrue(ScannedTable.aligned(in: image, size: size, lines: joined, excluding: []).isEmpty)
    }

    func testPartialRulesGroupThreeHeaderLevelsAndRoundTrip() throws {
        let image = try raster { ctx in
            ctx.fill(CGRect(x: 15, y: 11, width: 245, height: 1))
            ctx.fill(CGRect(x: 61, y: 37, width: 90, height: 1))
            ctx.fill(CGRect(x: 160, y: 37, width: 88, height: 1))
        }
        var input = [line("Scores", 134, 15), line("City", 20, 28), line("Early", 90, 28), line("Late", 188, 28)]
        for (i, label) in ["Q1", "Q2", "Q3", "Q4"].enumerated() { input.append(line(label, 70 + i * 50, 43)) }
        for i in 0..<3 {
            input.append(line("ABC", 20, 60 + i * 15))
            for j in 0..<4 { input.append(line(String(10 + i + j), 70 + j * 50, 60 + i * 15)) }
        }
        let result = ScannedTable.aligned(in: image, size: size, lines: input, excluding: [])
        let table = try XCTUnwrap(result.first?.recognize(input))
        XCTAssertEqual(table.rows.count, 6)
        guard table.rows.count == 6 else { return }
        XCTAssertEqual(table.rows[0].cells.map(\.columnSpan), [1, 4])
        XCTAssertEqual(table.rows[1].cells.map(\.columnSpan), [1, 2, 2])
        XCTAssertEqual(table.rows.prefix(3).map { $0.cells.first?.rowSpan }, [3, 0, 0])
        XCTAssertEqual(table.rectangularRows[2], ["", "Q1", "Q2", "Q3", "Q4"])
        let html = PaperDocument.structuredTable(table, caption: nil, formulas: []) { _, _ in [] }
        XCTAssertTrue(html.contains(#"<th rowspan="3">City</th><th colspan="4">Scores</th>"#))
        XCTAssertTrue(html.contains("<tr><th>Q1</th>"))
        let data = try JSONEncoder().encode(table)
        XCTAssertEqual(try JSONDecoder().decode(PaperTable.self, from: data).rectangularRows, table.rectangularRows)
        let old = Data(#"{"runs":[],"columnSpan":1}"#.utf8)
        let cell = try JSONDecoder().decode(PaperTable.Cell.self, from: old)
        XCTAssertNil(cell.rowSpan)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(cell), as: UTF8.self).contains("rowSpan"))
    }

    func testLightRuleBetweenDarkHeaderBandsAndTwoSpanningSides() throws {
        let image = try raster { ctx in
            ctx.fill(CGRect(x: 15, y: 18, width: 238, height: 39))
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 56, y: 32, width: 150, height: 1))
        }
        var input = [line("Series", 110, 22, 43), line("Item", 20, 34), line("Total", 220, 34),
                     line("Low", 70, 45), line("Mid", 120, 45), line("High", 170, 45)]
        for i in 0..<3 {
            for j in 0..<5 { input.append(line(String(10 + i + j), 20 + j * 50, 63 + i * 16, 22)) }
        }
        let result = ScannedTable.aligned(in: image, size: size, lines: input, excluding: [])
        let table = try XCTUnwrap(result.first?.inferred)
        XCTAssertEqual(table.rows.count, 5)
        XCTAssertEqual(table.rows.first?.cells.map(\.columnSpan), [1, 3, 1])
        XCTAssertEqual(table.rows.first?.cells.map(\.rowSpan), [2, nil, 2])
        XCTAssertEqual(table.rectangularRows.prefix(2), [["Item", "Series", "", "", "Total"],
                                                       ["", "Low", "Mid", "High", ""]])
    }

    func testOffsetUnitOnRightNeedsOverlappingLeafAndLightRule() throws {
        for rule in [true, false] {
            let image = try raster { ctx in
                ctx.fill(CGRect(x: 15, y: 18, width: 238, height: 42))
                if rule {
                    ctx.setFillColor(gray: 1, alpha: 1)
                    ctx.fill(CGRect(x: 56, y: 32, width: 150, height: 1))
                }
            }
            for offset in [5, 8] {
                var input = [line("Series", 110, 22, 43), line("Item", 20, 34), line("Total", 220, 34),
                             line("10", 70, 45), line("20", 120, 45), line("30", 170, 45),
                             line("USD", 220, 45 + offset)]
                for i in 0..<3 {
                    for j in 0..<5 { input.append(line(String(10 + i + j), 20 + j * 50, 65 + i * 16, 22)) }
                }
                let tables = ScannedTable.aligned(in: image, size: size, lines: input, excluding: [])
                if rule && offset == 5 {
                    let table = try XCTUnwrap(tables.first?.inferred)
                    XCTAssertEqual(table.rows.first?.cells.map(\.rowSpan), [2, nil, 2])
                    XCTAssertEqual(table.rectangularRows.prefix(2), [["Item", "Series", "", "", "Total USD"],
                                                                  ["", "10", "20", "30", ""]])
                } else {
                    XCTAssertTrue(tables.isEmpty)
                }
            }
        }
    }

    func testPackedReadKeepsTwoDigitNumbersOnlyWithAdequateInkWidth() {
        let words = [line("52", 10, 6), line("11", 50, 6), line("AB", 90, 6)]
        let ink = [CGRect(x: 10, y: 10, width: 8, height: 7), CGRect(x: 20, y: 10, width: 4, height: 7),
                   CGRect(x: 30, y: 10, width: 10, height: 7)]
        let result = ScanTextFallback.restoreCells(words, ink: ink, size: CGSize(width: 240, height: 22))
        XCTAssertEqual(result.map(\.text), ["52"])
    }

    func testDecimalNeedsActualBaselineDotAndColumnSupport() throws {
        let input = rows([["Item", "Score", "Total"], ["20", "14", "18"], ["21", "25", "42"], ["22", "36", "72"]])
        for dotCount in 1...2 {
            let image = try raster { ctx in
                for r in 1...3 {
                    let y = 40 + r * 17
                    for x in [75, 83] { ctx.fill(CGRect(x: x, y: y, width: 4, height: 7)) }
                    if r <= dotCount { ctx.fill(CGRect(x: 80, y: y + 6, width: 1, height: 1)) }
                }
            }
            let table = ScannedTable.aligned(in: image, size: size, lines: input, excluding: []).first?.inferred
            XCTAssertEqual(table?.rectangularRows.map { $0[1] },
                           dotCount == 2 ? ["Score", "1.4", "2.5", "36"] : ["Score", "14", "25", "36"])
        }
    }

    func testDenseModeAndLocalScaleHaveBudgets() throws {
        let grid = TableGrid(columns: [10, 80, 150, 225, 290], rows: [20, 40, 60, 80, 100, 120], verticalRules: [])
        for count in [2, 4] {
            let image = try raster { ctx in
                for row in 1...4 {
                    for col in 0..<count {
                        ctx.fill(CGRect(x: 32 + col * 70, y: 25 + row * 20, width: 5, height: 8))
                    }
                }
            }
            XCTAssertEqual(ScanTextFallback.prefersDenseRead(image, size: size, grid: grid), count == 4)
            XCTAssertEqual(ScanTextFallback.scaledSheet(image, heights: [6, 8, 6]).width, image.width)
            let small = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: 0, width: 120, height: 80)))
            XCTAssertEqual(ScanTextFallback.scaledSheet(small, heights: [9, 9, 16]).width, 240)
            XCTAssertEqual(ScanTextFallback.scaledSheet(small, heights: [9, 18, 18]).width, 120)
        }
    }
}
