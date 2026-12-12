import CoreGraphics
import XCTest
@testable import IoomPDF

final class ColumnLayoutTests: XCTestCase {
    private let slide = CGSize(width: 900, height: 540)

    private func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: height))!
    }

    func testFusedLabelsAndLargerIntroductionsStayInTheirColumns() throws {
        let lines = [
            line("Scope Method Impact", 50, 180, 610, 14),
            line("First statement Second statement", 50, 210, 412, 19),
            line("continues here", 320, 233, 125, 19),
            line("Third statement carries", 590, 210, 200, 19),
            line("over to this line", 590, 233, 132, 19),
            line("• One item that wraps across two lines", 590, 270, 220, 12),
            line("of the final column.", 600, 285, 120, 12),
            line("• Another item", 590, 300, 110, 12),
            line("A spanning line belongs after all three columns.", 50, 326, 780, 12)
        ]
        let layout = PageLayout(lines: lines, size: slide)
        var probes = 0
        let result = layout.compose(visuals: [], firstPage: false, columnCharacters: { region in
            probes += 1
            let pieces: [TextLine]
            if region.minY < 180 {
                pieces = [self.line("Scope", 50, 180, 50, 14), self.line("Method", 320, 180, 65, 14),
                          self.line("Impact", 590, 180, 70, 14)]
            } else if region.minY < 210 {
                pieces = [self.line("First statement", 50, 210, 130, 19),
                          self.line("Second statement", 320, 210, 142, 19)]
            } else {
                return []
            }
            return pieces.enumerated().map {
                SpatialCharacter(text: $1.text, bounds: $1.bounds, followsSpace: true, offset: $0)
            }
        })
        let band = try XCTUnwrap(result.bands.first { $0.columnCount == 3 })
        XCTAssertEqual(band.gutters?.count, 2)
        XCTAssertEqual(band.gutter, band.gutters?.first)
        XCTAssertLessThanOrEqual(probes, 3)
        XCTAssertEqual(result.blocks.filter { $0.kind == .heading }.compactMap(\.text), ["Scope", "Method", "Impact"])
        XCTAssertEqual(result.blocks.compactMap(\.text), [
            "Scope", "First statement", "Method", "Second statement continues here",
            "Impact", "Third statement carries over to this line",
            "• One item that wraps across two lines of the final column.", "• Another item", lines.last!.text
        ])
        let rejected = layout.compose(visuals: [], firstPage: false, columnCharacters: { _ in
            [SpatialCharacter(text: "Unrelated", bounds: lines[0].bounds, followsSpace: false, offset: 0)]
        })
        XCTAssertFalse(rejected.bands.contains { $0.columnCount > 2 })
        XCTAssertTrue(rejected.blocks.contains { $0.text?.contains(lines[0].text) == true })
    }

    func testWrappedColumnTitlesAreNotAuthorsAndRetainAppendixDepth() {
        let title = line("Results for the three experiments", 130, 40, 640, 26)
        let lines = [
            line("B.3 Validation", 50, 100, 154, 15), line("Model", 320, 100, 110, 15),
            line("Other Methods", 590, 100, 129, 15), line("Study Results", 50, 118, 135, 15),
            line("Evaluation Criteria", 320, 118, 152, 15), line("The final study compares methods.", 590, 118, 210, 12),
            line("The first study evaluates the model.", 50, 136, 205, 12),
            line("The second study examines errors.", 320, 136, 215, 12)
        ]
        let front = PageLayout(lines: [title] + lines, size: slide).recognizeFrontMatter()?.front
        XCTAssertEqual(front?.title?.text, title.text)
        XCTAssertNil(front?.byline)
        let result = PageLayout(lines: lines, size: slide).compose(visuals: [], firstPage: false)
        let headings = result.blocks.filter { $0.kind == .heading }
        XCTAssertEqual(headings.compactMap(\.text), ["B.3 Validation Study Results", "Model Evaluation Criteria", "Other Methods"])
        XCTAssertEqual(headings.compactMap(\.headingLevel), [3, 2, 2])
        XCTAssertEqual(result.blocks.map(\.kind), [.heading, .paragraph, .heading, .paragraph, .heading, .paragraph])
    }

    func testFourProseColumnsEndAtASpanningFigure() {
        var lines: [TextLine] = []
        for (index, name) in ["First", "Second", "Third", "Fourth"].enumerated() {
            for row in 0..<4 {
                lines.append(line("\(name) column has a line of ordinary prose.", 40 + 210 * CGFloat(index),
                                  80 + 13 * CGFloat(row), 176, 10))
            }
        }
        let figure = PaperBlock(.figure, bounds: CGRect(x: 40, y: 135, width: 820, height: 70), text: "Figure")
        lines.append(line("A full width sentence beneath the spanning figure.", 40, 220, 800, 10))
        let result = PageLayout(lines: lines, size: slide).compose(visuals: [figure], firstPage: false)
        XCTAssertEqual(result.bands.first?.columnCount, 4)
        XCTAssertEqual(result.blocks.compactMap { $0.text?.split(separator: " ").first.map(String.init) },
                       ["First", "Second", "Third", "Fourth", "Figure", "A"])
    }

    func testAlignedTextCellsAreNotReorderedAsColumns() {
        var lines: [TextLine] = []
        for (index, label) in ["Stage", "Action", "Outcome"].enumerated() {
            let x = 50 + CGFloat(index) * 270
            lines.append(line(label, x, 80, 150, 16))
            for row in 0..<10 {
                lines.append(line("Value", x, 108 + 15 * CGFloat(row), 90, 11))
            }
        }
        let result = PageLayout(lines: lines, size: slide).compose(visuals: [], firstPage: false)
        XCTAssertFalse(result.bands.contains { $0.columnCount > 2 })
        XCTAssertTrue(result.blocks.allSatisfy { $0.kind == .paragraph })
    }

    func testSmallRaisedMarkerStaysWithItsColumnLabel() {
        let lines = [
            line("2", 702, 120, 6, 10), line("Gain Cost Quality", 50, 121, 650, 25),
            line("Return", 50, 151, 90, 15), line("Duration", 320, 151, 120, 15),
            line("Precision", 590, 151, 130, 15),
            line("Return on investment", 50, 181, 150, 11), line("Processing time", 320, 181, 105, 11),
            line("Agreement between reviewers", 590, 181, 165, 11)
        ]
        let pieces = [line("Gain", 50, 121, 65, 25), line("Cost", 320, 121, 68, 25),
                      line("Quality", 590, 121, 110, 25), lines[0]]
        let result = PageLayout(lines: lines, size: slide).compose(visuals: [], firstPage: false, columnCharacters: { rect in
            pieces.enumerated().compactMap { i, piece in
                guard rect.contains(piece.bounds.center) else { return nil }
                return SpatialCharacter(text: piece.text, bounds: piece.bounds, followsSpace: true, offset: i * 10)
            }
        })
        XCTAssertEqual(result.blocks.compactMap(\.text), [
            "Gain", "Return", "Return on investment", "Cost", "Duration", "Processing time",
            "Quality 2", "Precision", "Agreement between reviewers"
        ])
    }

    func testTwoChartTitlesWrapAboveTheirOwnNumericLabels() {
        var lines = [
            line("Weekly performance across regions", 40, 110, 305, 15),
            line("Daily performance across regions", 470, 110, 285, 15),
            line("by week", 40, 133, 65, 15),
            line("by day", 470, 133, 55, 15)
        ]
        for row in 0..<6 {
            let y = 170 + CGFloat(row) * 16
            lines.append(line(String(100 + row), 55, y, 20, 8))
            lines.append(line(String(200 + row), 485, y, 20, 8))
        }
        let result = PageLayout(lines: lines, size: slide).compose(visuals: [], firstPage: false)
        XCTAssertEqual(result.bands.first?.columnCount, 2)
        XCTAssertNil(result.bands.first?.gutters)
        XCTAssertEqual(result.blocks.filter { $0.kind == .heading }.compactMap(\.text),
                       ["Weekly performance across regions by week", "Daily performance across regions by day"])
        XCTAssertEqual(result.blocks.filter { $0.kind == .paragraph }.compactMap(\.text).joined(separator: " "),
                       "100 101 102 103 104 105 200 201 202 203 204 205")
    }
}
