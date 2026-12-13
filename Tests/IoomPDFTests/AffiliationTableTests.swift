import CoreGraphics
import XCTest
@testable import IoomPDF

final class AffiliationTableTests: XCTestCase {
    private let size = CGSize(width: 600, height: 800)

    private func row(_ text: String, _ y: CGFloat, x: CGFloat = 70, width: CGFloat = 450) -> TextLine {
        TextLine(text: text, bounds: CGRect(x: x, y: y, width: width, height: 10))!
    }

    private func pages(_ lines: [[TextLine]]) -> [PaperPage] {
        lines.enumerated().map { i, rows in
            PaperPage(index: i, size: size, blocks: rows.map { PaperBlock(.paragraph, bounds: $0.bounds, text: $0.text) },
                      usedOCR: false, ocrError: nil, margins: nil, readingBands: [])
        }
    }

    private func front(_ names: [PaperAuthor], anchors: [TextLine]) -> PaperFrontMatter {
        let byline = PaperText(text: Byline.joined(anchors), regions: anchors.map { PaperRegion(pageIndex: 0, bounds: $0.bounds) })
        return PaperFrontMatter(title: nil, doi: nil, byline: byline, authors: names, affiliations: nil,
                                authorNotes: nil, correspondence: nil, publication: nil, abstract: nil,
                                keywords: nil, abstractHeading: nil)
    }

    func testNumberedTableContinuesIndependentlyAndPreservesBody() throws {
        let authors = row("Ana Lee1,3, Kai Sun2, Kai Sun3", 680)
        var result = front(Byline.numbered(authors.text), anchors: [authors])
        let lines = [[authors, row("1 Northern University 2 Department of Physics,", 711)],
                     [row("East University, UK", 43), row("3南方大学，中国", 56), row("Abstract", 78),
                      row("1 Northern University is mentioned again.", 103)]]
        var parsed = pages(lines)
        result.resolveAffiliations(lines: lines, pages: &parsed)
        let table = try XCTUnwrap(result.affiliations)
        XCTAssertEqual(table.map(\.name.text), ["Northern University", "Department of Physics, East University, UK", "南方大学，中国"])
        XCTAssertEqual(table[1].name.regions.map(\.pageIndex), [0, 1])
        XCTAssertEqual(result.authors?.map(\.affiliationIndices), [[0, 2], [1], [2]])
        XCTAssertEqual(parsed[1].blocks.compactMap(\.text), ["Abstract", "1 Northern University is mentioned again."])
    }

    func testDeferredTableRequiresPointerAndSkipsNumberedBody() {
        let authors = row("Sam Wu1, Anne Lin2, Kim Lee3", 80)
        for pointer in [false, true] {
            var result = front(Byline.numbered(authors.text), anchors: [authors])
            let lines = [[authors, row(pointer ? "Affiliations appear after the references" : "Abstract", 96)],
                         [row("1 Dark", 60), row("2 Bright", 72), row("3 Neutral", 84)],
                         [row("References", 44), row("1 Physics Institute", 80), row("2 East University", 92),
                          row("3 National Laboratory", 105), row("Correspondence: a@example.org", 120)]]
            var parsed = pages(lines)
            result.resolveAffiliations(lines: lines, pages: &parsed)
            XCTAssertEqual(result.affiliations?.count, pointer ? 3 : nil)
            XCTAssertEqual(parsed[1].blocks.count, 3)
            XCTAssertEqual(parsed[2].blocks.count, pointer ? 2 : 5)
        }
    }

    func testUnresolvedOrAmbiguousMarkerNeverCreatesAnIndex() {
        let authors = row("Sam Wu1,2, Ann Lee3", 80)
        var result = front(Byline.numbered(authors.text), anchors: [authors])
        result.affiliations = ["1", "1", "3"].map {
            PaperAffiliation(marker: $0, name: PaperText(text: "Institute \($0)", regions: []))
        }
        let lines = [[authors, row("Abstract", 123)], [row("2. Results", 55)]]
        var parsed = pages(lines)
        result.resolveAffiliations(lines: lines, pages: &parsed)
        XCTAssertNil(result.authors?[0].affiliationIndices)
        XCTAssertEqual(result.authors?[0].affiliationMarkers, ["1", "2"])
        XCTAssertEqual(result.authors?[1].affiliationIndices, [2])
    }

    func testGroupedAuthorsShareAndReuseAddressesWithoutInventingMarkers() throws {
        let people = [row("Ann Li ann@example.org", 80), row("Kai Wu kai@example.org", 93),
                      row("Ana Smith a@example.org", 125), row("Peter Hall p@example.org", 156)]
        let rows = [people[0], people[1], row("National University, Canada", 106, width: 145),
                    people[2], row("Southern College, USA", 138), people[3],
                    row("National University, Canada", 169), row("Editor: John Smith", 181)]
        var result = front(people.compactMap(Byline.emailAuthor), anchors: people)
        var parsed = pages([rows])
        result.resolveAffiliations(lines: [rows], pages: &parsed)
        let table = try XCTUnwrap(result.affiliations)
        XCTAssertEqual(table.count, 2)
        XCTAssertEqual(table[0].name.regions.count, 2)
        XCTAssertEqual(result.authors?.map(\.affiliationIndices), [[0], [0], [1], [0]])
        XCTAssertTrue(table.allSatisfy { $0.marker == nil })
        XCTAssertTrue(result.authors?.allSatisfy { $0.affiliationMarkers == nil } == true)
        XCTAssertEqual(parsed[0].blocks.last?.text, "Editor: John Smith")
    }

    func testSymbolDefinitionsMustActuallyIdentifyInstitutions() throws {
        let head = [row("Ann Lee*, Joe Park†, Ana Wu*", 85)]
        let note = row("†. Systems Group, North College", 711)
        let layout = PageLayout(lines: head + [row("*. AI Research, East University", 700), note], size: size)
        let byline = try XCTUnwrap(layout.symbolByline(in: head))
        var result = front(byline.authors, anchors: head)
        var parsed = pages([layout.lines])
        result.resolveAffiliations(lines: [layout.lines], pages: &parsed)
        XCTAssertEqual(result.authors?.map(\.affiliationIndices), [[0], [1], [0]])
        let other = PageLayout(lines: head + [row("*. Equal contribution", 700), note], size: size)
        XCTAssertNil(other.symbolByline(in: head))
    }

    func testTailPersonConfirmedByAddressBelowParagraphBoundary() {
        let head = [row("Ann Li1 ann@example.org", 600), row("Ann Xu2 xu@example.org", 615)]
        let first = front(head.compactMap(Byline.emailAuthor), anchors: head)
        let tail = row("Kai Yu3 yu@example.org", 60)
        var next = pages([[], [tail]])[1]
        XCTAssertEqual(first.continuingRoster(on: &next).authors?.count, 2)
        let source = [tail, row("1 Research Institute", 75), row("2 East College", 88), row("3 North University", 100)]
        let result = first.continuingRoster(on: &next, source: source)
        XCTAssertEqual(result.authors?.last?.name, "Kai Yu")
        XCTAssertEqual(result.byline?.regions.last?.pageIndex, 1)
    }

    func testAColumnGapRequiresIndependentConfirmationOfBothNames() {
        let cell = row("Lee West John Park", 90)
        let people = [Byline.emailAuthor(row("Ana Wu a@example.org", 77))!, authorNames(cell.text)[0]]
        var result = front(people, anchors: [cell])
        result.separateRunOnNames(in: [[cell], [row("Lee West, Ana Wu, Beth Fox", 90)]])
        XCTAssertEqual(result.authors?.count, 2)
        result.separateRunOnNames(in: [[cell], [row("Lee West, Ana Wu, John Park", 90)]])
        XCTAssertEqual(result.authors?.map(\.name), ["Ana Wu", "Lee West", "John Park"])
    }

    func testOnlyExplicitSingleByteLigaturesAreDecoded() {
        let map = "3 beginbfchar <01> <FB02> <03> <FB01> <04> <0041> endbfchar <05> <FB01>"
        XCTAssertEqual(PrintedLigatures.mapping(map), [1: "fl", 3: "fi"])
        XCTAssertTrue(PrintedLigatures.mapping("<02> <FB02>").isEmpty)
    }

    func testEndMatterRosterNeedsTeamPointerAndPreservesDuplicateNames() throws {
        let team = row("The North Lake Collaboration", 96)
        let first = [team, row("The list of authors appears at the end of the paper", 110), row("Abstract", 132)]
        let last = [row("The North Lake Collaboration", 661), row("Ann Lee1, Sam Hill2, Joe Miller1,", 676),
                    row("Ana Wu1, Joe Miller2, Ben", 689)]
        let tail = [row("Smith2, Lily Sun1, Jean Kim2, Albert Reed2", 53),
                    row("1 Research Institute", 67), row("2 North University", 80)]
        let source = [first, [row("References", 74)], last, tail]
        var parsed = pages(source)
        let extraction = try XCTUnwrap(PageLayout(lines: first, size: size).recognizeFrontMatter())
        var result = extraction.resolvingRoster(in: &parsed, lines: source)
        result.resolveAffiliations(lines: source, pages: &parsed)
        XCTAssertEqual(result.authors?.filter { $0.name == "Joe Miller" }.map { $0.affiliationIndices }, [[0], [1]])
        XCTAssertEqual(result.authors?.dropFirst(6).first?.name, "Ben Smith")
        XCTAssertEqual(result.byline?.regions.map { $0.pageIndex }, [0, 2, 2, 3])
        XCTAssertNil(CollaborationRoster.detect(in: PageLayout(lines: [team, row("Introduction", 110),
                                                                       row("Our results are reported below.", 128)], size: size)))
    }

    func testEndNoteIsNotAnInstitution() {
        let authors = row("Ana Lee1,3, Kai Sun2", 90)
        var result = front(Byline.numbered(authors.text), anchors: [authors])
        let lines = [[authors, row("1 East University", 104), row("2 West College", 118), row("3 Deceased.", 132)]]
        var parsed = pages(lines)
        result.resolveAffiliations(lines: lines, pages: &parsed)
        XCTAssertEqual(result.affiliations?.count, 2)
        XCTAssertEqual(result.authors?.first?.noteMarkers, ["3"])
        XCTAssertEqual(result.authors?.first?.affiliationIndices, [0])
        XCTAssertEqual(parsed[0].blocks.last?.text, "3 Deceased.")
    }

    func testRemoveOnlyConfirmedRowsAfterColumnAndAccentReflow() {
        let left = row("3 North College", 100, x: 70, width: 190)
        let right = row("4 South University", 100, x: 310, width: 190)
        let merged = row(left.text + " " + right.text, 100, width: 430)
        var edited = row("5 ´Ecole Normale", 114)
        edited.printedSource = "5 Ecole Normale"
        let original = row("5 Ecole Normale ´", 114)
        let prose = row("3 North College is the site of our experiment.", 128)
        var page = pages([[merged, original, prose]])[0]
        page.removeRosterRows([left])
        XCTAssertEqual(page.blocks.count, 3)
        page.removeRosterRows([left, right, edited])
        XCTAssertEqual(page.blocks.compactMap { $0.text }, [prose.text])
    }
}
