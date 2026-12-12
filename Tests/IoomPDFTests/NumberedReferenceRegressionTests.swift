import Foundation
import XCTest
@testable import IoomPDF

final class NumberedReferenceRegressionTests: XCTestCase {
    private func line(_ text: String, x: CGFloat = 66, y: CGFloat = 140, height: CGFloat = 10) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: 400, height: height))!
    }

    private func bibliography(_ lines: [TextLine]) -> [PaperBibliographicEntry] {
        let blocks = lines.map { row -> PaperArticleBlock in
            let region = PaperRegion(pageIndex: 0, bounds: row.bounds)
            return PaperArticleBlock(block: PaperBlock(.paragraph, bounds: row.bounds, text: row.text),
                                     region: region, regions: [region], identifier: nil, references: nil)
        }
        let references = PaperSection(kind: .references, heading: nil, level: 2, startsArticle: nil, blocks: blocks)
        return Bibliography.parse([references], articleIndices: [0]).entries
    }

    func testBibliographicInitialDoesNotMasqueradeAsAnAppendixHeading() {
        XCTAssertNil(PaperSectionKind.fromHeading("F. Hutter. Automated Configuration of Algorithms"))
        XCTAssertNil(PaperSectionKind.fromHeading("A. Srinivasan and G. Ramakrishnan. Parameter screening"))
        XCTAssertEqual(PaperSectionKind.fromHeading("A. Supporting Evidence"), .appendix)
        XCTAssertEqual(PaperSectionKind.fromHeading("F.1. General Bounds"), .appendix)
        XCTAssertEqual(PaperSectionKind.fromHeading("Bibliographie"), .references)
        XCTAssertEqual(PaperSectionKind.fromHeading("Références bibliographiques"), .references)
    }

    func testPersonalAndInstitutionalBilingualReferenceStarts() {
        XCTAssertTrue(AuthorYearReferenceLayout.hasAuthorPrefix("方晴。2008。《詞典》"))
        XCTAssertTrue(AuthorYearReferenceLayout.hasAuthorPrefix("語言委員會。2020b。《指南》"))
        XCTAssertTrue(AuthorYearReferenceLayout.hasAuthorPrefix("Alice K. Green, Henry Brown, and Tony Wood."))
        XCTAssertFalse(AuthorYearReferenceLayout.hasAuthorPrefix("報告指出，2020 年資料增加。"))
        XCTAssertFalse(AuthorYearReferenceLayout.hasAuthorPrefix("當時。2014。這是另一段正文。"))
    }

    func testJapaneseInstitutionAuthorsAndEditorialDate() {
        let entries = bibliography([line("1) 土木学会：盛土材の試験法．"), line("2）久野悟郎：締固めと力学特性．"),
                                    line("3) 地盤工学会：試験と解説（二分冊の"), line("1），pp.45-52，2009．"),
                                    line("(2011. 9. 26 受付)")])
        XCTAssertEqual(entries.flatMap(\.occurrences).compactMap(\.label), ["1", "2", "3"])
        XCTAssertTrue(entries.last!.occurrences[0].text.text.hasSuffix("2009．"))
    }

    func testFullNamesDoNotStartASectionAndAppendixDoesNotJoinLastEntry() {
        XCTAssertTrue(Bibliography.isNumberedEntry("5 Li Song and Eva Weiss. A new estimator"))
        XCTAssertTrue(Bibliography.isNumberedEntry("6 王明, 张晓敏, 李文等. 数据分析方法"))
        XCTAssertFalse(Bibliography.isNumberedEntry("3 Evaluation of this system"))
        XCTAssertFalse(Bibliography.isNumberedEntry("4 Economic Models and Policy Decisions"))
        let entries = bibliography([line("1 Noga Weiss. Graph Colouring."),
                                    line("2 E. Hill. A new approach."),
                                    line("3 Li Song and Eva Weiss. Natural Systems."),
                                    line("Analysis Letters, 2023.", x: 80),
                                    line("A Proofs of Theorems", x: 68, y: 173, height: 14),
                                    line("We show that all hypotheses hold.")])
        XCTAssertEqual(entries.flatMap(\.occurrences).compactMap(\.label), ["1", "2", "3"])
        XCTAssertTrue(entries.last!.occurrences[0].text.text.hasSuffix("2023."))
    }

    func testConfirmedSequenceCanResumeAfterAMissingNumber() {
        let rows = ["1 A. Hill. First.", "2 B. Snow. Second.", "3 C. Sun. Third.",
                    "210 A continuation without authors.", "5 D. Ray. Fifth.", "6 E. Yu. Sixth."].map { line($0) }
        XCTAssertEqual(bibliography(rows).flatMap(\.occurrences).compactMap(\.label), ["1", "2", "3", "5", "6"])
    }

    func testRunningHeaderRequiresEvidenceBeyondASingleVolumeAndPage() {
        let rows = [line("12:21", y: 58), line("body", y: 100), line("12:22", y: 63),
                    line("53:105", y: 58), line("2019 年 第 43 卷", y: 58), line("通讯学报", x: 98, y: 58)]
        XCTAssertEqual(NumberedReferenceRows.runningHeaders(in: rows, pages: [0, 0, 1, 2, 3, 3]), [0, 2, 4, 5])
    }

    func testNumberedReferencesBelowHeadingAtFootOfPageAreKept() {
        let lines = [line("References", y: 635, height: 14), line("1 Alice Green. Some results.", y: 655),
                     line("Journal A, 2020.", x: 78, y: 666), line("2 Dominic Wolf. Further results.", y: 685)]
        let layout = PageLayout(lines: lines, size: CGSize(width: 550, height: 800))
        XCTAssertEqual(NumberedReferenceRows.numberedBottomRows(lines, layout: layout), [1, 3])
        let noHeading = Array(lines.dropFirst())
        XCTAssertTrue(NumberedReferenceRows.numberedBottomRows(noHeading, layout: layout).isEmpty)
    }
}
