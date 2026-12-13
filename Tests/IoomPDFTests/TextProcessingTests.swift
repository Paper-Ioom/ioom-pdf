import CoreGraphics
import XCTest
@testable import IoomPDF

final class TextProcessingTests: XCTestCase {
    func testNormalizedLinesMatchLegacyBehaviorForMixedSelections() {
        let bounds = CGRect(x: 10, y: 10, width: 120, height: 12)
        let samples = [
            "", " ", "\t ", "A clean ASCII line.", "  multiple  spaces\tand\nlines",
            "\u{FFFC}", "\u{FFFC} \u{FFFC}", "\u{FFFC} and text", "文献  研究",
            "ﬀ ﬁ ﬂ ﬃ ﬄ", "re\u{00AD}flow", "soft\u{00AD}  ", "a \u{00AD} b",
            "\u{00A0}space\u{2003}markers", "e\u{301}quation × α = β", "a\r\nb"
        ]
        for text in samples {
            let normalized = text.replacingOccurrences(of: "ﬀ", with: "ff")
                .replacingOccurrences(of: "ﬁ", with: "fi")
                .replacingOccurrences(of: "ﬂ", with: "fl")
                .replacingOccurrences(of: "ﬃ", with: "ffi")
                .replacingOccurrences(of: "ﬄ", with: "ffl")
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let expected = normalized.replacingOccurrences(of: "\u{00AD}", with: "")
            let line = TextLine(text: text, bounds: bounds)
            if expected.contains(where: { $0 != "\u{FFFC}" && !$0.isWhitespace }) {
                XCTAssertEqual(line?.text, expected)
                XCTAssertEqual(line?.endsInSoftHyphen, normalized.hasSuffix("\u{00AD}"))
            } else {
                XCTAssertNil(line)
            }
        }
        XCTAssertTrue(TextLine(text: "clean", bounds: bounds, endsInSoftHyphen: true)!.endsInSoftHyphen)
        XCTAssertNil(TextLine(text: "clean", bounds: .null))
    }

    func testHyphenEvidenceUsesWholeTokensAndGraphemeBoundaries() {
        let words = WordReflow(["ZZQptest. abcd-xyz, klmn--opqr. café. aaZZqpteste\u{301}"])
        XCTAssertEqual(words.repair("zzqp-", next: "test.", requireEvidence: true)?.previous, "zzqptest.")
        XCTAssertEqual(words.repair("abcd-", next: "xyz", requireEvidence: true)?.previous, "abcd-xyz")
        XCTAssertNil(words.repair("klmn-", next: "opqr", requireEvidence: true))
        XCTAssertNil(words.repair("aazzqp-", next: "teste", requireEvidence: true))
    }

    func testNumberedAndLetteredHeadingsRemainDistinctFromCitations() {
        XCTAssertEqual(PaperSectionKind.fromHeading("２.１ Results"), .results)
        XCTAssertEqual(PaperSectionKind.fromHeading("3. 参 考 文 献"), .references)
        XCTAssertEqual(PaperSectionKind.fromHeading("A.2. Proof of Lemma 5"), .appendix)
        XCTAssertEqual(PaperSectionKind.fromHeading("Appendix A"), .appendix)
        XCTAssertNil(PaperSectionKind.fromHeading("A. Smith. Methods in statistics"))
        XCTAssertNil(PaperSectionKind.fromHeading("Appendixes"))
    }
}
