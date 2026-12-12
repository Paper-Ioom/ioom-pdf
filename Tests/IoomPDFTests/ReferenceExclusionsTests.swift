import CoreGraphics
import XCTest
@testable import IoomPDF

final class ReferenceExclusionsTests: XCTestCase {
    private let size = CGSize(width: 600, height: 800)
    private func item(_ text: String, page: Int, y: CGFloat, x: CGFloat = 150) -> PaperArticleBlock {
        let box = CGRect(x: x, y: y, width: 300, height: 10)
        let r = PaperRegion(pageIndex: page, bounds: box)
        return PaperArticleBlock(block: PaperBlock(.paragraph, bounds: box, text: text), region: r, regions: [r],
                                 identifier: nil, references: nil)
    }
    private func section(_ blocks: [PaperArticleBlock], references: Bool = false) -> PaperSection {
        PaperSection(kind: references ? .references : nil, heading: nil, level: nil, startsArticle: nil, blocks: blocks)
    }

    func testAffiliationAtEndRequiresContactAndNoFollowingReference() {
        let entry = item("Lee T (2024). A Study of Graphs.", page: 0, y: 300)
        let label = item("Affiliation:", page: 0, y: 340)
        let contact = item("Example University E-mail: lea@example.org", page: 0, y: 360)
        let source = section([entry, label, contact], references: true)
        let good = ReferenceExclusions(sections: [source], articleIndices: [0], pageSizes: [size], articleTitle: nil)
        XCTAssertFalse(good.contains(section: 0, block: 0))
        XCTAssertTrue(good.contains(section: 0, block: 1))
        XCTAssertTrue(good.contains(section: 0, block: 2))
        for tail in [[entry, label], [entry, label, contact, entry]] {
            let guardCase = ReferenceExclusions(sections: [section(tail, references: true)], articleIndices: [0],
                                                pageSizes: [size], articleTitle: nil)
            XCTAssertFalse(guardCase.contains(section: 0, block: 1))
        }
    }

    func testFolioNeedsTwoBodyPagesAndSupplementNeedsOwnTitleAtTopCenter() {
        let body = section([item("Journal of Statistics 3", page: 2, y: 76), item("Journal of Statistics 5", page: 4, y: 76)])
        let title = "Calibration of Modern Statistical Models"
        let refs = section([item("Journal of Statistics 7", page: 6, y: 76),
                            item("Journal of Statistics 17", page: 6, y: 76),
                            item("Supplementary Materials: " + title, page: 6, y: 35),
                            item("Supplementary Materials: Other Modern Statistical Models", page: 6, y: 35),
                            item("Supplementary Materials: " + title, page: 6, y: 340)], references: true)
        let result = ReferenceExclusions(sections: [body, refs], articleIndices: [0,0],
                                         pageSizes: Array(repeating: size, count: 7), articleTitle: title)
        XCTAssertEqual((0..<5).map { result.contains(section: 1, block: $0) }, [true,false,true,false,false])
    }
}
