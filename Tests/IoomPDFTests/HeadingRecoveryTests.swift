import CoreGraphics
import XCTest
@testable import IoomPDF

final class HeadingRecoveryTests: XCTestCase {
    private let page = CGSize(width: 600, height: 800)

    private func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: w, height: h))!
    }

    func testPanelHeadingsRecoverWordsFromGlyphGapsAndKeepListsInOrder() {
        let lines = [
            line("H O W C A N", 83, 10, 134, 26), line("WE HELP?", 80, 39, 140, 26),
            line("For readers:", 20, 76, 80, 12),
            line("Read the complete list of resources.", 42, 90, 220, 12),
            line("For others:", 20, 130, 80, 12),
            line("Learn more by following the links.", 42, 144, 220, 12),
            line("OTHER", 390, 18, 120, 26), line("RESOURCES", 370, 47, 160, 26),
            line("COASTAL", 675, 45, 150, 34), line("LANDSCAPES", 660, 77, 180, 24),
            line("PAST", 720, 115, 60, 18), line("&", 744, 136, 12, 18), line("PRESENT", 700, 157, 100, 18)
        ]
        let layout = PageLayout(lines: lines, size: CGSize(width: 900, height: 540))
        XCTAssertNil(layout.recognizeFrontMatter()?.front.byline)
        let result = layout.compose(visuals: [], firstPage: true, columnCharacters: { _ in
            "HOWCAN".enumerated().map { i, letter in
                let x = 83 + i * 20 + (i >= 3 ? 18 : 0)
                return SpatialCharacter(text: String(letter), bounds: CGRect(x: x, y: 10, width: 16, height: 26),
                                        followsSpace: true, offset: i * 2)
            }
        })
        XCTAssertEqual(result.bands.first?.columnCount, 3)
        XCTAssertEqual(result.blocks.filter { $0.kind == .heading }.compactMap(\.text),
                       ["HOW CAN WE HELP?", "For readers:", "For others:", "OTHER RESOURCES",
                        "COASTAL LANDSCAPES", "PAST & PRESENT"])
        XCTAssertEqual(result.blocks.filter { $0.kind == .paragraph }.compactMap(\.text), [lines[3].text, lines[5].text])
        let fallback = layout.compose(visuals: [], firstPage: true, columnCharacters: { _ in [] })
        XCTAssertEqual(fallback.blocks.first?.text, "H O W C A N WE HELP?")
    }

    func testEquationCitationBeforeSmallerReferencesStaysInProse() {
        let text = "We obtain Eqs. (A1), (A2), and (A3)."
        let lines = [
            line(text, 60, 655, 235, 10),
            line("1 A. Researcher, A short title, 2024.", 60, 678, 195, 8),
            line("2 B. Researcher, A second paper, 2025.", 60, 688, 199, 8)
        ]
        let result = PageLayout(lines: lines, size: page).compose(visuals: [], firstPage: false, headingFont: { row in
            HeadingFont(name: "Regular", size: row.bounds.height, bold: false)
        })
        XCTAssertTrue(result.blocks.contains { $0.kind == .paragraph && $0.text?.hasPrefix(text) == true })
    }

    func testBoldStepAndItalicContinuationDoNotPromoteOrdinaryInstructions() {
        let lines = [
            line("1. Sample collection", 78, 96, 148, 12),
            line("Additional details in Appendix B", 60, 118, 190, 12),
            line("The sample contains a range of different observations.", 60, 140, 440, 12),
            line("02 - Statistical analysis", 60, 180, 180, 12),
            line("The analysts completed their work independently.", 60, 203, 440, 12),
            line("03 - Repeat the steps for the remaining participants.", 60, 236, 401, 12)
        ]
        let result = PageLayout(lines: lines, size: page).compose(visuals: [], firstPage: false, headingFont: { row in
            let bold = [96, 118, 180].contains(Int(row.bounds.minY))
            return HeadingFont(name: row.bounds.minY == 118 ? "BoldItalic" : bold ? "Bold" : "Regular",
                               size: 12, bold: bold)
        })
        XCTAssertEqual(result.blocks.filter { $0.kind == .heading }.compactMap(\.text),
                       [lines[0].text + " " + lines[1].text, lines[3].text])
    }

    func testFrontMatterSeparatesRomanSectionsFromAuthorInitials() {
        let lines = [
            line("A study of national trends", 100, 60, 400, 22),
            line("I. Jones", 60, 110, 64, 11),
            line("I. Introduction", 60, 140, 100, 12),
            line("The results are consistent across several samples.", 60, 166, 450, 11)
        ]
        let front = PageLayout(lines: lines, size: page).recognizeFrontMatter()?.front
        XCTAssertEqual(front?.title?.text, lines[0].text)
        XCTAssertEqual(front?.byline?.text, "I. Jones")
    }

    func testOnlyShortKickerCanGiveWayToLargerHeadline() {
        let headline = line("WETLANDS", 60, 80, 480, 60)
        let first = line("WHAT WE KNOW ABOUT", 55, 36, 490, 24)
        let kicker = line("FIELD GUIDE", 235, 36, 130, 24)
        let body = (0..<5).map { line("Survey results collected in the field.", 70, 180 + CGFloat($0 * 14), 210, 12) }
        for (intro, title) in [(first, first), (kicker, headline)] {
            let layout = PageLayout(lines: [intro, headline] + body, size: page)
            XCTAssertEqual(layout.recognizeFrontMatter()?.front.title?.text, title.text)
        }
    }

    func testLargeChapterMarkerMustBePairedWithDisplayText() {
        let title = line("A Short History", 170, 176, 260, 24)
        let body = line("This is an example of a long body text line.", 64, 240, 470, 12)
        let marker = line("3", 292, 134, 16, 34)
        let layout = PageLayout(lines: [marker, title, body], size: page)
        XCTAssertEqual(layout.blocks(visuals: [], firstPage: true).filter { $0.kind == .heading }.compactMap(\.text),
                       ["3", title.text])
        let plain = PageLayout(lines: [marker, body], size: page)
        XCTAssertFalse(plain.blocks(visuals: [], firstPage: true).contains { $0.kind == .heading })
    }

    func testChartTitleRequiresAnAlignedCountAndNoExtraRows() {
        let label = line("Participants", 100, 200, 60, 9)
        let detail = line("45 responses", 100, 215, 52, 7)
        let result = ScanOCR.chartTitle([label, detail])
        XCTAssertEqual(result?.text, "Participants 45 responses")
        XCTAssertEqual(result?.bounds, label.bounds.union(detail.bounds))
        XCTAssertNil(ScanOCR.chartTitle([label, line("Age group", 100, 215, 44, 8)]))
        XCTAssertNil(ScanOCR.chartTitle([label, line("45 responses", 185, 215, 54, 7)]))
        XCTAssertNil(ScanOCR.chartTitle([label, detail, line("Legend", 100, 230, 54, 7)]))
    }
}
