import Foundation
import XCTest
@testable import IoomPDF

final class ReferenceGraphTests: XCTestCase {
    private let rect = CGRect(x: 30, y: 100, width: 240, height: 11)

    private func item(_ text: String, _ kind: PaperBlock.Kind = .paragraph,
                      id: String? = nil, tags: [String] = [], y: CGFloat = 100) -> PaperArticleBlock {
        let bounds = rect.offsetBy(dx: 0, dy: y - rect.minY)
        let region = PaperRegion(pageIndex: 0, bounds: bounds)
        let lines = TextLine(text: text, bounds: bounds).map { [$0] }
        let numbers = tags.map { PaperEquationNumber(value: $0, bounds: bounds) }
        let block = PaperBlock(kind, bounds: bounds, text: text, equationNumbers: numbers, sourceLines: lines)
        return PaperArticleBlock(block: block, region: region, regions: [region], identifier: id, references: nil)
    }

    private func section(_ blocks: [PaperArticleBlock], starts: Bool = false,
                         refs: Bool = false) -> PaperSection {
        PaperSection(kind: refs ? .references : nil, heading: nil, level: nil, startsArticle: starts, blocks: blocks)
    }

    func testNumberedRowsRangesAndUTF16RoundTrip() throws {
        let text = "🧭 Eqs. (1)–(3), see (2). 式（3）与图1，表2及算法1。"
        var sections = [section([item(text), item("", .equation, tags: ["1", "2", "3"]),
                                 item("图1", .figure, id: "figure-1"), item("表2", .table, id: "table-2"),
                                 item("算法1", .algorithm, id: "algorithm-1")])]
        let graph = try XCTUnwrap(PaperReferenceGraph.resolve(&sections, information: nil))
        let data = try JSONEncoder().encode(graph)
        let saved = try JSONDecoder().decode(PaperReferenceGraph.self, from: data)
        let links = saved.references(fromSection: 0, block: 0)
        XCTAssertEqual(links.map { (text as NSString).substring(with: $0.range) },
                       ["Eqs. (1)–(3)", "(2)", "式（3）", "图1", "表2", "算法1"])
        XCTAssertEqual(links.first?.targets, ["equation-1", "equation-2", "equation-3"])
        XCTAssertEqual(saved.references(to: "equation-2").map(\.range), links.prefix(2).map(\.range))
        XCTAssertEqual(saved.targets.first { $0.id == "equation-3" }?.equationIndex, 2)
        XCTAssertEqual(saved.targets.first { $0.id == "algorithm-1" }?.backlinks, [5])
        XCTAssertTrue(saved.references(to: "missing").isEmpty)
        XCTAssertEqual(sections[0].blocks?[0].references?.first?.target, "equation-1")
        XCTAssertEqual(sections[0].blocks?[1].identifier, "equation-1")
    }

    func testAppendixEquationMentionsRespectPrintedPrefixes() throws {
        let text = "Eq. A.1, see (B1). Eqs. (B2a), (B2b), and (B2c). Eq. (A1) is missing."
        var sections = [section([item(text), item("", .equation, tags: ["A.1", "B1"]),
                                 item("", .equation, tags: ["B2a", "B2b", "B2c"])])]
        let graph = try XCTUnwrap(PaperReferenceGraph.resolve(&sections, information: nil))
        let links = graph.references(fromSection: 0, block: 0)
        XCTAssertEqual(links.map { (text as NSString).substring(with: $0.range) },
                       ["Eq. A.1", "(B1)", "Eqs. (B2a), (B2b), and (B2c)"])
        XCTAssertEqual(links.map(\.targets), [["equation-a.1"], ["equation-b1"],
                                             ["equation-b2a", "equation-b2b", "equation-b2c"]])
    }

    func testArticleIsolationAmbiguityAndAbsentLabels() throws {
        let figure = item("Figure 1", .figure, id: "figure-1")
        var sections = [
            section([item("Figure 1 and Figure 2. Eq. (1)."), figure, figure, item("", .equation, tags: ["1"])]),
            section([item("Figure 1. Eq. (1)."), figure, item("", .equation, tags: ["1"])], starts: true),
            section([item("Eq. (1) in Figure 1")], refs: true)
        ]
        let graph = try XCTUnwrap(PaperReferenceGraph.resolve(&sections, information: nil))
        XCTAssertNil(sections[0].blocks?[1].identifier)
        XCTAssertEqual(graph.mentions.flatMap(\.targets), ["equation-1", "article-2-figure-1", "article-2-equation-1"])
        XCTAssertEqual(sections[1].blocks?[1].identifier, "article-2-figure-1")
    }

    func testConservativeRangesAndBareParentheses() throws {
        let text = "A(1) and (2) or (2020). Eq. (1)–(4). See (2). Eq. (1)–(999)."
        var sections = [section([item(text), item("", .equation, tags: ["1", "2", "4"])])]
        let graph = try XCTUnwrap(PaperReferenceGraph.resolve(&sections, information: nil))
        XCTAssertEqual(graph.mentions.flatMap(\.targets), ["equation-2"])
    }

    func testGroupedCitationsNamesAndAmbiguousAuthors() throws {
        let text = "🧭 (Lee et al., 2020; Bai and Hu, 2021). Lee et al. (2020). Smith (2017)."
        var sections = [
            section([item(text)]),
            section([item("Lee, T. (2020). Training networks.", y: 200),
                     item("Bai, A. and Hu, T. (2021). A new optimizer.", y: 220),
                     item("Smith, A. (2017). First book.", y: 240),
                     item("Smith, B. (2017). Second book.", y: 260)], refs: true)
        ]
        let info = PaperInformation(front: nil, metadata: nil, sections: sections, sidebar: [], footnotes: [],
                                    margins: [], funding: [], pageSizes: [CGSize(width: 600, height: 800)])
        let graph = try XCTUnwrap(PaperReferenceGraph.resolve(&sections, information: info))
        XCTAssertEqual(graph.mentions.map { (text as NSString).substring(with: $0.range) },
                       ["Lee et al., 2020", "Bai and Hu, 2021", "Lee et al. (2020)"])
        XCTAssertEqual(graph.references(to: "bib-1").count, 2)
    }

    func testMissingListMemberPreservesOnlyTheKnownLabel() throws {
        let text = "Compare Figure 4.1, 4.2 and Table 3."
        var sections = [section([item(text), item("Figure 4.1", .figure, id: "figure-4.1")])]
        let graph = try XCTUnwrap(PaperReferenceGraph.resolve(&sections, information: nil))
        XCTAssertEqual(graph.mentions.map { (text as NSString).substring(with: $0.range) }, ["Figure 4.1"])
    }

    func testFigureCaptionCitationsKeepOffsetsAndExcludeSelfLinks() throws {
        let caption = "Figure 1. 🧭 Results from [1, 2] compared to [2]."
        var sections = [
            section([item(caption, .figure, id: "figure-1")]),
            section([item("[1] Lee, T. First study, 2018.", y: 200),
                     item("[2] Wei, T. Second study, 2019.", y: 220)], refs: true)
        ]
        let info = PaperInformation(front: nil, metadata: nil, sections: sections, sidebar: [], footnotes: [],
                                    margins: [], funding: [], pageSizes: [CGSize(width: 600, height: 800)])
        let graph = try XCTUnwrap(PaperReferenceGraph.resolve(&sections, information: info))
        XCTAssertEqual(graph.mentions.map { (caption as NSString).substring(with: $0.range) }, ["[1, 2]", "[2]"])
        XCTAssertEqual(graph.references(to: "bib-2").count, 2)
        XCTAssertTrue(graph.references(to: "figure-1").isEmpty)
    }

    func testNumberedGroupLinksToEveryEntry() throws {
        var sections = [
            section([item("Training [1–3] and testing [2].")]),
            section([item("[1] Lee, T. First study, 2018.", y: 200),
                     item("[2] Wei, T. Second study, 2019.", y: 220),
                     item("[3] Yan, A. Third study, 2020.", y: 240)], refs: true)
        ]
        let info = PaperInformation(front: nil, metadata: nil, sections: sections, sidebar: [], footnotes: [],
                                    margins: [], funding: [], pageSizes: [CGSize(width: 600, height: 800)])
        let graph = try XCTUnwrap(PaperReferenceGraph.resolve(&sections, information: info))
        XCTAssertEqual(graph.mentions.first?.targets, ["bib-1", "bib-2", "bib-3"])
        XCTAssertEqual(graph.references(to: "bib-2").count, 2)
        let first = try XCTUnwrap(graph.mentions.first)
        let body = PaperDocument.paragraph("Training [1–3] and testing [2].", mentions: [(0, first)])
        XCTAssertTrue(body.contains(#"<a id="mention-0"></a>"#))
        for id in ["bib-1", "bib-2", "bib-3"] { XCTAssertTrue(body.contains("(#\(id))")) }
    }
}
