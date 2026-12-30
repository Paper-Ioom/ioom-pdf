import CoreGraphics
import XCTest
@testable import IoomPDF

final class ScannedRegionRecoveryTests: XCTestCase {
    private let page = CGRect(x: 0, y: 0, width: 440, height: 600)
    private let title = CGRect(x: 100, y: 300, width: 240, height: 10)

    private func word(_ text: String, _ x: Int, _ y: Int, _ width: Int) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 8))!
    }

    private func rule(_ y: Int) -> CGRect {
        CGRect(x: 100, y: y, width: 240, height: 1)
    }

    func testCompactMarginTableIgnoresProseInTheOtherLane() throws {
        let caption = CGRect(x: 300, y: 120, width: 95, height: 10)
        let next = CGRect(x: 10, y: 133, width: 270, height: 43)
        let content = [word("A", 304, 87, 8), word("B", 337, 87, 8), word("C", 370, 87, 8),
                       word("0.5", 305, 101, 17), word("1.4", 338, 101, 17), word("3.6", 371, 101, 17),
                       word("The normal paragraph continues here", 34, 87, 235)]
        func locate(_ lines: [TextLine]) -> CGRect? {
            ScannedRegionRecovery.above(caption: caption, current: next, page: page, lines: lines,
                                        height: 10, segments: { _ in XCTFail("unnecessary pixel scan"); return [] })
        }
        let box = try XCTUnwrap(locate(content.reversed()))
        XCTAssertTrue(content.dropLast().allSatisfy { box.contains($0.bounds) })
        XCTAssertFalse(box.intersects(content.last!.bounds))
        XCTAssertFalse(box.intersects(next))
        XCTAssertNil(locate(Array(content.dropFirst())))
        XCTAssertNil(locate(content + [word("text", 355, 101, 14)]))
    }

    func testWrappedDefinitionsRequireStableColumnsAndAnEmptyCandidateList() throws {
        let content = [word("a=(key)", 110, 229, 63), word("first definition", 220, 229, 108),
                       word("b=value", 110, 262, 62), word("second definition", 220, 262, 114),
                       word("continued", 220, 276, 58)]
        func locate(_ lines: [TextLine], current: CGRect? = nil) -> CGRect? {
            ScannedRegionRecovery.above(caption: title, current: current, page: page, lines: lines,
                                        height: 10, segments: { _ in XCTFail("unnecessary pixel scan"); return [] })
        }
        let box = try XCTUnwrap(locate(content))
        XCTAssertTrue(content.allSatisfy { box.contains($0.bounds) })
        XCTAssertNil(locate(content, current: CGRect(x: 100, y: 311, width: 240, height: 50)))
        XCTAssertNil(locate(Array(content.dropLast()) + [word("unrelated", 194, 276, 58)]))
        XCTAssertNil(locate(Array(content.dropFirst())))
    }

    func testTwoRulesRequireThreeIndependentHeaderAnchors() throws {
        let fragment = CGRect(x: 98, y: 251, width: 244, height: 42)
        let labels = [word("Month", 108, 121, 34), word("Total", 180, 121, 34), word("Count", 265, 121, 32)]
        let data = (0..<7).flatMap { i -> [TextLine] in
            let y = 148 + 20 * i
            return [word("Date", 108, y, 22), word("1.2", 180, y, 16), word("3.4", 265, y, 16)]
        }
        func locate(_ lines: [TextLine], _ rules: [CGRect]) -> CGRect? {
            ScannedRegionRecovery.above(caption: title, current: fragment, page: page, lines: lines,
                                        height: 10, segments: { _ in rules })
        }
        let box = try XCTUnwrap(locate(labels + data, [rule(137), rule(290)]))
        XCTAssertTrue((labels + data).allSatisfy { box.contains($0.bounds) })
        XCTAssertNil(locate(Array(labels.dropLast()) + data, [rule(137), rule(290)]))
        XCTAssertNil(locate(labels + data, [rule(137)]))
        XCTAssertNil(locate(labels + data, [rule(137), rule(290).offsetBy(dx: 10, dy: 0)]))
    }

    func testRegularFullRulesMayRecoverTwoColumnsButNotSeparatedTables() throws {
        let data = (0..<8).flatMap { i -> [TextLine] in
            let y = 134 + i * 19
            return [word("Term", 112, y, 32), word("Definition", 180, y, 123)]
        }
        func locate(_ rules: [CGRect]) -> CGRect? {
            ScannedRegionRecovery.above(caption: title, current: nil, page: page, lines: data,
                                        height: 10, segments: { _ in rules })
        }
        XCTAssertNotNil(locate([126, 155, 198, 245, 289].map(rule)))
        XCTAssertNil(locate([126, 155, 245, 289].map(rule)))
        XCTAssertNil(locate([126, 289].map(rule)))
    }

    func testGlossaryStopsAtTheNextParagraph() throws {
        let labels = (0..<4).flatMap { i -> [TextLine] in
            let y = 313 + 26 * i
            return [word("Term", 100, y, 27), word("Detailed", 180, y, 160), word("continuation", 180, y + 13, 80)]
        }
        let tail = word("Chapter", 100, 462, 240)
        let result = try XCTUnwrap(ScannedRegionRecovery.below(caption: title, page: page,
                                                              lines: labels + [tail], height: 8))
        XCTAssertTrue(labels.allSatisfy { result.contains($0.bounds) })
        XCTAssertFalse(result.intersects(tail.bounds))
        XCTAssertNil(ScannedRegionRecovery.below(caption: title.offsetBy(dx: 0, dy: -50),
                                                 page: page, lines: labels, height: 8))
    }

    func testCompetingRegionRequiresDoubleBordersAndDenseRows() throws {
        let header = [word("First", 104, 112, 20), word("column", 164, 112, 40),
                      word("Name", 132, 132, 20), word("Amount", 164, 132, 40)]
        let entries = (0..<9).flatMap { i -> [TextLine] in
            let y = 147 + 16 * i
            if i >= 7 { return [word("key", 105, y, 18), word("value", 224, y, 22)] }
            return [word("key", 105, y, 18), word("value", 164, y, 22),
                    word("field", 224, y, 22), word("mark", 293, y, 22)]
        }
        func find(_ rules: [Int]) -> CGRect? {
            ScannedRegionRecovery.above(caption: title, current: CGRect(x: 100, y: 326, width: 240, height: 130),
                                        page: page, lines: header + entries, height: 10,
                                        sparseOnly: true, segments: { _ in rules.map(self.rule) })
        }
        let box = try XCTUnwrap(find([106, 108, 125, 127, 144, 286, 288]))
        XCTAssertTrue((header + entries).allSatisfy { box.contains($0.bounds) })
        XCTAssertNil(find([106, 125, 144, 286, 288]))
        XCTAssertNil(find([106, 108, 125, 127, 144, 288]))
    }
}
