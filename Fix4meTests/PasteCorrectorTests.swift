import XCTest
@testable import Fix4me

@MainActor
final class PasteCorrectorTests: XCTestCase {
    private var sent: [(text: String, level: CorrectionLevel)] = []
    private var copied: [String] = []
    private var recorded: [(String, String)] = []
    private var reverted: [UUID] = []

    /// 가짜 교정: "않 " → "안 ", "되요" → "돼요"
    private func make(
        level: CorrectionLevel = .proofread, fail: Error? = nil
    ) -> PasteCorrector {
        PasteCorrector(
            call: { [unowned self] text, level, _ in
                sent.append((text, level))
                if let fail { throw fail }
                return text.replacingOccurrences(of: "않 ", with: "안 ").replacingOccurrences(of: "되요", with: "돼요")
            },
            level: { level },
            copy: { [unowned self] in copied.append($0) },
            record: { [unowned self] original, corrected, _ in recorded.append((original, corrected)); return UUID() },
            revert: { [unowned self] in reverted.append($0) }
        )
    }

    func testPasteCorrectsCopiesAndHighlights() async {
        let paste = make()
        paste.edited("그건 않 되요.")
        await paste.correct()
        XCTAssertEqual(paste.text, "그건 안 돼요.")
        XCTAssertEqual(copied, ["그건 안 돼요."])
        XCTAssertEqual(paste.original, "그건 않 되요.")
        XCTAssertEqual(paste.status, .done(changes: 1))
        XCTAssertEqual(recorded.map(\.0), ["그건 않 되요."])
        let ns = paste.text as NSString
        XCTAssertEqual(paste.highlights.map { ns.substring(with: $0) }.joined(), "안 돼요")
        XCTAssertTrue(paste.replacesOnPaste, "결과가 보이는 중에 붙여 넣으면 새 글로 바꾼다")
    }

    func testNothingToFixDoesNotTouchTheClipboard() async {
        let paste = make()
        paste.edited("이미 맞는 문장이에요.")
        await paste.correct()
        XCTAssertEqual(paste.status, .unchanged)
        XCTAssertEqual(copied, [])
        XCTAssertNil(paste.original)
        XCTAssertEqual(recorded.count, 0)
    }

    func testRestorePutsOriginalBackInBoxAndClipboard() async {
        let paste = make()
        paste.edited("그건 않 되요.")
        await paste.correct()
        paste.restore()
        XCTAssertEqual(paste.text, "그건 않 되요.")
        XCTAssertEqual(copied.last, "그건 않 되요.")
        XCTAssertEqual(paste.status, .restored)
        XCTAssertEqual(paste.highlights, [])
        XCTAssertEqual(reverted.count, 1)
        XCTAssertNil(paste.original)
    }

    func testFailureKeepsTextAndClipboard() async {
        let paste = make(fail: CorrectionError.missingKey)
        paste.edited("그건 않 되요.")
        await paste.correct()
        XCTAssertEqual(paste.text, "그건 않 되요.")
        XCTAssertEqual(copied, [])
        XCTAssertEqual(paste.status, .failed(CorrectionError.missingKey.localizedDescription))
    }

    func testSecretsAndTooLongTextAreNotSent() async {
        let paste = make()
        paste.edited("키는 sk-or-v1-0123456789abcdef0123456789 입니다")
        await paste.correct()
        paste.edited(String(repeating: "가", count: PasteCorrector.maxLength + 1))
        await paste.correct()
        XCTAssertEqual(sent.count, 0)
        guard case .failed = paste.status else { return XCTFail("상한을 넘으면 실패로 알린다") }
    }

    func testEmptyTextIsNotSent() async {
        let paste = make()
        paste.edited("  \n ")
        await paste.correct()
        XCTAssertEqual(sent.count, 0)
        XCTAssertEqual(paste.status, .idle)
    }

    func testUsesGivenLevelEvenWhenCorrectionIsOff() async {
        let paste = make(level: .polish)
        paste.edited("그건 않 되요.")
        await paste.correct()
        XCTAssertEqual(sent.map(\.level), [.polish])
    }

    func testLongTextIsSentInSectionsAndProtectedPartsStay() async {
        let paste = make()
        let para = "그건 않 되요. 이 문단은 교정 단위가 되도록 충분히 길게 이어서 씁니다. 같은 말을 한 번 더 이어서 씁니다."
        let code = "```\nlet 않 = 되요\n```"
        let text = para + "\n\n" + code + "\n\n" + para
        paste.edited(text)
        await paste.correct()
        XCTAssertGreaterThanOrEqual(sent.count, 2, "섹션별로 나눠 보낸다")
        XCTAssertFalse(sent.contains { $0.text.contains("```") }, "코드는 보내지 않는다")
        let fixed = para.replacingOccurrences(of: "않 ", with: "안 ").replacingOccurrences(of: "되요", with: "돼요")
        XCTAssertEqual(paste.text, fixed + "\n\n" + code + "\n\n" + fixed)
    }

    func testTypingClearsHighlightsAndStopsReplacingOnPaste() async {
        let paste = make()
        paste.edited("그건 않 되요.")
        XCTAssertFalse(paste.replacesOnPaste, "칸에서 글을 쓰는 중이면 붙여넣기는 그 자리에 넣는다")
        await paste.correct()
        paste.edited(paste.text + " 추가")
        XCTAssertEqual(paste.highlights, [])
        XCTAssertEqual(paste.status, .idle)
        XCTAssertNotNil(paste.original, "손으로 조금 고쳐도 원문으로 돌아갈 수 있다")
        paste.copyText()
        XCTAssertEqual(copied.last, "그건 안 돼요. 추가")
        XCTAssertEqual(paste.status, .copied)
    }

    func testAddedRangesAreUTF16() {
        let old = "😀 않 돼", new = "😀 안 돼"
        let ranges = PasteCorrector.addedRanges(old: old, new: new)
        XCTAssertEqual(ranges.map { (new as NSString).substring(with: $0) }, ["안"])
    }

    func testTextViewSubclassIsUsedInScrollView() {
        XCTAssertTrue(PasteTextView.scrollableTextView().documentView is PasteTextView)
    }
}
