import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedColumnTracksTests: XCTestCase {
    private func word(_ text: String, _ x: Int, _ y: Int, _ width: Int = 16, _ height: Int = 6) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: height))!
    }

    private func read(_ words: [TextLine]) -> PaperTable? {
        let box = words.reduce(CGRect.null) { $0.union($1.bounds) }.insetBy(dx: -2, dy: -2)
        return ScannedColumnTracks.recognize(in: box, lines: words.reversed())?.table
    }

    private func lists(rightCount: Int = 4, pages: Bool = false) -> [TextLine] {
        var words: [TextLine] = []
        for start in [10, 130] {
            words += [word("Region", start, 10, 32), word("Total", start + 62, 10, 28)]
            for i in 0..<(start == 10 ? 5 : rightCount) {
                let y = 22 + i * 12
                words += [word("East", start, y), word("R\(i)", start + 19, y),
                          word(pages ? "\(i + 7)" : "9,\(204 + i)", start + 62, y, 28)]
            }
        }
        return words
    }

    func testCompleteAndUnevenLists() throws {
        for count in [3, 4, 5] {
            let table = try XCTUnwrap(read(lists(rightCount: count)))
            XCTAssertEqual(table.columnCount, 4)
            XCTAssertEqual(table.rows.count, 6)
            XCTAssertEqual(table.rows[0].role, .header)
            XCTAssertEqual(table.rows[1].cells[0].text, "East R0")
            XCTAssertEqual(table.rows[1].cells[3].text, "9,204")
            XCTAssertEqual(table.rows.filter { $0.cells[2].bounds == nil }.count, 5 - count)
        }
    }

    func testSideBySideTextColumnsCanEndSeparately() throws {
        var words: [TextLine] = []
        for start in [10, 130] {
            words += [word("Key", start, 10), word("Name", start + 44, 10)]
            for i in 0..<(start == 10 ? 5 : 3) {
                words += [word("K\(i)", start, 22 + i * 12),
                          word("Location\(i)", start + 44, 22 + i * 12, 46)]
            }
        }
        let table = try XCTUnwrap(read(words))
        XCTAssertEqual(table.rows[3].cells[3].text, "Location2")
        XCTAssertNil(table.rows[4].cells[2].bounds)
        XCTAssertNil(read(Array(words.dropLast())))
    }

    func testRejectIncompleteGroupsIrregularRowsAndContentsPages() {
        var words = lists()
        XCTAssertNil(read(Array(words.dropLast())))
        words.removeSubrange(21...23)
        XCTAssertNil(read(words))
        words = lists()
        words[17] = word("Year", 130, 10)
        XCTAssertNil(read(words))
        XCTAssertNil(read(lists(pages: true)))
        XCTAssertNil(read(lists() + [word("...", 48, 22)]))
    }

    func testTextLookupAndProtectionForCodeAndCitations() throws {
        var words = [word("Key", 10, 10), word("Description", 86, 10, 54)]
        for i in 0..<6 {
            let y = 28 + 11 * i
            words += [word("A\(i)", 10, y), word("Northern", 48, y, 35), word("Territory", 86, y, 55)]
        }
        let table = try XCTUnwrap(read(words))
        XCTAssertEqual(table.rows.count, 7)
        XCTAssertEqual(table.rows.last?.cells.last?.text, "Northern Territory")
        for wrong in ["[8]", "\\ref{2}", "x=y", "1.1", "a+b"] {
            words[2] = word(wrong, 10, 28)
            XCTAssertNil(read(words))
        }
        words[2] = word("A0", 10, 28)
        words[1] = word("Description", 48, 10, 54)
        XCTAssertNil(read(words))
    }

    func testNumericMatrixPreservesStackedFragmentsAndRejectsEquations() throws {
        var words: [TextLine] = []
        for i in 0..<12 { words.append(word("\(i + 8)", 10 + i % 4 * 22, 10 + i / 4 * 12, 6)) }
        let table = try XCTUnwrap(read(words))
        XCTAssertEqual(table.columnCount, 4)
        XCTAssertTrue(table.rows.allSatisfy { $0.role == .data })
        words[4] = word("x+y", 10, 22, 6)
        XCTAssertNil(read(words))
        words[4] = word("o", 10, 22, 5, 3)
        words.append(word("r", 11, 25, 5, 3))
        let preserved = try XCTUnwrap(read(words))
        XCTAssertEqual(preserved.rows[1].cells.first?.text, "o r")
        words[8] = word("x", 10, 34, 5, 3)
        words.append(word("y", 11, 37, 5, 3))
        XCTAssertNil(read(words))
    }
}
