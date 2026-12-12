import XCTest
@testable import IoomPDF

final class GrantRegressionTests: XCTestCase {
    private func grants(_ text: String, in section: PaperSectionKind? = nil) -> [PaperGrant] {
        let bounds = CGRect(x: 32, y: 300, width: 420, height: 20)
        let region = PaperRegion(pageIndex: 0, bounds: bounds)
        let block = PaperArticleBlock(block: PaperBlock(.paragraph, bounds: bounds, text: text),
                                      region: region, regions: [region], identifier: nil, references: nil)
        let part = PaperSection(kind: section, heading: nil, level: nil, startsArticle: nil, blocks: [block])
        return ResearchStatements.parse(sections: [part], articleIndices: [0], front: nil,
                                        sidebar: [], footnotes: [], funding: [], bibliography: []).grants
    }

    func testFinancialSupportWithAbbreviationsAndSpacedGrantPrefixes() {
        let text = "Financial support. This research has been supported by the Space Agency "
            + "(grant nos. RS 2022-00345, 28/17, and 2023-00543)."
        let found = grants(text, in: .conclusion)
        XCTAssertEqual(found.map(\.identifier), ["RS 2022-00345", "28/17", "2023-00543"])
        XCTAssertTrue(found.allSatisfy { $0.funder == "Space Agency" && $0.evidence.first?.regions.count == 1 })
    }

    func testAwardListBeforeFunderAndContractNumberAfterAcknowledgment() {
        let list = "The authors are supported in part by the III-1234567, III- 5678901, and IIS-9876543 grants "
            + "from the Example Foundation, as well as other institutional support."
        XCTAssertEqual(grants(list, in: .acknowledgements).map(\.identifier),
                       ["III-1234567", "III-5678901", "IIS-9876543"])
        XCTAssertTrue(grants(list, in: .acknowledgements).allSatisfy { $0.funder == "Example Foundation" })
        let contract = "Acknowledgments This work was partially supported by the Example Agency and monitored by Others under contract No. N66022-23-4-1234."
        XCTAssertEqual(grants(contract).map(\.identifier), ["N66022-23-4-1234"])
        XCTAssertEqual(grants(contract).map(\.funder), ["Example Agency"])
    }

    func testNumberedFundingFootnoteStopsBeforeCitationAndBiography() {
        let text = "2024-01-03 收稿. 1） 国家自然科学基金（51920001, U1700021）和省科技厅（2024B2000123）资助项目. "
            + "2） 作者简介：甲乙，研究员。引用格式：力学学报，2024，53（10）：2660-2688。"
        let awards = grants(text)
        XCTAssertEqual(awards.map(\.identifier), ["51920001", "U1700021", "2024B2000123"])
        XCTAssertEqual(awards.map(\.funder), ["国家自然科学基金", "国家自然科学基金", "省科技厅"])
        XCTAssertTrue(grants(text, in: .references).isEmpty)
        XCTAssertTrue(grants("Funding: This study received no specific grant from the Example Agency (1234567).").isEmpty)
    }

    func testEachLabeledAwardUsesItsNearestSponsor() {
        let text = "This research was partially supported by the Example Research Fund (grant #T1 123RES4501), "
            + "by the Michigan Institute, by the Example Science Foundation (grant #1815291), "
            + "by the Example Family Foundation (grant #61156), and by DARPA (grant #HR001117S0026-AIDA-FP-045)."
        let awards = grants(text)
        XCTAssertEqual(awards.map(\.identifier), ["T1 123RES4501", "1815291", "61156", "HR001117S0026-AIDA-FP-045"])
        XCTAssertEqual(awards.map(\.funder), ["Example Research Fund", "Example Science Foundation", "Example Family Foundation", "DARPA"])
    }

    func testAuthorFundingStatementsSeparateAndDeduplicateAwardCodes() {
        let text = "Funding Alex Green: Supported in part by ABC Award PRJ/2022/123456 and the Oak Center "
            + "(CSR Grant OA-24-1045). Robin Gray: Supported by the Oak Center (CSR Grant OA-24-1045)."
        let awards = grants(text)
        XCTAssertEqual(Set(awards.map(\.identifier)), ["PRJ/2022/123456", "OA-24-1045"])
        XCTAssertEqual(awards.filter { $0.identifier == "OA-24-1045" }.map(\.funder), ["Oak Center"])
    }
}
