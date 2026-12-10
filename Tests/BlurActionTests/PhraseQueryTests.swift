import CoreGraphics
import Foundation
import Testing
@testable import BlurAction

/// 문구 가리기 matching rules: preset patterns, look-alike tolerance, and the evidence they select.
@Suite
struct PhraseQueryTests {
    private func labels(_ text: String, _ query: PhraseQuery) -> [String] { query.labels(in: text) }

    // MARK: Patterns

    @Test
    func phoneNumbersAreFoundInCommonForms() {
        let query = PhraseQuery([], patterns: [.phone])
        #expect(labels("연락처 010-1234-5678", query) == ["01012345678"])
        #expect(labels("TEL 02 123 4567", query) == ["021234567"])
        #expect(labels("(031)123-4567", query) == ["0311234567"])
        #expect(labels("+82 10-1234-5678", query) == ["821012345678"])
        #expect(labels("010-1234-5678 / 02-987-6543", query) == ["01012345678", "029876543"], "Two numbers stay apart")
        #expect(labels("주문번호 2024123456789", query).isEmpty, "A longer digit run is not a phone number")
        #expect(labels("1234-5678", query).isEmpty)
    }

    @Test
    func emailAddressesAreFound() {
        let query = PhraseQuery([], patterns: [.email])
        #expect(labels("문의: Kim.Lee@example.co.kr 로", query) == ["kimleeexamplecokr"])
        #expect(labels("kim @ school . org", query) == ["kimschoolorg"], "OCR spacing around @ and dots")
        #expect(labels("no address here", query).isEmpty)
    }

    @Test
    func residentNumbersNeedARealBirthDate() {
        let query = PhraseQuery([], patterns: [.residentNumber])
        #expect(labels("900101-1234567", query) == ["9001011234567"])
        #expect(labels("900101-1******", query) == ["9001011"], "A masked back half still covers what shows")
        #expect(labels("901301-1234567", query).isEmpty, "Month 13")
        #expect(labels("900101-5234567", query).isEmpty, "Back half starts 1-4")
    }

    @Test
    func digitCountFindsOnlyExactRuns() {
        let query = PhraseQuery([], patterns: [.digits(8)])
        #expect(labels("학번 20241234", query) == ["20241234"])
        #expect(labels("2024123", query).isEmpty)
        #expect(labels("202412345", query).isEmpty, "Nine digits are not eight")
        #expect(PhraseQuery([], patterns: [.digits(3)]).isEmpty, "Out of range counts are dropped")
    }

    @Test
    func tolerantDigitPatternsReadLookAlikeLetters() {
        #expect(labels("O1O-1234-5678", PhraseQuery([], patterns: [.phone])).isEmpty)
        #expect(labels("O1O-1234-5678", PhraseQuery([], patterns: [.phone], tolerant: true)) == ["01012345678"])
    }

    // MARK: Look-alike tolerance

    @Test
    func strictMatchingIsUnchanged() {
        let query: PhraseQuery = ["blur1234"]
        #expect(labels("BLUR-1234", query) == ["blur1234"])
        #expect(labels("8LUR1234", query).isEmpty)
    }

    @Test
    func tolerantMatchingAcceptsLookAlikesAndOneMisread() {
        let query = PhraseQuery(["blur1234", "홍길동전"], tolerant: true)
        #expect(labels("8LUR I234", query) == ["blur1234"], "Look-alike letters fold")
        #expect(labels("blur1235", query) == ["blur1234"], "One substitution")
        #expect(labels("blr1234", query) == ["blur1234"], "One deletion")
        #expect(labels("홍길둥전", query) == ["홍길동전"])
        #expect(labels("bxr1235", query).isEmpty, "Two differences")
    }

    @Test
    func tolerantMatchingKeepsShortAndNumericPhrasesExact() {
        let query = PhraseQuery(["abc", "01012345678"], tolerant: true)
        #expect(labels("abd", query).isEmpty, "Too short to allow a misread")
        #expect(labels("01012345679", query).isEmpty, "A different number is a different person")
        #expect(labels("O1O12345678", query) == ["01012345678"], "Look-alikes still fold")
    }

    @Test
    func tolerantMatchPrefersTheExactLengthWindow() {
        let query = PhraseQuery(["blur1234"], tolerant: true)
        #expect(query.matches(in: "xblur1235") == [PhraseQuery.Match(label: "blur1234", range: 1..<9)],
                "The neighbouring x is not swallowed")
    }

    @Test
    func narrowingFollowsTheValueRead() {
        let query = PhraseQuery([], patterns: [.phone], tolerant: true)
        let narrowed = query.narrowed(to: labels("010-1234-5678", query))
        #expect(PhraseCover.matches("010 1234 5678", phrases: narrowed))
        #expect(!PhraseCover.matches("010-9999-5678", phrases: narrowed), "Another number is not the tracked one")
    }

    // MARK: Evidence

    @Test
    func evidenceCoversOnlyThePatternCharacters() throws {
        let text = "TEL 010-1234"
        var fragments: [AutoDetector.RecognizedFragment] = []
        for (index, character) in text.enumerated() {
            let x = 0.1 + CGFloat(index) * 0.05
            fragments.append(.init(text: String(character), quad: [
                CGPoint(x: x, y: 0.1), CGPoint(x: x + 0.04, y: 0.1), CGPoint(x: x + 0.04, y: 0.2), CGPoint(x: x, y: 0.2)]))
        }
        let line = AutoDetector.RecognizedLine(
            text: text, box: CGRect(x: 0.1, y: 0.1, width: 0.6, height: 0.1),
            quad: [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.7, y: 0.1), CGPoint(x: 0.7, y: 0.2), CGPoint(x: 0.1, y: 0.2)],
            confidence: 0.9, fragments: fragments)
        let points = try #require(AutoDetector.phraseEvidence(line: line, phrases: PhraseQuery([], patterns: [.digits(4)])))
        #expect(points.count == 16, "Four digit quads, not the TEL label or the 010 group")
        #expect(points.allSatisfy { $0.x >= 0.1 + 8 * 0.05 - 1e-9 })
    }
}
