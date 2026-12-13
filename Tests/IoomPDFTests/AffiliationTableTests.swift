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
        result.affiliations = ["1", "1", "3"].map { (marker: String) in
            PaperAffiliation(marker: marker, name: PaperText(text: "Institute \(marker)", regions: []))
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

    func testGridRequiresCompleteRowsAndKeepsReadingOrder() throws {
        let left = row("Ann Lee", 82, x: 100, width: 80)
        let right = row("Sam Yu", 82, x: 390, width: 80)
        let north = row("North University", 96, x: 70, width: 140)
        let south = row("South University", 96, x: 360, width: 140)
        let rows = [right, left, north, south]
        let grid = try XCTUnwrap(BylineLayout.detect(rows[...], characters: { _ in [] }))
        XCTAssertEqual(grid.byline.authors.map(\.name), ["Ann Lee", "Sam Yu"])
        XCTAssertEqual(grid.byline.authors.map(\.affiliationIndices), [[0], [1]])
        XCTAssertEqual(grid.addresses.map(\.name.text), ["North University", "South University"])
        XCTAssertNil(BylineLayout.detect(rows.dropLast(), characters: { _ in [] }))
        XCTAssertNil(BylineLayout.detect((rows + [row("May Chen", 115)])[...], characters: { _ in [] }))
    }

    func testSharedAddressNeedsInstitutionalEvidence() {
        let names = row("Ann Lee, Sam Yu", 80)
        let institution = row("West University", 95)
        for address in [institution, row("Highlights", 95)] {
            let lines = [[names, address, row("Abstract", 113)]]
            var article = front(authorNames(names.text), anchors: [names])
            var parsed = pages(lines)
            article.resolveAffiliations(lines: lines, pages: &parsed)
            if address.text == institution.text {
                XCTAssertEqual(article.authors?.map(\.affiliationIndices), [[0], [0]])
                XCTAssertEqual(article.affiliations?.first?.name.text, address.text)
            } else {
                XCTAssertNil(article.affiliations)
                XCTAssertEqual(parsed[0].blocks.count, 3)
            }
        }
    }

    func testSymbolsResolveByLegendNotByOccurrenceOrder() throws {
        let names = row("Ann Leeβ, Sam Yuαβ, Mia Parkα", 80)
        let a = row("α West University", 95)
        let b = row("β East Institute", 110)
        let rows = [names, a, b]
        let layout = try XCTUnwrap(BylineLayout.detect(rows[...], characters: { _ in [] }))
        XCTAssertEqual(layout.byline.authors.map(\.affiliationIndices), [[1], [0, 1], [0]])
        XCTAssertNil(BylineLayout.detect([names, a, a][...], characters: { _ in [] }))
        XCTAssertNil(BylineLayout.detect([names, a, row("β Equal contribution", 110)][...], characters: { _ in [] }))
    }

    func testOrderedTableSkipsPostalNumberButAllowsAttachedLabels() {
        let names = row("Ann Lee1,2, Sam Yu3,21", 81)
        var article = front(Byline.numbered(names.text), anchors: [names])
        let lines = [[names, row("1North College, 2East Institute, 3 Place des Arts", 95),
                      row("3West University", 109), row("Abstract", 126)]]
        var parsed = pages(lines)
        article.resolveAffiliations(lines: lines, pages: &parsed)
        XCTAssertEqual(article.affiliations?.map(\.name.text),
                       ["North College", "East Institute, 3 Place des Arts", "West University"])
        XCTAssertEqual(article.authors?.map(\.affiliationIndices), [[0, 1], [2]])
    }

    func testContactAndRepeatedMarkersDoNotTruncateOrDuplicateLinks() {
        let names = row("Ann Lee1,1, Sam Yu2", 80)
        let contact = row("1 North University; ann@example.org", 95)
        let lines = [[names, contact, row("2 West Institute", 109), row("Abstract", 125)]]
        var article = front(Byline.numbered(names.text), anchors: [names])
        var parsed = pages(lines)
        article.resolveAffiliations(lines: lines, pages: &parsed)
        XCTAssertEqual(article.authors?.map(\.affiliationIndices), [[0], [1]])
        XCTAssertEqual(article.affiliations?.map(\.name.text), ["North University", "West Institute"])
        XCTAssertTrue(parsed[0].blocks.contains { $0.text == contact.text })
    }

    func testTableResumesBelowProseOnlyWithConsecutiveNumbers() {
        let names = row("Ann Lee1, Sam Yu3,25", 664)
        let first = [names, row("1 National University", 687), row("2 West Institute", 701)]
        let sentences = (0..<6).map { row("Text in the main body.", 60 + CGFloat($0) * 12, width: 210) }
        let third = row("3 East College", 330, width: 210)
        for confirmed in [false, true] {
            let tail = sentences + [third] + (confirmed ? [row("4 South College", 344, width: 210)] : [])
            let lines = [first, tail]
            var parsed = pages(lines)
            var article = front(Byline.numbered(names.text), anchors: [names])
            article.resolveAffiliations(lines: lines, pages: &parsed)
            XCTAssertEqual(article.affiliations?.count, confirmed ? 4 : 2)
            XCTAssertEqual(parsed[1].blocks.count, confirmed ? sentences.count : tail.count)
        }
    }

    func testRepeatedTeamHeadingRequiresNumberedRoster() throws {
        let team = row("The North Lake Collaboration", 96)
        let article = front(authorNames(team.text), anchors: [team])
        let roster = try XCTUnwrap(CollaborationRoster.deferred(article))
        let end = [row(team.text + ",", 60), row("Ann Lee1, Sam Yu2, May Chen1,", 75),
                   row("Ana Wu1, Joe Hill2, Sam Wang1", 90)]
        let lines = [[team], end]
        var parsed = pages(lines)
        let resolved = roster.resolve(article, pages: &parsed, lines: lines)
        XCTAssertEqual(resolved.authors?.count, 7)
        XCTAssertEqual(resolved.byline?.text.hasPrefix(team.text), true)
        let quoted = [[team], [row(team.text + " reported earlier results.", 60)] + end.dropFirst()]
        var untouched = pages(quoted)
        XCTAssertEqual(roster.resolve(article, pages: &untouched, lines: quoted).authors?.count, 1)
        XCTAssertEqual(untouched[1].blocks.count, 3)
    }

    func testAccentFragmentsAreJoinedOnlyForTouchingSelections() {
        let first = row("Trˇ", 130, width: 12)
        let last = row("za ˇska 25", 130, x: 80)
        XCTAssertEqual(Byline.joined(Byline.joinAccentFragments([last, first])), "Tržaška 25")
        XCTAssertEqual(Byline.joinAccentFragments([first, row("za", 130, x: 360)]).count, 2)
        XCTAssertEqual(Byline.normalizedAccents("Nguy˜ˆen"), "Nguyễn")
    }

    func testCityAndPostalCodeContinueDepartmentAddress() {
        let people = [row("Ann Li a@example.org", 80), row("Sam Wu s@example.org", 94)]
        let lines = [people + [row("Example University, Engineering Department", 107, width: 220),
                               row("Seoul 02841, Korea", 121), row("Abstract", 138)]]
        var result = front(people.compactMap(Byline.emailAuthor), anchors: people)
        var parsed = pages(lines)
        result.resolveAffiliations(lines: lines, pages: &parsed)
        XCTAssertEqual(result.affiliations?.map(\.name.text), ["Example University, Engineering Department Seoul 02841, Korea"])
        XCTAssertEqual(result.authors?.map(\.affiliationIndices), [[0], [0]])
    }
}
