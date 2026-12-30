import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedExpressionTableTests: XCTestCase {
    private let frame = CGRect(x: 10, y: 10, width: 256, height: 104)

    private func word(_ text: String, _ x: Int, _ y: Int, _ width: Int = 12) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x - width / 2, y: y - 3, width: width, height: 6))!
    }

    private func functions(prose: Bool = false) -> [TextLine] {
        var words = [word("Worst", 115, 21), word("case", 111, 30), word("Mean", 201, 21)]
        for (i, label) in ["Alpha", "Beta", "Gamma"].enumerated() {
            let y = 43 + 12 * i
            words.append(word(label, 34, y, 22))
            if prose {
                words += [word("(start)", 112, y), word("(end)", 201, y)]
            } else {
                words += [word("f(n", 104, y), word("+", 114, y + 1, 4), word("k?)", 122, y),
                          word("g(n)", 201, y)]
            }
        }
        return words
    }

    func testFunctionFactorsAndWrappedHeadersAreReadInOrder() throws {
        let words = functions() + [word("adjacent", 290, 43)]
        let table = try XCTUnwrap(ScannedExpressionTable.recognize(
            in: frame, lines: words.reversed(), rules: [12, 13, 36, 73]))
        XCTAssertEqual(table.columnCount, 3)
        XCTAssertEqual(table.rows.map(\.role), [.header, .data, .data, .data])
        XCTAssertEqual(table.rectangularRows[0], ["", "Worst case", "Mean"])
        XCTAssertEqual(table.rectangularRows[1], ["Alpha", "f(n + k?)", "g(n)"])
    }

    func testFunctionNameDetachedFromArguments() throws {
        let words = functions().flatMap { token -> [TextLine] in
            guard token.text == "g(n)" else { return [token] }
            let y = Int(token.bounds.midY)
            return [word("log", 194, y, 12), word("(n)", 208, y, 12)]
        }.filter { $0.text != "f(n" } + [43, 55, 67].map { word("(n", 104, $0) }
        let table = try XCTUnwrap(ScannedExpressionTable.recognize(in: frame, lines: words, rules: [12, 36, 73]))
        XCTAssertEqual(table.rectangularRows[2][2], "log (n)")
    }

    func testParenthesesOrMissingFunctionColumnAreInsufficient() {
        let rules: [CGFloat] = [12, 36, 73]
        XCTAssertNil(ScannedExpressionTable.recognize(in: frame, lines: functions(prose: true), rules: rules))
        XCTAssertNil(ScannedExpressionTable.recognize(in: frame, lines: functions().dropLast(), rules: rules))
        XCTAssertNil(ScannedExpressionTable.recognize(in: frame, lines: functions(), rules: [12, 73]))
    }

    private func grouped(lastLabel: String = "B", stubY: Int = 27, offset: Int = 0) -> [TextLine] {
        var words = [word("Mean", 106, 20), word("Cost", 208, 20), word("Run", 36, stubY),
                     word("A", 86, 34), word("B", 126, 34), word("A", 188, 34), word(lastLabel, 228, 34)]
        for i in 0..<5 {
            let y = 47 + i * 13
            words += [word("Run \(i)", 36, y, 26), word("55", 126, y)]
            if i != 0 { words.append(word("38", 86, y)) }
            if i < 3 {
                words += [word("2.9", 181, y), word("10³", 195, y), word("7.2", 228, y)]
            } else if i == 3 {
                words += [word("4.2", 200, y), word("10⁵", 216, y)]
            } else {
                words.append(word("4.2×10⁵", 208 + offset, y, 24))
            }
        }
        return words
    }

    func testIsolatedOCRDamageIsPreservedButCannotSupportAnEntireColumn() throws {
        let rules: [CGFloat] = [12, 40, 79, 107]
        func damaged(until y: CGFloat) -> [TextLine] {
            grouped(lastLabel: "_B").map { token in
                if token.bounds.midX == 126, token.text == "55", token.bounds.midY <= y {
                    return word("SS", 126, Int(token.bounds.midY))
                }
                return token
            }
        }
        let table = try XCTUnwrap(ScannedExpressionTable.recognize(in: frame, lines: damaged(until: 47), rules: rules))
        XCTAssertEqual(table.rectangularRows[1][4], "_B")
        XCTAssertEqual(table.rectangularRows[2][2], "SS")
        XCTAssertNil(ScannedExpressionTable.recognize(in: frame, lines: damaged(until: 60), rules: rules))
        XCTAssertNil(ScannedExpressionTable.recognize(in: frame, lines: damaged(until: 110), rules: rules))
    }

    func testGroupedCellsNeedBothColumnAndSectionEvidence() throws {
        let rules: [CGFloat] = [12, 40, 79, 80, 107]
        let table = try XCTUnwrap(ScannedExpressionTable.recognize(in: frame, lines: grouped(), rules: rules))
        XCTAssertEqual(table.columnCount, 5)
        XCTAssertEqual(table.rows.count, 7)
        XCTAssertEqual(table.rows[0].cells.map(\.columnSpan), [1, 2, 2])
        XCTAssertEqual(table.rows[0].cells.first?.rowSpan, 2)
        XCTAssertEqual(table.rows[1].cells.first?.rowSpan, 0)
        XCTAssertEqual(table.rectangularRows[2], ["Run 0", "", "55", "2.9 10³", "7.2"])
        for row in table.rows.suffix(2) {
            XCTAssertEqual(row.cells.map(\.columnSpan), [1, 1, 1, 2])
        }
        XCTAssertEqual(table.rectangularRows[5][3], "4.2 10⁵")
        XCTAssertEqual(table.rectangularRows[6][3], "4.2×10⁵")
        XCTAssertNil(ScannedExpressionTable.recognize(in: frame, lines: grouped(), rules: [12, 40, 107]))
        XCTAssertNil(ScannedExpressionTable.recognize(in: frame, lines: grouped(offset: 6), rules: rules))
        XCTAssertNil(ScannedExpressionTable.recognize(in: frame, lines: grouped(lastLabel: "C"), rules: rules))
        XCTAssertNil(ScannedExpressionTable.recognize(in: frame, lines: grouped(stubY: 22), rules: rules))
    }
}
