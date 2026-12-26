import Foundation
import XCTest
import IoomPDF

final class ArticleJSONTests: XCTestCase {
    // A small external fixture exercises the wire format, independently of the layout parser.
    private let json = #"""
    {
      "schemaVersion": 1, "sourceFileName": "论文.pdf",
      "pageCount": 1, "ocrPageCount": 0, "emptyPageCount": 0, "ocrErrors": {},
      "pages": [{"index":0,"size":[300,500],"usedOCR":false,"readingBands":[]}],
      "pdfMetadata": {"version":"1.7","additionalAttributes":{"flag":true,"id":3,"rate":0.5,"name":"Ada"}},
      "frontMatter": {"title":{"text":"Note","regions":[]},"authors":[{"name":"A","affiliationIndices":[0]}],
                      "affiliations":[{"name":{"text":"Lab","regions":[]}}]},
      "sections": [{"heading":{"text":"Intro","regions":[]},"level":2,"blocks":[
        {"block":{"kind":"paragraph","text":"📝见 [1]","bounds":[[10,20],[50,12]]},
         "region":{"pageIndex":0,"bounds":[[10,20],[50,12]]},
         "regions":[{"pageIndex":0,"bounds":[[10,20],[50,12]]}]}
      ]}],
      "information": {"citations":[{"sectionIndex":0,"blockIndex":0,"range":[4,3],"targets":["bib-1"]}],
                      "bibliography":[{"id":"bib-1","articleIndex":0,"occurrences":[]}]},
      "formulas": {"display":[],"inline":[{"source":{"kind":"paragraph","sectionIndex":0,"blockIndex":0},
                    "regions":[],"formulas":[{"start":2,"length":1,"latex":"x"}]}]}
    }
    """#

    func testArticleRoundTripPreservesWireTypesAndUTF16() throws {
        let input = Data(json.utf8)
        let article = try JSONDecoder().decode(PaperArticle.self, from: input)
        let first = try XCTUnwrap(article.sections?.first?.blocks?.first)
        let citation = try XCTUnwrap(article.information?.citations?.first)
        XCTAssertEqual(try XCTUnwrap(first.block.text as NSString?).substring(with: citation.range), "[1]")
        XCTAssertEqual(first.region.bounds, CGRect(x: 10, y: 20, width: 50, height: 12))
        XCTAssertEqual(article.formulas?.inline.first?.formulas.first?.latex, "x")
        guard case .boolean(true) = article.pdfMetadata?.additionalAttributes?["flag"],
              case .integer(3) = article.pdfMetadata?.additionalAttributes?["id"] else {
            return XCTFail("PDF metadata must retain scalar types")
        }
        let output = try JSONEncoder().encode(article)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: input) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: output) as? NSDictionary)
    }

    func testEarlyExportsWithoutOptionalFieldsAndExtraKeys() throws {
        let data = Data(#"""
        {"schemaVersion":1,"sourceFileName":"blank.pdf","newField":true,
         "pages":[{"index":0,"size":[600,800],"usedOCR":true,"readingBands":[]}],
         "pageCount":1,"ocrPageCount":1,"emptyPageCount":1,"ocrErrors":{"0":"No text"}}
        """#.utf8)
        let article = try JSONDecoder().decode(PaperArticle.self, from: data)
        XCTAssertNil(article.sections)
        XCTAssertNil(article.information)
        XCTAssertEqual(article.ocrErrors[0], "No text")
    }

    func testUnsupportedSchemaRejectedBeforePayload() {
        let data = Data(#"{"schemaVersion":2}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(PaperArticle.self, from: data)) { error in
            guard case DecodingError.dataCorrupted(let context) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(context.codingPath.last?.stringValue, "schemaVersion")
        }
    }

    func testMalformedPageRecordsAndMissingVersionRejected() {
        for (key, value) in [("pageCount\": 1", "pageCount\": 2"), ("[300,500]", "[0,500]"),
                             ("index\":0", "index\":1"), ("schemaVersion", "missingVersion")] {
            let input = Data(json.replacingOccurrences(of: key, with: value).utf8)
            XCTAssertThrowsError(try JSONDecoder().decode(PaperArticle.self, from: input), key)
        }
    }
}
