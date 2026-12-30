import CoreGraphics
import CoreText
import Foundation
import XCTest
@testable import IoomPDF

final class PrintedHanTests: XCTestCase {
    typealias Plan = ScanTextFallback.LanguagePlan

    func testLanguageSelectionAndMissingModels() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let runner = root.appendingPathComponent("bin/tesseract")
        let env = ["TESSDATA_PREFIX": root.path]
        func select(_ tags: [String]) -> Plan? { Plan.select(tags, executable: runner, environment: env) }
        XCTAssertEqual(select([]), Plan(models: "eng", recoverPrintedHan: true))
        XCTAssertEqual(select(["en-US"]), Plan(models: "eng", recoverPrintedHan: false))
        XCTAssertNil(select(["ja-JP", "en-US"]))
        XCTAssertNil(select(["chi_sim+eng"]))
        XCTAssertEqual(select(["zh-CN"])?.missingModels, ["chi_sim"])
        XCTAssertTrue(try XCTUnwrap(select(["zh-Hant"])).recoverPrintedHan)
        try Data([1]).write(to: root.appendingPathComponent("chi_sim.traineddata"))
        let plan = try XCTUnwrap(select(["zh-Hans", "zh_CN", "en"]))
        XCTAssertEqual(plan.models, "chi_sim")
        XCTAssertEqual(plan.modelDirectory?.path, root.path)
        XCTAssertFalse(plan.recoverPrintedHan)
        XCTAssertEqual(plan.missingModels, ["eng"])
        for model in ["chi_tra", "eng"] {
            try Data([1]).write(to: root.appendingPathComponent(model + ".traineddata"))
        }
        XCTAssertEqual(select(["zh-Hans-CN", "en", "zh_TW"])?.models, "chi_sim+eng+chi_tra")
        XCTAssertEqual(select(["zh-HK", "zh-Hant"])?.models, "chi_tra")
        XCTAssertEqual(select(["zh", "zh-Hant"])?.missingModels, [])
        XCTAssertEqual(Plan.select(["zh"], executable: runner, environment: [:])?.missingModels, ["chi_sim"])
    }

    func testHanTSVPreservesLatinWordsAndLargeGaps() {
        let words = [(2, "试"), (15, "验"), (35, "X"), (58, "项"), (70, "目"), (118, "乙")]
        let tsv = words.map { x, word in
            "5\t1\t1\t1\t1\t1\t\(x)\t8\t12\t13\t92\t\(word)"
        }.joined(separator: "\n")
        let size = CGSize(width: 140, height: 36)
        let rows = ScanTextFallback.lines(tsv: tsv, pixels: size, size: size, joinHan: true)
        XCTAssertEqual(rows.map(\.text), ["试验 X 项目", "乙"])
        XCTAssertEqual(rows.first?.wordBoxes?.map(\.width), [25, 12, 24])
        XCTAssertEqual(ScanTextFallback.lines(tsv: tsv, pixels: size, size: size).first?.text, "试 验 X 项 目")
    }

    private let size = CGSize(width: 192, height: 100)
    private let words = [["温度", "湿度", "质量"], ["数据", "能源", "测量"], ["研究", "科学", "结果"]]

    private func raster(_ labels: [[String]]) throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 576, height: 300, bitsPerComponent: 8,
                                          bytesPerRow: 640, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 576, height: 300))
        ctx.setFillColor(gray: 0, alpha: 1)
        for i in 0...3 {
            ctx.fill(CGRect(x: 18 + i * 180, y: 15, width: 2, height: 270))
            ctx.fill(CGRect(x: 18, y: 15 + i * 90, width: 540, height: 2))
        }
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 34, nil)
        for (r, row) in labels.enumerated() {
            for (c, text) in row.enumerated() {
                let chars = Array(text.utf16)
                var glyphs = [CGGlyph](repeating: 0, count: chars.count)
                XCTAssertTrue(CTFontGetGlyphsForCharacters(font, chars, &glyphs, chars.count))
                let points = chars.indices.map { CGPoint(x: 48 + c * 180 + $0 * 34, y: 228 - r * 90) }
                CTFontDrawGlyphs(font, glyphs, points, chars.count, ctx)
            }
        }
        return try XCTUnwrap(ctx.makeImage())
    }

    func testPureChineseGridNeedsNoEnglishWordBoxes() throws {
        let image = try raster(words)
        let tables = ScannedTable.detect(in: image, size: size)
        let grid = try XCTUnwrap(tables.first)
        let recovered = PrintedHan().ruledLines(tables, image: image, size: size)
        XCTAssertEqual(grid.recognize(recovered)?.rectangularRows, words)
        XCTAssertTrue(PrintedHan().ruledLines([], image: image, size: size).isEmpty)
    }

    func testTableUpdateRetainsNumbersNativeHanAndStructure() throws {
        let image = try raster(words)
        let content = try XCTUnwrap(ScannedCellContent(image: image, size: size))
        let grid = try XCTUnwrap(ScannedTable.detect(in: image, size: size).first)
        let original = [["12.7kg", "A15", "已有"], ["ERR", "ABC", "DEF"], ["?", "XX", "1"]]
        var lines: [TextLine] = []
        for (r, row) in original.enumerated() {
            for (c, text) in row.enumerated() {
                lines.append(try XCTUnwrap(TextLine(text: text, bounds: CGRect(x: 15 + c * 60, y: 12 + r * 30,
                                                                               width: 28, height: 12))))
            }
        }
        let table = try XCTUnwrap(grid.recognize(lines))
        var blocks = [PaperBlock(.table, bounds: grid.bounds, text: "A", tableRows: original, table: table)]
        PrintedHan().recover(&blocks, content: content)
        let updated = try XCTUnwrap(blocks[0].table)
        XCTAssertEqual(updated.rectangularRows, [original[0], words[1], ["?", words[2][1], "1"]])
        XCTAssertEqual(updated.rows.map(\.bounds), table.rows.map(\.bounds))
        XCTAssertEqual(updated.rows.map(\.role), table.rows.map(\.role))
        XCTAssertEqual(blocks[0].tableRows, updated.rectangularRows)
        XCTAssertEqual(blocks[0].text, "A")
    }

    func testLetterOnlyGridCannotSupplyHanEvidence() throws {
        let image = try raster([["PDF", "USD", "CPU"], ["X", "AB", "12"], ["ABC", "Q", "XYZ"]])
        let tables = ScannedTable.detect(in: image, size: size)
        XCTAssertFalse(tables.isEmpty)
        XCTAssertTrue(PrintedHan().ruledLines(tables, image: image, size: size).isEmpty)
        let content = try XCTUnwrap(ScannedCellContent(image: image, size: size))
        var budget = 12
        XCTAssertNil(content.hanSymbols(in: CGRect(x: 8, y: 8, width: 40, height: 15), budget: &budget))
        XCTAssertEqual(budget, 12)
    }
}

extension PrintedHanTests {
    func testConfiguredModelIsPassedToIsolatedWorker() throws {
        // Contract test only. The fixture emits a fixed TSV response when
        // given both requested models and a single directory argument.
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("ocr test " + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let worker = root.appendingPathComponent("reader")
        let script = #"""
        #!/bin/sh
        set -eu
        test "$5" = "-l"
        test "$6" = "chi_tra+eng"
        test "$9" = "--tessdata-dir"
        test "${10}" = "$(dirname "$0")"
        test "${11}" = "-c"
        test "${12}" = "tessedit_create_tsv=1"
        printf '5\t1\t1\t1\t1\t1\t12\t30\t30\t24\t96\t測\n'
        printf '5\t1\t1\t1\t1\t2\t43\t30\t30\t24\t96\t試\n'
        """#
        try script.write(to: worker, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: worker.path)
        let plan = Plan(models: "chi_tra+eng", recoverPrintedHan: false, modelDirectory: root)
        let result = try ScanTextFallback.read(raster(words), size: size, executable: worker, language: plan)
        XCTAssertEqual(result.map(\.text), ["測試"])
        XCTAssertEqual(result.first?.bounds.minX, 4)
    }
}
