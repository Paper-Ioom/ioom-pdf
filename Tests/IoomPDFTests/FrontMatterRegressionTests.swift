import CoreGraphics
import XCTest
@testable import IoomPDF

final class FrontMatterRegressionTests: XCTestCase {
    private let size = CGSize(width: 600, height: 800)

    private func line(_ text: String, y: CGFloat, x: CGFloat = 100, width: CGFloat = 400, height: CGFloat = 10) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: height))!
    }

    private func layout(_ lines: [TextLine]) -> PageLayout {
        let body = (0..<8).map { line("Several lines of ordinary body text to set the type size.", y: CGFloat(405 + $0 * 13)) }
        return PageLayout(lines: lines + body, size: size)
    }

    func testPrintedTitleAndBylineOverrideMastheadOnlyWithMatchingEvidence() {
        let page = layout([
            line("Journal of General Research", y: 50, height: 25),
            line("Open Tables", y: 180, height: 19),
            line("Miriam Finch", y: 222, height: 12),
            line("Abstract", y: 280)
        ])
        let front = page.recognizeFrontMatter(metadataTitle: "Open Tables", metadataAuthor: "Miriam Finch")?.front
        XCTAssertEqual(front?.title?.text, "Open Tables")
        XCTAssertEqual(front?.title?.regions.first?.bounds.minY, 180)
        XCTAssertEqual(front?.authors?.map(\.name), ["Miriam Finch"])
        let other = page.recognizeFrontMatter(metadataTitle: "Unprinted Title", metadataAuthor: "An Editor")?.front
        XCTAssertNotEqual(other?.title?.text, "Unprinted Title")
        XCTAssertFalse(other?.authors?.contains { $0.name == "An Editor" } == true)
    }

    func testNumericTitleSuffixRequiresMatchingNoteAndMetadata() {
        let rows = [line("New Experiments2", y: 50, height: 18),
                    line("Alan Lee and George Finch, Jr.", y: 85, height: 12)]
        let notes = [line("2 An explanation of the title.", y: 695), line("3 D. Doe, J. Research 40 (1954).", y: 720)]
        func front(_ page: PageLayout) -> PaperFrontMatter? {
            page.recognizeFrontMatter(metadataTitle: "New Experiments", metadataAuthor: rows[1].text)?.front
        }
        XCTAssertEqual(front(layout(rows))?.title?.text, "New Experiments2")
        let result = front(layout(rows + notes))
        XCTAssertEqual(result?.title?.text, "New Experiments")
        XCTAssertEqual(result?.authors?.map(\.name), ["Alan Lee", "George Finch, Jr."])
        XCTAssertNil(result?.authorNotes)
    }

    func testMultilineArchiveTitleAndSplitImprint() {
        let page = layout([
            line("REVUE DE STATISTIQUE", y: 45, height: 16),
            line("ANA MARTIN", y: 176),
            line("L’étude de la langue", y: 201),
            line("et de la société", y: 214),
            line("Revue de statistique, tome 14 (1980),", y: 240),
            line("p. 12-18", y: 253)
        ])
        let front = page.recognizeFrontMatter(metadataTitle: "L'étude de la langue et de la société",
                                               metadataAuthor: "Ana Martin")?.front
        XCTAssertEqual(front?.title?.regions.count, 2)
        XCTAssertEqual(front?.authors?.map(\.name), ["ANA MARTIN"])
    }

    func testRosterCanContinueAcrossPageBeforeAbstract() throws {
        let first = layout([line("The Structure of Social Data", y: 60, height: 18),
                            line("Ada Hill ADA@EXAMPLE.ORG", y: 100),
                            line("Ga¨el Maier GAEL@EXAMPLE.ORG", y: 114),
                            line("Leon Stone LEON@EXAMPLE.ORG", y: 128),
                            line("Uma Park UMA@EXAMPLE.ORG", y: 260)])
        let front = try XCTUnwrap(first.recognizeFrontMatter()?.front)
        XCTAssertEqual(front.authors?.map(\.name), ["Ada Hill", "Gaël Maier", "Leon Stone", "Uma Park"])
        let author = line("´Elaine Fox ELAINE@EXAMPLE.ORG", y: 90)
        let address = line("Example University", y: 104)
        let block = PaperBlock(.paragraph, bounds: author.bounds.union(address.bounds),
                               text: author.text + " " + address.text, sourceLines: [author, address])
        var page = PaperPage(index: 1, size: size, blocks: [block], usedOCR: false, ocrError: nil,
                             margins: nil, readingBands: [])
        XCTAssertEqual(front.continuingRoster(on: &page).authors?.count, 4)
        let heading = PaperBlock(.heading, bounds: line("Abstract", y: 150).bounds, text: "Abstract")
        page = PaperPage(index: 1, size: size, blocks: [block, heading], usedOCR: false, ocrError: nil,
                         margins: nil, readingBands: [])
        let extended = front.continuingRoster(on: &page)
        XCTAssertEqual(extended.authors?.last?.name, "Élaine Fox")
        XCTAssertEqual(extended.byline?.regions.last?.pageIndex, 1)
        XCTAssertEqual(page.blocks.map(\.text), ["Example University", "Abstract"])
    }

    func testAuthorNoteBeforeInstitutionAndBilingualNames() {
        let title = line("A Study of Coastal Cities", y: 60, height: 18)
        let abstract = line("Abstract", y: 240)
        let english = layout([title, line("Amy Lee * 1 Sam Allen * 1 Theo Park 2", y: 95), abstract])
        let authors = english.recognizeFrontMatter()?.front.authors
        XCTAssertEqual(authors?.map(\.name), ["Amy Lee", "Sam Allen", "Theo Park"])
        XCTAssertEqual(authors?.first?.noteMarkers, ["*"])
        XCTAssertEqual(authors?.last?.affiliationMarkers, ["2"])
        let japanese = layout([title, line("山田 花子1・青木 太郎2", y: 100), abstract])
        XCTAssertEqual(japanese.recognizeFrontMatter()?.front.authors?.map(\.name), ["山田 花子", "青木 太郎"])
        let paired = layout([title, line("張小明 Xiao-Ming Zhang*", y: 100), line("葉文欣 Wen-Hsin Yeh", y: 150), abstract])
        XCTAssertEqual(paired.recognizeFrontMatter()?.front.authors?.map(\.name), ["張小明", "葉文欣"])
    }

    func testBilingualCoverAvoidsRecommendedArticles() {
        let rows = [line("一項城市氣候分析研究", y: 115, height: 12),
                    line("林明，王 雨", y: 133),
                    line("Climate Studies in Urban Areas", y: 150),
                    line("Lin Ming and Wang Yu", y: 166),
                    line("View online: https://doi.org/10.5555/example", y: 192),
                    line("Related articles", y: 230), line("An Unrelated Report", y: 270, height: 17)]
        let front = layout(rows).recognizeFrontMatter()?.front
        XCTAssertEqual(front?.title?.text, rows.first?.text)
        XCTAssertEqual(front?.authors?.map(\.name), ["林明", "王雨"])
        XCTAssertNil(layout(Array(rows.dropFirst())).recognizeFrontMatter()?.front.authors)
    }

    func testScannedExclamationNeedsInstitutionEvidence() {
        let rows = [line("A Study of Coastal Cities", y: 60, height: 18), line("A. Lee!", y: 98)]
        XCTAssertNil(layout(rows).recognizeFrontMatter(scanned: true)?.front.authors)
        let author = layout(rows + [line("1 University of Example", y: 120)])
            .recognizeFrontMatter(scanned: true)?.front.authors?.first
        XCTAssertEqual(author?.name, "A. Lee")
        XCTAssertEqual(author?.affiliationMarkers, ["1"])
    }
}
