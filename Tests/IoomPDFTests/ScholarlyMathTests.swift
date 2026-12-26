import Foundation
import XCTest
@testable import IoomPDF

final class ScholarlyMathTests: XCTestCase {
    func testMathAcrossRunsPreservesStylesAndUTF16Offsets() {
        let cell = PaperTable.Cell(runs: [
            .init(text: "📝 ", isBold: true, isUnderlined: false),
            .init(text: "k1", isBold: false, isUnderlined: false),
            .init(text: " “1 &", isBold: false, isUnderlined: true)
        ], columnSpan: 1, bounds: nil)
        let math = PaperInlineFormula(start: 3, length: 5, latex: "k'=1", prefixSpace: false,
                                      suffixSpace: false, detached: nil)
        XCTAssertEqual(PaperDocument.styledCell(cell, html: true, formulas: [math]),
                       "<strong>📝 </strong>$k'=1$<u> &amp;</u>")
    }

    func testMarkdownEscapesPipesAndKeepsOriginalTextForInvalidMath() {
        let cell = PaperTable.Cell(runs: [.init(text: "x", isBold: false, isUnderlined: false)],
                                   columnSpan: 1, bounds: nil)
        func render(_ latex: String, length: Int = 1) -> String {
            let math = PaperInlineFormula(start: 0, length: length, latex: latex, prefixSpace: nil,
                                          suffixSpace: nil, detached: nil)
            return PaperDocument.styledCell(cell, html: false, formulas: [math])
        }
        XCTAssertEqual(render("|x|"), #"$\|x\|$"#)
        XCTAssertEqual(render(#"\href{url}{x}"#), "x")
        XCTAssertEqual(render("y", length: 2), "x")
    }

    func testLegacyFormulaCollectionWithoutTableCells() throws {
        let json = Data(#"{"display":[],"inline":[]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(PaperFormulas.self, from: json).tableCells)
    }

    func testWideDisplayDoesNotCaptureProseWithInlineMath() throws {
        func equations(_ start: String) -> [PaperBlock] {
            func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> TextLine {
                TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 10))!
            }
            let lines = [
                line("The following inequality describes the result.", 40, 35, 240),
                line(start, 43, 72, 82),
                line("x + y", 139, 66, 30), line("z", 146, 78, 8),
                line("+ b", 182, 72, 94),
                line("We now apply this inequality to the system.", 40, 105, 240)
            ]
            return PageLayout(lines: lines, size: CGSize(width: 320, height: 480)).equations(outside: [])
        }
        XCTAssertEqual(equations("wmin =").count, 1)
        XCTAssertTrue(equations("define w =").isEmpty)
        XCTAssertTrue(equations("x, respectively, y =").isEmpty)
    }

    func testStretchedSelectionNeedsBothNotationAndMatchingDelimiter() {
        let prose = TextLine(text: "This is the bound for the approximation error",
                             bounds: CGRect(x: 25, y: 20, width: 225, height: 70))!
        let close = TextLine(text: "n", bounds: CGRect(x: 242, y: 30, width: 14, height: 60))!
        let formula = TextLine(text: "a = x", bounds: CGRect(x: 75, y: 45, width: 45, height: 10))!
        for lines in [[prose], [prose, close], [prose, formula]] {
            XCTAssertEqual(PageLayout.trimSharedDelimiters(lines, height: 10)[0].bounds, prose.bounds)
        }
        let result = PageLayout.trimSharedDelimiters([prose, close, formula], height: 10)
        XCTAssertEqual(result[0].text, prose.text)
        XCTAssertEqual(result[0].bounds.maxY, close.bounds.minY)
        XCTAssertEqual(result[1].bounds, close.bounds)
    }

    func testSingleLabelAllowsOnlyProseOutsideTheDisplayBaseline() throws {
        func detect(_ labelY: CGFloat) -> [PaperBlock] {
            func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat = 10) -> TextLine {
                TextLine(text: text, bounds: CGRect(x: x, y: y, width: w, height: h))!
            }
            let lines = [
                line("Consider the following bound on the norm.", 40, 30, 235),
                line("B = x", 80, 45, 92, 55), line("(12)", 257, labelY, 18),
                line("All variables in this expression are positive.", 40, 90, 235)
            ]
            return PageLayout(lines: lines, size: CGSize(width: 320, height: 420)).equations(outside: [])
        }
        let display = try XCTUnwrap(detect(66).first)
        XCTAssertEqual(display.equationNumbers?.map(\.value), ["12"])
        XCTAssertEqual(display.bounds.maxY, 90)
        XCTAssertTrue(detect(89).isEmpty)
    }

    func testMarginDisplaysRequireMathematicalStructureAndSpace() {
        func detect(_ text: String, x: CGFloat = 40, next: CGFloat = 91) -> [PaperBlock] {
            func row(_ value: String, _ left: CGFloat, _ y: CGFloat, _ width: CGFloat) -> TextLine {
                TextLine(text: value, bounds: CGRect(x: left, y: y, width: width, height: 10))!
            }
            let lines = [row("We establish the following identity.", 40, 31, 240),
                         row(text, x, 60, 100),
                         row("The result holds for all parameters.", 40, next, 240)]
            return PageLayout(lines: lines, size: CGSize(width: 320, height: 400)).equations(outside: [])
        }
        XCTAssertEqual(detect("∂L/∂q = 0").count, 1)
        XCTAssertEqual(detect("D(f)(t) = g(t)").count, 1)
        XCTAssertTrue(detect("x = 7").isEmpty)
        XCTAssertTrue(detect("∂L/∂q = 0", next: 72).isEmpty)
        XCTAssertTrue(detect("(N = 509). Long description.", x: 101).isEmpty)
        XCTAssertEqual(detect("ABC ≪ XYZ + PQR + DEF", x: 101).count, 1)
    }

    func testDetachedNumbersSeparateOverlappingSelections() throws {
        func row(_ value: String, _ left: CGFloat, _ y: CGFloat, _ width: CGFloat, _ h: CGFloat = 10) -> TextLine {
            TextLine(text: value, bounds: CGRect(x: left, y: y, width: width, height: h))!
        }
        let lines = [row("We obtain two independent identities.", 40, 28, 240),
                     row("A = B + C", 100, 50, 90, 17), row("(3.15a)", 249, 53, 31),
                     row("D = E + F", 102, 65, 91, 17), row("(3.15b)", 249, 68, 31),
                     row("They hold for all positive parameters.", 40, 98, 240)]
        let layout = PageLayout(lines: lines, size: CGSize(width: 320, height: 400))
        let blocks = layout.equations(outside: [])
        XCTAssertEqual(blocks.compactMap { $0.equationNumbers?.first?.value }, ["3.15a", "3.15b"])
        let first = try XCTUnwrap(blocks.first)
        let last = try XCTUnwrap(blocks.last)
        XCTAssertLessThanOrEqual(first.bounds.maxY, last.bounds.minY)
        XCTAssertTrue(first.bounds.contains(lines[2].bounds))
        XCTAssertTrue(last.bounds.contains(lines[4].bounds))
    }

    func testNumberedDenominatorIsNotATitle() {
        XCTAssertTrue(PageLayout.isNumberedExpression("a + b (1)"))
        XCTAssertFalse(PageLayout.isNumberedExpression("A Study of A + B (2026)"))
        XCTAssertFalse(PageLayout.isNumberedExpression("A Survey of Systems (2)"))
    }

    func testAlgorithmWithMixedCaseNameAndProse() {
        XCTAssertEqual(PageLayout.captionKind("Algorithm 3 x-Net"), .algorithm)
        XCTAssertNil(PageLayout.captionKind("Algorithm 3 uses this rule."))
        XCTAssertNil(PageLayout.captionKind("Algorithm 2 k-means is used here."))
    }
}
