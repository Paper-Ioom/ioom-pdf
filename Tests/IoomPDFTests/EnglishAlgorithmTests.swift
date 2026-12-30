import Foundation
import XCTest
@testable import IoomPDF

final class EnglishAlgorithmTests: XCTestCase {
    private let frame = CGRect(x: 25, y: 20, width: 250, height: 130)

    private func fragment(_ text: String, _ x: CGFloat, _ y: CGFloat,
                          _ width: CGFloat = 70, _ height: CGFloat = 10) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: height))!
    }

    private func layout(_ lines: [TextLine]) -> PageLayout {
        PageLayout(lines: lines, size: CGSize(width: 300, height: 200))
    }

    func testOversizedMathFragmentsAndSubscriptsStayOnTheirInstruction() throws {
        let page = layout([
            fragment("Require: step size", 30, 25),
            fragment("while active do", 40, 37),
            fragment("u ← a/(1−β", 50, 49),
            fragment("1) (first moment)", 58, 49, 160, 40),
            fragment("v ← b/(1−β", 50, 61),
            fragment("2) (second moment)", 117, 62, 112),
            fragment("update parameters", 50, 73, 130, 35),
            fragment("end while", 40, 85),
            fragment("return v", 40, 97)
        ])
        let steps = try XCTUnwrap(page.algorithmLines(in: frame) { _ in
            XCTFail("Unnumbered instructions do not require glyph extraction")
            return []
        })
        XCTAssertEqual(steps.map(\.text), ["Require: step size", "while active do", "u ← a/(1−β 1) (first moment)",
                                         "v ← b/(1−β 2) (second moment)", "update parameters", "end while", "return v"])
        XCTAssertEqual(steps.map(\.indentation), [0, 1, 2, 2, 2, 1, 1])
        XCTAssertTrue(steps.allSatisfy { $0.label == nil && $0.bounds.height < 20 })
    }

    func testBottomCaptionWithBareStepNumbersAndSplitDeclarations() throws {
        let lines = [
            fragment("A paragraph above the algorithm.", 30, 24),
            fragment("Input", 42, 38, 20), fragment(": an array", 66, 38),
            fragment("Output: a total", 42, 50),
            fragment("1 for each item do", 30, 62),
            fragment("2", 30, 74, 5), fragment("sum ← sum + item;", 60, 74),
            fragment("3 end", 30, 86),
            fragment("4 return sum", 30, 98)
        ]
        let page = layout(lines)
        let body = try XCTUnwrap(page.declaredAlgorithmBody(lines))
        XCTAssertEqual(body.minY, 38)
        let steps = try XCTUnwrap(page.algorithmLines(in: body, readingCharacters: nil))
        XCTAssertEqual(steps.map(\.label), [nil, nil, "1", "2", "3", "4"])
        XCTAssertEqual(steps.map(\.text), ["Input : an array", "Output: a total", "for each item do",
                                         "sum ← sum + item;", "end", "return sum"])
        XCTAssertNil(page.declaredAlgorithmBody(lines.filter { !$0.text.hasPrefix("Output") }))
        XCTAssertNil(page.declaredAlgorithmBody(lines.filter { !$0.text.contains("for each") }))
        XCTAssertNil(page.declaredAlgorithmBody(lines + [fragment("Following paragraph", 30, 145)]))
    }

    func testConflictingInstructionsAndBrokenNumberingRemainUnstructured() {
        for middle in [[fragment("update x", 40, 37), fragment("update y", 41, 38)],
                       [fragment("1: update x", 40, 37), fragment("3: update y", 40, 49)]] {
            let page = layout([fragment("while active do", 30, 25)] + middle + [fragment("end while", 30, 62)])
            XCTAssertNil(page.algorithmLines(in: frame, readingCharacters: nil))
        }
    }

    func testNumberedStepsRetainDeclarationsAndLeadingDecimals() throws {
        let page = layout([
            fragment("Require: input", 30, 25),
            fragment("Ensure: output", 30, 37),
            fragment("1: 0.25", 40, 49),
            fragment("2: return", 40, 61)
        ])
        var glyphs: [SpatialCharacter] = []
        for (row, text) in ["1:0.25", "2:return"].enumerated() {
            for (column, c) in text.enumerated() {
                let box = CGRect(x: 40 + column * 5, y: 49 + row * 12, width: 5, height: 10)
                glyphs.append(SpatialCharacter(text: String(c), bounds: box, followsSpace: false, offset: glyphs.count))
            }
        }
        for source in [glyphs, []] {
            let steps = try XCTUnwrap(page.algorithmLines(in: frame) { _ in source })
            XCTAssertEqual(steps.map(\.text), ["Require: input", "Ensure: output", "0.25", "return"])
            XCTAssertEqual(steps.map(\.label), [nil, nil, "1:", "2:"])
            XCTAssertEqual(steps.map(\.indentation), [0, 0, 0, 0])
        }
    }
}
