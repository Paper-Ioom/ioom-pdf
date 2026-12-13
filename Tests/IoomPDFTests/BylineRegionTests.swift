import CoreGraphics
import XCTest
@testable import IoomPDF

final class BylineRegionTests: XCTestCase {
    private let size = CGSize(width: 600, height: 800)

    private func row(_ text: String, _ y: CGFloat, x: CGFloat = 90, width: CGFloat = 420,
                     height: CGFloat = 10) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: height))!
    }

    private func page(_ index: Int, _ lines: [TextLine]) -> PaperPage {
        PaperPage(index: index, size: size, blocks: lines.map {
            PaperBlock(.paragraph, bounds: $0.bounds, text: $0.text)
        }, usedOCR: false, ocrError: nil, margins: nil, readingBands: [])
    }

    func testDecimalMeasurementsAreNotAffiliationMarkers() {
        let rows = (1...4).map { index in
            row("Trial v\(index) Average (0.5, 0.5) 74.00 71.16 88.01 66.14", CGFloat(index * 14 + 90))
        }
        let layout = PageLayout(lines: rows, size: size)
        XCTAssertNil(layout.recognizeFrontMatter()?.front.byline)
    }

    func testChapterLabelStaysBeforeDisplayHeading() {
        let rows = [row("Chapter 12", 160, width: 80, height: 20),
                    row("Statistical estimation", 202, width: 288, height: 24),
                    row("This chapter gives an overview of estimation theory.", 255),
                    row("A sample is drawn to estimate the population mean.", 269),
                    row("The standard error depends on the sample size.", 283)]
        let layout = PageLayout(lines: rows, size: size)
        XCTAssertNil(layout.recognizeFrontMatter()?.front.title)
    }

    func testRepeatedAffiliationsIdentifyAuthorsWithoutTitleOrEmails() throws {
        let rows = [row("Ava Smith", 50), row("Northern University", 66),
                    row("Ren Jones", 90), row("Eastern University", 106)]
        let layout = PageLayout(lines: rows, size: size)
        let extraction = try XCTUnwrap(layout.recognizeFrontMatter())
        XCTAssertNil(extraction.front.title)
        var pages = [page(0, []), page(1, [row("Kay White", 50), row("Central University", 66),
                                           row("Ann Zhang", 90), row("Southern University", 106)]),
                     page(2, [row("Abstract", 65), row("Unrelated Author", 75)])]
        let front = extraction.resolvingRoster(in: &pages)
        XCTAssertEqual(front.authors?.map(\.name), ["Ava Smith", "Ren Jones", "Kay White", "Ann Zhang"])
        XCTAssertEqual(pages[1].blocks.map(\.text), ["Central University", "Southern University"])
        XCTAssertEqual(pages[2].blocks.count, 2)
    }

    func testNoHeadingNeededWhenRosterRepeatsAndLaterPageContainsAbstract() throws {
        let lines = [row("A small-type heading", 64), row("Ana Lee ana@example.org", 94),
                     row("Tim Ray tim@example.org", 116), row("Joe Hill joe@example.org", 138)]
        let extraction = try XCTUnwrap(PageLayout(lines: lines, size: size).recognizeFrontMatter())
        XCTAssertEqual(extraction.front.title?.text, lines[0].text)
        var pages = [page(0, []), page(1, [row("Kim Hall kim@example.org", 60, width: 305),
                                           row("Eve Lane eve@example.org", 88),
                                           row("Science Labs", 102), row("General University", 116)]),
                     page(2, [row("Mo Lee mo@example.org", 80), row("Abstract", 120),
                              row("Not Here hidden@example.org", 144)])]
        let result = extraction.resolvingRoster(in: &pages)
        XCTAssertEqual(result.authors?.map(\.name), ["Ana Lee", "Tim Ray", "Joe Hill", "Kim Hall", "Eve Lane", "Mo Lee"])
        XCTAssertEqual(result.byline?.regions.map(\.pageIndex), [0, 0, 0, 1, 1, 2])
        XCTAssertEqual(pages[1].blocks.map(\.text), ["Science Labs", "General University"])
        XCTAssertEqual(pages[2].blocks.map(\.text), ["Abstract", "Not Here hidden@example.org"])
    }

    func testRosterStopsBeforeBodyOrBibliography() throws {
        let lines = [row("An Example Report", 40, height: 18), row("Ana Lee ana@example.org", 80),
                     row("Tim Ray tim@example.org", 94), row("Joe Hill joe@example.org", 108)]
        let front = try XCTUnwrap(PageLayout(lines: lines, size: size).recognizeFrontMatter()?.front)
        for first in ["References", "1. Introduction", "Our approach is described below."] {
            var next = page(1, [row(first, 60), row("Kim Hall kim@example.org", 80), row("Eve Lane eve@example.org", 94)])
            XCTAssertEqual(front.continuingRoster(on: &next).authors?.count, 3)
            XCTAssertEqual(next.blocks.count, 3)
        }
    }

    func testNumberedNamesSpanLineBreaksAndDoNotRequireEmail() throws {
        let layout = PageLayout(lines: [
            row("A large collaboration", 50, height: 16),
            row("Ana Lee * 1 Robin Miles * 2 Mia Su1, Luca Del-", 90),
            row("la Rosa2, Zoe Park3", 103),
            row("1University of Examples", 134)
        ], size: size)
        let front = try XCTUnwrap(layout.recognizeFrontMatter()?.front)
        XCTAssertEqual(front.authors?.map(\.name), ["Ana Lee", "Robin Miles", "Mia Su", "Luca Della Rosa", "Zoe Park"])
        XCTAssertEqual(front.authors?.first?.noteMarkers, ["*"])
        var next = page(1, [row("Sam Hu2, Meg Young1", 55)])
        XCTAssertEqual(front.continuingRoster(on: &next).authors?.suffix(2).map(\.name), ["Sam Hu", "Meg Young"])
    }

    func testTwoColumnNamesUseSpacingAndEitherSharedContactOrAffiliation() throws {
        let header = row("A Paper on River Networks", 60, height: 16)
        let byline = row("Ana Lee Rui Hu", 110)
        let layout = PageLayout(lines: [header, byline, row("Marine Research", 130),
                                        row("{alee,rhu}@example.org", 145), row("Abstract", 175)], size: size)
        let characters: (CGRect) -> [SpatialCharacter] = { _ in
            let words = [("Ana", 100), ("Lee", 123), ("Rui", 180), ("Hu", 203)]
            return words.enumerated().map { i, word in
                SpatialCharacter(text: word.0, bounds: CGRect(x: word.1, y: 110, width: 20, height: 10),
                                 followsSpace: true, offset: i)
            }
        }
        let noMail = PageLayout(lines: [byline, row("Northern University", 130)], size: size)
        for input in [layout, noMail] {
            let extraction = input.recognizeFrontMatter(characters: characters)
            XCTAssertEqual(extraction?.front.authors?.map(\.name), ["Ana Lee", "Rui Hu"])
        }
    }

    func testContributionHeadingsAreNotNamesAndRepeatedPeopleKeepRoles() throws {
        let rows = [row("An Open Project", 50, height: 18), row("River Consortium", 82),
                    row("Major Contributors", 98, height: 12),
                    row("Ana Lee, Joe Park, Kim Sun, Mary Kay,", 118),
                    row("Max Hill, Ava Wu, Bob White", 132)]
        let extraction = try XCTUnwrap(PageLayout(lines: rows, size: size).recognizeFrontMatter())
        var pages = [page(0, []), page(1, [row("Broader Impacts", 56, height: 12),
                                           row("Ana Lee, John Low, Jie Shu, Ana Liu,", 74),
                                           row("Max Hill, Lily Yu, Ted Wu", 86), row("Abstract", 110)])]
        let front = extraction.resolvingRoster(in: &pages)
        XCTAssertEqual(front.authors?.count, 13)
        XCTAssertEqual(front.authors?.first?.name, "River Consortium")
        XCTAssertEqual(front.authors?[1].contributionGroups, ["Major Contributors", "Broader Impacts"])
        XCTAssertEqual(front.authors?.last?.name, "Ted Wu")
        XCTAssertEqual(pages[1].blocks.map(\.text), ["Abstract"])
    }

    func testUnlabelledBodyIsNotPartOfAContributionGroup() throws {
        let rows = [row("River Consortium", 82), row("Contributors", 98, height: 12),
                    row("Ana Lee, Joe Park, Kim Sun, Mary Kay,", 118),
                    row("Max Hill, Ava Wu, Bob White", 132),
                    row("In this paper, we study rivers.", 150)]
        let extraction = try XCTUnwrap(PageLayout(lines: rows, size: size).recognizeFrontMatter())
        var pages = [page(0, [])]
        let front = extraction.resolvingRoster(in: &pages)
        XCTAssertEqual(front.authors?.last?.name, "Bob White")
        XCTAssertFalse(extraction.boxes.contains(rows[4].bounds))
    }

    func testBrokenLocalPartDoesNotInventAnAddress() {
        let author = Byline.emailAuthor(row("Susan Hall1,2 sue hall@example.org", 90))
        XCTAssertEqual(author?.name, "Susan Hall")
        XCTAssertNil(author?.email)
        XCTAssertNil(Byline.emailAuthor(row("School of Science info@example.org", 95)))
    }

    func testOverprintRecoveryKeepsLegitimateRepeatedCharacters() {
        let text = "李李婷婷婷婷"
        var rows = [row(text, 55)]
        let glyphs = text.enumerated().map { i, c in
            SpatialCharacter(text: String(c), bounds: CGRect(x: 90 + i * 5, y: 55, width: 5, height: 10),
                             followsSpace: false, offset: i)
        }
        Byline.repairBylineGlyphs(&rows, size: size, characters: { _ in glyphs })
        XCTAssertEqual(rows.first?.text, "李婷婷")
        Byline.repairBylineGlyphs(&rows, size: size, characters: { _ in [] })
        XCTAssertEqual(rows.first?.text, "李婷婷")
    }
}
