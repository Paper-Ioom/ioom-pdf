import XCTest
@testable import IoomPDF

final class AuthorYearReferenceTests: XCTestCase {
    private func block(page: Int, lines: [(String, CGFloat, CGFloat)]) throws -> PaperArticleBlock {
        let source = try lines.map { text, x, y in
            try XCTUnwrap(TextLine(text: text, bounds: CGRect(x: x, y: y, width: 190, height: 10)))
        }
        let bounds = source.dropFirst().reduce(source[0].bounds) { $0.union($1.bounds) }
        let region = PaperRegion(pageIndex: page, bounds: bounds)
        return PaperArticleBlock(block: PaperBlock(.paragraph, bounds: bounds, text: source.map(\.text).joined(separator: " "),
                                                    sourceLines: source),
                                 region: region, regions: [region], identifier: nil, references: nil)
    }

    func testInitialsAndIndentedAuthorContinuationsInOneBlock() throws {
        let paragraph = try block(page: 0, lines: [
            ("A.B. Chen and J. Singh. A title.", 50, 300),
            ("Series, A. 2018. 10.5555/first.", 60, 313),
            ("D. Kwan, E. Jones. Second work.", 50, 327),
            ("Journal, B. 2019. 10.5555/second.", 60, 340),
            ("The regional council for scientific data.", 50, 354),
            ("An institutional report. 10.5555/third.", 60, 367),
            ("ExampleLab. Single-line report, 2020.", 50, 381)
        ])
        let section = PaperSection(kind: .references, heading: nil, level: 2, startsArticle: nil, blocks: [paragraph])
        let entries = Bibliography.parse([section], articleIndices: [0]).entries
        XCTAssertEqual(entries.map(\.doi), ["10.5555/first", "10.5555/second", "10.5555/third", nil])
        XCTAssertEqual(entries.map { $0.occurrences[0].text.regions.count }, [2, 2, 2, 1])
    }

    func testCollectiveAuthorAcrossPageWithRepeatedCitationFooter() throws {
        let footer = "Doe, (2024). The present article. 10.5555/self "
        let section = try PaperSection(kind: .references, heading: nil, level: 2, startsArticle: nil, blocks: [
            block(page: 0, lines: [("Example Collaboration, A. Chen, M.", 60, 690),
                                  ("Jones, C. Lee, et al. 2017. First work.", 60, 703)]),
            block(page: 0, lines: [(footer + "1", 20, 775)]),
            block(page: 1, lines: [("JoSS The Journal of Example Science", 18, 24)]),
            block(page: 1, lines: [("25(3), 10.5555/reference.", 60, 80),
                                   ("Smith, A. (2018). Another work.", 60, 100),
                                   ("Survey Team, T. Roe, A.", 60, 120),
                                   ("Chen, B. Li, et al. 2020. A survey.", 60, 132)]),
            block(page: 1, lines: [(footer + "2", 20, 775)])
        ])
        let header = try block(page: 0, lines: [("JaSS The Journal of Example Science", 18, 23)])
        let body = PaperSection(kind: nil, heading: nil, level: nil, startsArticle: nil, blocks: [header])
        let entries = Bibliography.parse([body, section], articleIndices: [0, 0],
                                         pageSizes: Array(repeating: CGSize(width: 600, height: 800), count: 2)).entries
        XCTAssertEqual(entries.count, 3)
        XCTAssertTrue(entries.last?.occurrences.first?.text.text.hasPrefix("Survey Team") == true)
        XCTAssertEqual(entries.first?.doi, "10.5555/reference")
        XCTAssertEqual(entries.first?.occurrences.first?.text.regions.map(\.pageIndex), [0, 0, 1])
    }
}
