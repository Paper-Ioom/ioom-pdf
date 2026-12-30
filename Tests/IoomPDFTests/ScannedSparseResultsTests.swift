import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedSparseResultsTests: XCTestCase {
    private let frame = CGRect(x: 30, y: 10, width: 180, height: 104)
    private let rules: [CGFloat] = [10, 30, 42, 66, 102, 114]

    private func word(_ text: String, _ x: Int, _ y: Int) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x - 6, y: y - 3, width: 12, height: 6))!
    }

    private var records: [TextLine] {
        let xs = [45, 75, 105, 135, 165, 195]
        var baseline = TextLine(text: "Ref 1 32 512 88.0 2K", bounds: CGRect(x: 39, y: 33, width: 162, height: 6))!
        baseline.wordBoxes = xs.map { CGRect(x: $0 - 6, y: 33, width: 12, height: 6) }
        var lines = [
            word("Size", 75, 20), word("Depth", 105, 20), word("Width", 135, 20),
            word("Top", 165, 15), word("one", 165, 24), word("Cost", 195, 20),
            baseline, word("X", 45, 54), word("Y", 45, 84), word("Z", 45, 108),
            word("fixed", 94, 108), word("width", 116, 108)
        ]
        for (i, y) in [48, 60, 72, 84, 96, 108].enumerated() {
            if i < 5 { lines.append(word("\(i + 1)", xs[i % 3 + 1], y)) }
            lines += [word("87.2", 165, y), word("1K", 195, y + 1)]
        }
        return lines
    }

    func testRecoverWrappedHeadingsAndLabelsOnOrBetweenBaselines() throws {
        let input = records + [word("adjacent", 235, 48)]
        let table = try XCTUnwrap(ScannedSparseResults.recognize(in: frame, lines: input.reversed(), rules: rules))
        XCTAssertEqual(table.columnCount, 6)
        XCTAssertEqual(table.rows.map(\.role), [.header] + Array(repeating: .data, count: 7))
        XCTAssertEqual(table.rectangularRows[0], ["", "Size", "Depth", "Width", "Top one", "Cost"])
        XCTAssertEqual(table.rectangularRows[1], ["Ref", "1", "32", "512", "88.0", "2K"])
        XCTAssertEqual(table.rows.map { $0.cells[0].rowSpan }, [nil, nil, 2, 0, 3, 0, 0, nil])
        XCTAssertEqual(table.rectangularRows[2], ["X", "1", "", "", "87.2", "1K"])
        XCTAssertEqual(table.rectangularRows[3], ["", "", "2", "", "87.2", "1K"])
        XCTAssertEqual(table.rectangularRows[7], ["Z", "fixed width", "", "", "87.2", "1K"])
        XCTAssertEqual(table.rows[7].cells.map(\.columnSpan), [1, 3, 1, 1])
    }

    func testMergeThickRulesAndKeepIsolatedOcrDamageVerbatim() throws {
        let thick: [CGFloat] = [10, 11, 30, 42, 43, 66, 102, 103, 114]
        let lines = records.map { item in
            item.text == "1" ? word("l?", 75, 48) : item
        }
        let table = try XCTUnwrap(ScannedSparseResults.recognize(in: frame, lines: lines, rules: thick))
        XCTAssertEqual(table.rectangularRows[2], ["X", "l?", "", "", "87.2", "1K"])
        let damaged = lines.map { item in
            item.text == "2" ? word("?", 105, 60) : item
        }
        XCTAssertNil(ScannedSparseResults.recognize(in: frame, lines: damaged, rules: thick))
    }

    func testRejectMissingAnchorsAmbiguousLabelsAndDuplicateValues() {
        func reject(_ lines: [TextLine], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertNil(ScannedSparseResults.recognize(in: frame, lines: lines, rules: rules), file: file, line: line)
        }
        reject(records.filter { $0.wordBoxes == nil })
        reject(records.filter { $0.text != "Width" })
        reject(records.filter { $0.text != "Y" })
        reject(records + [word("extra", 45, 96)])
        reject(records + [word("42", 165, 72)])
        reject(records + [word("unexpected", 135, 48)])
        reject(records.filter { !($0.text == "1K" && $0.bounds.midY < 50) })
        XCTAssertNil(ScannedSparseResults.recognize(in: frame, lines: records, rules: [10, 30, 42, 114]))
    }
}
