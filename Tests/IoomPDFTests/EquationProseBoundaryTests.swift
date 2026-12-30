import Foundation
import XCTest
@testable import IoomPDF

final class EquationProseBoundaryTests: XCTestCase {
    private func displays(_ value: String, at x: CGFloat = 40, detached: Bool = false) -> [PaperBlock] {
        func row(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> TextLine {
            TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 10))!
        }
        var lines = [row("Consider an identity for the given parameters.", 40, 25, 240),
                     row(value, x, 60, detached ? 90 : 280 - x),
                     row("This concludes our proof of the identity.", 40, 95, 240)]
        if detached {
            lines += [row("= x", 150, 60, 25), row("(7)", 260, 60, 20)]
        }
        return PageLayout(lines: lines, size: CGSize(width: 320, height: 400)).equations(outside: [])
    }

    func testMarginTextWithDetachedMath() {
        XCTAssertTrue(displays("for x", detached: true).isEmpty)
        XCTAssertTrue(displays("x-value", detached: true).isEmpty)
        XCTAssertEqual(displays("SIN x + CoS y", detached: true).count, 1)
        XCTAssertEqual(displays("a1_b2", detached: true).count, 1)
    }

    func testEquationsAtMarginRequireMoreProseEvidence() {
        XCTAssertEqual(displays("value + test (7)").first?.equationNumbers?.first?.value, "7")
        XCTAssertEqual(displays("value = test", detached: true).count, 1)
        XCTAssertEqual(displays("value = test POLYLOG (7)").count, 1)
        XCTAssertTrue(displays("value + test result (7)").isEmpty)
        XCTAssertTrue(displays("value = test result", detached: true).isEmpty)
        XCTAssertEqual(displays("value = transform(inputs) (7)", at: 95).count, 1)
    }

    func testCombiningMarksAreNotStandaloneASCII() {
        // An accented third letter does not complete a three-letter ASCII word.
        XCTAssertEqual(displays("value + test aco\u{301}x (7)").count, 1)
        XCTAssertTrue(displays("value + test acox (7)").isEmpty)
        XCTAssertTrue(displays("这里给出了完整的证明 + x (7)").isEmpty)
    }

    func testAppendixTagsRequireNativeSeparatedTokensAndMath() {
        XCTAssertEqual(displays("x = a + b (A.3)", at: 85).first?.equationNumbers?.first?.value, "A.3")
        XCTAssertEqual(displays("f(t) = g(t) (B12a)", at: 85).first?.equationNumbers?.first?.value, "B12a")
        XCTAssertNil(displays("x = f(B12a)", at: 85).first?.equationNumbers)
        XCTAssertTrue(displays("See the method in (B12a)").isEmpty)
        XCTAssertNil(PageLayout.equationNumber("(B12a)"))
        XCTAssertNil(PageLayout.equationNumber("(AB12)", allowingAppendix: true))
        XCTAssertNil(PageLayout.equationNumber("(A2026)", allowingAppendix: true))
        XCTAssertTrue(PageLayout.isNumberedExpression("a = b (A.2)"))
        XCTAssertFalse(PageLayout.isNumberedExpression("a = f(A.2)"))
    }

    func testAppendixSubequationsWithSplitPunctuationKeepEachTag() {
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> TextLine {
            TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 10))!
        }
        let lines = [
            line("We use the following identities.", 40, 25, 240),
            line("E = mc, (B2a)", 115, 60, 165),
            line("E = mc²", 115, 74, 45), line(", (B2b)", 160, 74, 120),
            line("E = mc³.", 115, 88, 45), line("(B2c)", 253, 88, 27),
            line("The same result follows from (B2c)", 40, 120, 240)
        ]
        let blocks = PageLayout(lines: lines, size: CGSize(width: 320, height: 400)).equations(outside: [])
        XCTAssertEqual(blocks.flatMap { $0.equationNumbers ?? [] }.map(\.value), ["B2a", "B2b", "B2c"])
    }

    func testCrossColumnLineNumberRequiresMatchingRightEdgeGlyphs() {
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> TextLine {
            TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 10))!
        }
        let lines = [
            line("The left column has a line number.", 40, 25, 240),
            line("The right column defines this relation.", 320, 25, 240),
            line("E = mc²", 415, 60, 45), line(". (D3b)257", 230, 60, 330),
            line("The following paragraph includes a year (2021).", 40, 100, 520)
        ]
        let layout = PageLayout(lines: lines, size: CGSize(width: 600, height: 420), preferredGutter: 300)
        func tags(_ glyphs: String) -> [PaperEquationNumber] {
            var calls = 0
            let blocks = layout.equations(outside: [], characters: { region in
                calls += 1
                XCTAssertGreaterThan(region.minX, 450)
                return glyphs.enumerated().map { i, c in
                    let box = c == ")" ? CGRect(x: 422, y: 60, width: 133, height: 10)
                        : CGRect(x: 535 + i * 5, y: 60, width: 5, height: 10)
                    return SpatialCharacter(text: String(c), bounds: box, followsSpace: false, offset: i)
                }
            })
            XCTAssertEqual(calls, 1)
            return blocks.flatMap { $0.equationNumbers ?? [] }
        }
        XCTAssertEqual(tags("(D3b)").map(\.value), ["D3b"])
        XCTAssertEqual(tags("(D3b)").first?.bounds, CGRect(x: 535, y: 60, width: 25, height: 10))
        XCTAssertTrue(tags("(D3c)").isEmpty)
        XCTAssertTrue(tags("(D3b)257").isEmpty)
    }
}
