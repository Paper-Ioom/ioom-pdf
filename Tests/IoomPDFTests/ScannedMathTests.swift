import CoreGraphics
import Foundation
import XCTest
@testable import IoomPDF

final class ScannedMathTests: XCTestCase {
    private let size = CGSize(width: 300, height: 240)

    private func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat = 16) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 10))!
    }

    func testSparseOCRSeparatesMarginLabelsAndRejectsInvalidCoordinates() {
        let rows = [
            "5\t1\t1\t1\t1\t1\t80\t40\t20\t18\t91\tlet",
            "5\t1\t1\t1\t1\t2\t108\t40\t20\t18\t90\tx",
            "5\t1\t1\t1\t1\t3\t492\t40\t32\t20\t81\t(3)",
            "5\t1\t1\t1\t1\t4\t-1\t40\t98\t20\t92\tbad",
            "5\t1\t1\t1\t1\t5\t590\t40\t12\t20\t90\tbad"
        ]
        let lines = ScanTextFallback.lines(tsv: rows.joined(separator: "\n"),
                                           pixels: CGSize(width: 600, height: 480), size: size)
        XCTAssertEqual(lines.map(\.text), ["let x", "(3)"])
        XCTAssertEqual(lines.last?.bounds, CGRect(x: 246, y: 20, width: 16, height: 10))
    }

    func testTallClosingDelimiterDoesNotAbsorbDetachedTag() {
        let rows = [
            "5\t1\t1\t1\t1\t1\t410\t50\t18\t46\t82\t)",
            "5\t1\t1\t1\t1\t2\t450\t62\t27\t20\t93\t(4)"
        ]
        let lines = ScanTextFallback.lines(tsv: rows.joined(separator: "\n"),
                                           pixels: CGSize(width: 600, height: 480), size: size)
        XCTAssertEqual(lines.map(\.text), [")", "(4)"])
        XCTAssertEqual(lines.last?.bounds.height, 10)
    }

    func testOmittedLabelNeedsIsolatedInkAtEstablishedMargin() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 240, bitsPerComponent: 8,
                                               bytesPerRow: 320, space: CGColorSpaceCreateDeviceGray(),
                                               bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        let prose = [42, 65, 156].map { line("The paragraph reaches the text margin.", 34, CGFloat($0), 232) }
        let tall = try XCTUnwrap(TextLine(text: "b = f(x)", bounds: CGRect(x: 130, y: 90, width: 60, height: 24)))
        let other = line("a = 1", 80, 97, 40)
        let rows = prose + [tall, other]
        func proposals(_ rows: [TextLine], limit: Int = 1) throws -> [CGRect] {
            let image = try XCTUnwrap(context.makeImage())
            return ScanTextFallback.omittedLabelBounds(among: rows, size: size, image: image, limit: limit)
        }
        XCTAssertTrue(try proposals(rows).isEmpty)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 252, y: 240 - 106, width: 13, height: 8))
        XCTAssertEqual(try proposals(rows), [CGRect(x: 252, y: 98, width: 13, height: 8)])
        XCTAssertTrue(try proposals(rows, limit: 0).isEmpty)
        XCTAssertTrue(try proposals(prose + [tall]).isEmpty)
        XCTAssertTrue(try proposals(Array(rows.dropFirst())).isEmpty)
        XCTAssertTrue(try proposals(rows + [line("(8)", 252, 98, 13)]).isEmpty)
        context.fill(CGRect(x: 234, y: 240 - 106, width: 18, height: 8))
        XCTAssertTrue(try proposals(rows).isEmpty)
    }

    func testSingleScanTagNeedsAnEstablishedMarginAndDetachedMathBody() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 240, bitsPerComponent: 8,
                                               bytesPerRow: 320, space: CGColorSpaceCreateDeviceGray(),
                                               bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 92, y: 240 - 115, width: 110, height: 20))
        let image = try XCTUnwrap(context.makeImage())
        let tag = line("(1)", 250, 100)
        let prose = [20, 42, 180].map { line("A long line reaching the right margin", 34, CGFloat($0), 232) }
        let rows = [tag] + prose
        XCTAssertTrue(PageLayout.isIsolatedScanLabel(tag.bounds, in: prose, size: size))
        XCTAssertFalse(PageLayout.isIsolatedScanLabel(tag.bounds, in: Array(prose.prefix(2)), size: size))
        let layout = PageLayout(lines: rows, size: size)
        let blocks = layout.scannedEquations(in: image, outside: [])
        XCTAssertEqual(blocks.compactMap { $0.equationNumbers?.first?.value }, ["1"])
        let inline = rows + [line("An inline citation", 120, 100, 129)]
        XCTAssertFalse(PageLayout.isIsolatedScanLabel(tag.bounds, in: inline, size: size))
        XCTAssertTrue(PageLayout(lines: inline, size: size).scannedEquations(in: image, outside: []).isEmpty)
        XCTAssertTrue(layout.scannedEquations(in: image, outside: [
            PaperBlock(.figure, bounds: CGRect(x: 72, y: 98, width: 190, height: 20))
        ]).isEmpty)
    }

    func testFullWidthScanRequiresSeparateNumeratorsAndDenominators() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 240, bitsPerComponent: 8,
                                               bytesPerRow: 320, space: CGColorSpaceCreateDeviceGray(),
                                               bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(gray: 0, alpha: 1)
        func mark(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat) {
            context.fill(CGRect(x: x, y: size.height - y - 1, width: w, height: 1))
        }
        let bounds = CGRect(x: 35, y: 90, width: 229, height: 28)
        let prose = [12, 24, 36, 48, 60, 140, 152, 164, 176].map {
            line("We use the same test for all samples.", 34, CGFloat($0), 232)
        }
        let tall = try XCTUnwrap(TextLine(text: "|x = letters > (", bounds: CGRect(x: 35, y: 90, width: 140, height: 28)))
        let fragments = [tall, line("1", 190, 91), line("1", 220, 91), line(") z", 248, 99)]
        let layout = PageLayout(lines: prose + fragments, size: size)
        for x in [184, 214] {
            mark(CGFloat(x), 104, 19)
            mark(CGFloat(x + 7), 96, 4)
        }
        mark(189, 112, 10)
        let incomplete = try XCTUnwrap(context.makeImage())
        XCTAssertFalse(layout.hasAdjacentFractions(in: incomplete, bounds: bounds))
        XCTAssertTrue(layout.equations(outside: [], scan: incomplete).isEmpty)
        mark(219, 112, 10)
        let complete = try XCTUnwrap(context.makeImage())
        XCTAssertTrue(layout.hasAdjacentFractions(in: complete, bounds: bounds))
        XCTAssertEqual(layout.equations(outside: [], scan: complete).count, 1)
        XCTAssertTrue(layout.equations(outside: []).isEmpty)
        let adjacent = PageLayout(lines: prose + fragments + [line("Another line of text", 34, 79, 232)], size: size)
        XCTAssertTrue(adjacent.equations(outside: [], scan: complete).isEmpty)

        // Sparse OCR may keep the tall delimiters but lose every operator.
        let left = try XCTUnwrap(TextLine(text: "(ab", bounds: CGRect(x: 180, y: 90, width: 26, height: 28)))
        let right = try XCTUnwrap(TextLine(text: ") x", bounds: CGRect(x: 210, y: 90, width: 54, height: 28)))
        let start = line("|a|", 35, 99)
        let noOperator = PageLayout(lines: prose + [start, left, right], size: size)
        XCTAssertEqual(noOperator.equations(outside: [], scan: complete).count, 1)
        XCTAssertTrue(noOperator.equations(outside: [], scan: incomplete).isEmpty)
        XCTAssertTrue(noOperator.equations(outside: []).isEmpty)
        let shifted = try XCTUnwrap(TextLine(text: "(ab", bounds: left.bounds.offsetBy(dx: -35, dy: 0)))
        for rows in [[start, shifted, right], [line("description", 35, 99), left, right],
                     [start, left, right, line("Another line of text", 34, 79, 232)]] {
            XCTAssertTrue(PageLayout(lines: prose + rows, size: size).equations(outside: [], scan: complete).isEmpty)
        }
    }

    func testNeighbouringLabelsSplitAtWhitespaceInsteadOfThroughALimit() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 240, bitsPerComponent: 8,
                                               bytesPerRow: 320, space: CGColorSpaceCreateDeviceGray(),
                                               bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(gray: 0, alpha: 1)
        // Label midpoint is y=90. The first equation's limit reaches y=94.
        for (x, y, width, height) in [(98, 65, 106, 21), (116, 88, 18, 6), (98, 98, 106, 14)] {
            context.fill(CGRect(x: x, y: 240 - y - height, width: width, height: height))
        }
        let image = try XCTUnwrap(context.makeImage())
        let layout = PageLayout(lines: [line("(3)", 250, 70), line("(4)", 250, 100)], size: size)
        let blocks = layout.scannedEquations(in: image, outside: [])
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks.first?.equationBodyBounds?.maxY, 94)
        XCTAssertEqual(blocks.last?.equationBodyBounds?.minY, 98)
    }

    func testRepeatedScanNumberOnlyNominatesAnInteriorGapInOneColumn() {
        func candidate(_ middle: String, before: String = "(4)", after: String = "(6)",
                       x: CGFloat = 250, extra: [TextLine] = []) -> String? {
            let row = line(middle, 250, 85)
            let tags = [line(after, x, 125), row, line(before, 250, 45)] + extra
            return ScanTextFallback.duplicateLabelCandidate(row, among: tags)
        }
        XCTAssertEqual(candidate("(6)"), "5")
        XCTAssertEqual(candidate("(4)"), "5")
        XCTAssertNil(candidate("(5)"))
        XCTAssertNil(candidate("(6)", before: "(3)"))
        XCTAssertNil(candidate("(6)", x: 110))
        XCTAssertNil(candidate("(6)", extra: [line("(5)", 250, 170)]))
        XCTAssertNil(candidate("(6)", extra: [line("(9)", 250, 105)]))
        XCTAssertNil(candidate("(6a)", after: "(6a)"))
        XCTAssertNil(candidate("(1)", before: "(1)", after: "(1)"))
        XCTAssertNil(candidate("(06)", before: "(04)", after: "(06)"))
        let edge = line("(6)", 250, 50)
        XCTAssertNil(ScanTextFallback.duplicateLabelCandidate(edge, among: [edge, line("(6)", 250, 85)]))
    }

    func testScanIncludesFractionAndAvoidsProseFiguresAndIsolatedLabels() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 240, bitsPerComponent: 8,
                                               bytesPerRow: 320, space: CGColorSpaceCreateDeviceGray(),
                                               bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(gray: 0, alpha: 1)
        for y in [50, 110] {
            for offset in [-9, 0, 8] {
                context.fill(CGRect(x: 98, y: 240 - (y + offset) - 3, width: 76, height: 3))
            }
        }
        let image = try XCTUnwrap(context.makeImage())
        let tags = [line("(1)", 250, 45), line("(2)", 250, 105)]
        let layout = PageLayout(lines: tags + [line("where the values are positive.", 35, 72, 200)], size: size)
        let blocks = layout.scannedEquations(in: image, outside: [])
        XCTAssertEqual(blocks.compactMap { $0.equationNumbers?.first?.value }, ["1", "2"])
        let first = try XCTUnwrap(blocks.first)
        XCTAssertTrue(first.bounds.contains(CGRect(x: 98, y: 41, width: 76, height: 20)))
        let body = try XCTUnwrap(first.equationBodyBounds)
        XCTAssertTrue(first.bounds.contains(body))
        XCTAssertFalse(body.intersects(tags[0].bounds))
        let data = try JSONEncoder().encode(first)
        XCTAssertEqual(try JSONDecoder().decode(PaperBlock.self, from: data).equationBodyBounds, body)
        let legacy = Data(#"{"kind":"equation","bounds":[[10,10],[70,15]]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(PaperBlock.self, from: legacy).equationBodyBounds)
        XCTAssertLessThan(first.bounds.maxY, 72)
        let figure = PaperBlock(.figure, bounds: CGRect(x: 70, y: 90, width: 140, height: 40))
        XCTAssertEqual(layout.scannedEquations(in: image, outside: [figure]).count, 1)
        for other in [line("(2)", 162, 105), line("(1)", 250, 105)] {
            XCTAssertTrue(PageLayout(lines: [tags[0], other], size: size)
                .scannedEquations(in: image, outside: []).isEmpty)
        }
    }

    func testOutlinedArrowRequiresOperandsAndPageCenter() throws {
        let layout = PageLayout(lines: [line("Before", 24, 20), line("After", 24, 105)], size: size)
        func shapes(offset: Int) -> [PDFTableMarks.Outline] {
            var row = [105, 115, 125, 135, 159, 169, 179, 189].map {
                PDFTableMarks.Outline(bounds: CGRect(x: $0 + offset, y: 48, width: 6, height: 9), contours: 1)
            }
            row.append(.init(bounds: CGRect(x: 145 + offset, y: 51, width: 10, height: 4),
                             contours: 1, rightArrow: true))
            return row
        }
        let centered = shapes(offset: 0)
        let block = try XCTUnwrap(layout.outlinedEquations(centered, outside: []).first)
        XCTAssertTrue(block.equationPreviewOnly)
        XCTAssertNil(block.equationNumbers)
        XCTAssertTrue(layout.outlinedEquations(shapes(offset: 40), outside: []).isEmpty)
        XCTAssertTrue(layout.outlinedEquations(Array(centered.dropLast()), outside: []).isEmpty)
    }

    func testOutlinedContinuationNeedsTrailingRelationAndAlignedRow() throws {
        let layout = PageLayout(lines: [line("Before", 24, 20), line("After", 24, 105)], size: size)
        func glyphs(_ start: Int, _ y: Int) -> [PDFTableMarks.Outline] {
            (0..<4).map { i in
                let rect = CGRect(x: start + i * 9, y: y, width: 6, height: 9)
                return PDFTableMarks.Outline(bounds: rect, contours: 1)
            }
        }
        let row = glyphs(56, 45) + [.init(bounds: CGRect(x: 94, y: 48, width: 9, height: 3), contours: 2)]
        var next = glyphs(56, 63)
        next += glyphs(96, 63)
        let block = try XCTUnwrap(layout.outlinedEquations(row + next, outside: []).first)
        XCTAssertTrue(block.bounds.contains(next.last!.bounds))
        XCTAssertTrue(layout.outlinedEquations(row + glyphs(104, 63), outside: []).isEmpty)
        XCTAssertTrue(layout.outlinedEquations(row + glyphs(56, 80), outside: []).isEmpty)
    }

    func testOutlinedEquationNeedsCompoundOperatorAndClearTextGap() throws {
        let before = line("We evaluate the following expression.", 24, 20, 240)
        let after = line("The estimate holds for all observations.", 24, 84, 240)
        let tag = line("(2)", 25, 48)
        let layout = PageLayout(lines: [before, tag, after], size: size)
        var shapes = [56, 64, 89, 97].map {
            PDFTableMarks.Outline(bounds: CGRect(x: $0, y: 48, width: 6, height: 9), contours: 1)
        }
        let op = CGRect(x: 74, y: 51, width: 9, height: 3)
        shapes.append(.init(bounds: op, contours: 2))
        let block = try XCTUnwrap(layout.outlinedEquations(shapes, outside: []).first)
        XCTAssertTrue(block.equationPreviewOnly)
        XCTAssertEqual(block.equationNumbers?.first?.value, "2")
        XCTAssertTrue(block.bounds.contains(tag.bounds))
        XCTAssertFalse(try XCTUnwrap(block.equationBodyBounds).intersects(tag.bounds))
        let prose = PageLayout(lines: [before, line("some text in this row", 110, 49, 120), after], size: size)
        XCTAssertTrue(prose.outlinedEquations(shapes, outside: []).isEmpty)
        XCTAssertTrue(layout.outlinedEquations(shapes, outside: [PaperBlock(.table, bounds: op)]).isEmpty)
        shapes[4] = .init(bounds: op, contours: 1)
        XCTAssertTrue(layout.outlinedEquations(shapes, outside: []).isEmpty)
    }
}
