import CoreGraphics
import XCTest
@testable import IoomPDF

final class VenueRegressionTests: XCTestCase {
    private func paragraph(_ text: String, page: Int = 0, x: CGFloat = 60, y: CGFloat) -> PaperArticleBlock {
        let bounds = CGRect(x: x, y: y, width: 240, height: 10)
        let region = PaperRegion(pageIndex: page, bounds: bounds)
        return PaperArticleBlock(block: PaperBlock(.paragraph, bounds: bounds, text: text), region: region,
                                 regions: [region], identifier: nil, references: nil)
    }

    private func facts(_ content: [PaperArticleBlock], references: [PaperArticleBlock] = [],
                       front: PaperFrontMatter? = nil) -> [PaperPublicationFact] {
        let sections = [PaperSection(kind: nil, heading: nil, level: nil, startsArticle: nil, blocks: content),
                        PaperSection(kind: .references, heading: nil, level: 1, startsArticle: nil, blocks: references)]
        return PublicationInformation.parse(front: front, metadata: nil, sidebar: [], margins: [],
                                            sections: sections, articleIndices: [0, 0],
                                            firstPageSize: CGSize(width: 600, height: 800))
    }

    func testProceedingsKeepVolumeAndEvidenceOutsideMeetingName() {
        let name = "Proceedings of the 23 rd International Conference on Data Science"
        for separator in [".", ","] {
            let imprint = name + ", Toronto, Canada" + separator + " PMLR 150, 2023."
            let result = facts([paragraph(imprint, y: 24)])
            let meeting = result.filter { $0.kind == .conference }
            XCTAssertEqual(meeting.map(\.value), ["Proceedings of the 23rd International Conference on Data Science"])
            XCTAssertEqual(meeting.first?.evidence.first?.text, imprint)
            XCTAssertEqual(result.first { $0.kind == .volume }?.value, "150")
            XCTAssertEqual(result.first { $0.kind == .year }?.value, "2023")
        }
    }

    func testJournalLineAmongCoverBadgesNeedsASecondMasthead() throws {
        let name = "Journal of Mathematical Models"
        let badge = try XCTUnwrap(TextLine(text: "Indexed journal", bounds: CGRect(x: 75, y: 50, width: 120, height: 10)))
        let line = try XCTUnwrap(TextLine(text: name, bounds: CGRect(x: 75, y: 80, width: 240, height: 10)))
        let region = PaperRegion(pageIndex: 0, bounds: badge.bounds.union(line.bounds))
        let block = PaperBlock(.paragraph, bounds: region.bounds, text: badge.text + " " + name, sourceLines: [badge, line])
        let masthead = PaperArticleBlock(block: block, region: region, regions: [region], identifier: nil, references: nil)
        let cover = [masthead, paragraph("View online: https://doi.org/10.5555/x", y: 220),
                     paragraph("Related articles", y: 260)]
        XCTAssertTrue(facts(cover).filter { $0.kind == .journal }.isEmpty)
        let imprint = paragraph("2023 " + name + " 12(3)", page: 1, y: 60)
        let venue = facts(cover + [imprint]).filter { $0.kind == .journal }
        XCTAssertEqual(venue.map(\.value), [name])
        XCTAssertEqual(venue.first?.evidence.first?.regions.map(\.pageIndex), [0, 1])
    }

    func testSplitProceedingsUsesAdjacentHeaderAndRecordsBothRegions() {
        let start = paragraph("Proceedings of the Annual Meeting of the Society for", y: 24)
        let end = paragraph("Computational Research (SCR), Paris, July 2024, pp. 1-12.", y: 36)
        let venue = facts([start, end]).filter { $0.kind == .conference }
        XCTAssertEqual(venue.map(\.value), ["Proceedings of the Annual Meeting of the Society for Computational Research (SCR)"])
        XCTAssertEqual(venue.first?.evidence.first?.regions, [start.region, end.region])
        let otherColumn = paragraph("Journal of Unrelated Studies", x: 345, y: 36)
        XCTAssertTrue(facts([start, otherColumn]).filter { $0.kind == .conference }.isEmpty)
    }

    func testOnlyCoverAndMastheadCanIntroduceSecondPageJournal() {
        let cover = paragraph("View online: https://doi.org/10.5555/example", y: 220)
        let masthead = paragraph("第 12 卷 第 3 期 交 叉 科 学 学 报 Vol. 12, No. 3", page: 1, y: 44)
        let foreign = paragraph("Author (2024). Other work. Journal of Foreign Examples, 2(1), 42, doi:10.5555/other", y: 760)
        XCTAssertEqual(facts([cover, masthead], references: [foreign]).filter { $0.kind == .journal }.map(\.value),
                       ["交叉科学学报"])
        XCTAssertTrue(facts([masthead], references: [foreign]).filter { $0.kind == .journal }.isEmpty)
    }

    func testOwnCitationInReferencesFooterRequiresAnArticleMatch() {
        let front = PaperFrontMatter(title: PaperText(text: "A Study of Spatial Methods", regions: []),
                                     doi: nil, byline: nil, authors: nil, affiliations: nil, authorNotes: nil,
                                     correspondence: nil, publication: nil, abstract: nil, keywords: nil, abstractHeading: nil)
        let own = paragraph("Lee (2024). A Study of Spatial Methods. Journal of Computation, 4(1), 82, doi:10.5555/own", y: 740)
        let foreign = paragraph("Lee (2024). A Different Paper. Journal of Other Studies, 4(1), 89, doi:10.5555/foreign", y: 760)
        let venue = facts([], references: [own, foreign], front: front).filter { $0.kind == .journal }
        XCTAssertEqual(venue.map(\.value), ["Journal of Computation"])
        XCTAssertEqual(venue.first?.evidence.first?.regions, [own.region])
    }

    func testCoverDOIRequiresRepeatedTitleAndUniqueOwnedLinkBeforeRecommendations() {
        let title = "物理增强的流场深度学习建模与模拟方法"
        let byline = paragraph(title + "金晓威，赖马树金，李 惠 PHYSICS-ENHANCED DEEP LEARNING", y: 154)
        let online = paragraph("在线阅读 View online: https://doi.org/10.6052/0459-1879-21-373", y: 227)
        let recommendations = paragraph("您可能感兴趣的其他文章 Articles you may be interested in", y: 272)
        let foreign = paragraph("View online: https://doi.org/10.5555/foreign", y: 330)
        let article = paragraph(title + "1)", page: 1, y: 139)
        let own = [byline, online, recommendations, foreign, article]
        let doi = facts(own).filter { $0.kind == .doi }
        XCTAssertEqual(doi.map(\.value), ["10.6052/0459-1879-21-373"])
        XCTAssertEqual(doi.first?.evidence.first?.regions, online.regions + byline.regions + article.regions)
        let cover = PaperSection(kind: nil, heading: nil, level: nil, startsArticle: nil,
                                 blocks: [byline, online, recommendations, foreign])
        let repeated = PaperText(text: title + "1)", regions: article.regions)
        let pageTwo = PaperSection(kind: nil, heading: repeated, level: 1, startsArticle: nil, blocks: nil)
        let lifted = PublicationInformation.parse(front: nil, metadata: nil, sidebar: [], margins: [],
                                                  sections: [cover, pageTwo], articleIndices: [0, 0],
                                                  firstPageSize: CGSize(width: 600, height: 800))
        XCTAssertEqual(lifted.filter { $0.kind == .doi }.map(\.value), doi.map(\.value))
        for uncertain in [
            [byline, online, recommendations, foreign],
            [byline, recommendations, foreign, article],
            [byline, online, foreign, article],
            [paragraph("另一篇完全不同的中文论文标题", y: 154), online, recommendations, article],
            [byline, online, paragraph("View online: https://doi.org/10.5555/conflict", y: 251), recommendations, article],
            [paragraph("DOI: 10.5555/conflict", y: 14), byline, online, recommendations, article],
            [byline, paragraph("View online: https://doi.org/10.5555/link?via=other", y: 227), recommendations, article],
            [byline, paragraph("View online: https://doi.org/10.5555/link supplementary files", y: 227), recommendations, article]
        ] {
            XCTAssertTrue(facts(uncertain).filter { $0.kind == .doi }.isEmpty)
        }
    }

    func testJournalImprintsRequireHeaderGeometry() {
        let journal = "Journal of Applied Examples 24 (2024) 1–20"
        XCTAssertEqual(facts([paragraph(journal, y: 20)]).first { $0.kind == .journal }?.value, "Journal of Applied Examples")
        XCTAssertTrue(facts([paragraph(journal, y: 460)]).filter { $0.kind == .journal }.isEmpty)
        let name = paragraph("Journal of Academic Research", y: 20)
        let volume = paragraph("Vol. 12, No. 4, January 1952", x: 310, y: 20)
        XCTAssertEqual(facts([name, volume]).first { $0.kind == .journal }?.evidence.first?.regions, [name.region, volume.region])
        XCTAssertTrue(facts([name]).filter { $0.kind == .journal }.isEmpty)
    }
}
