import XCTest
@testable import Fix4me

@MainActor
final class PasteCorrectorTests: XCTestCase {
    private var sent: [(text: String, level: CorrectionLevel)] = []
    private var copied: [String] = []
    private var recorded: [(String, String)] = []
    private var reverted: [UUID] = []

    /// 가짜 교정: "않 " → "안 ", "되요" → "돼요"
    private let defaults = UserDefaults(suiteName: "PasteCorrectorTests")!

    override func setUp() { defaults.removePersistentDomain(forName: "PasteCorrectorTests") }

    private func make(fail: Error? = nil) -> PasteCorrector {
        PasteCorrector(
            call: { [unowned self] text, level, _ in
                sent.append((text, level))
                if let fail { throw fail }
                return text.replacingOccurrences(of: "않 ", with: "안 ").replacingOccurrences(of: "되요", with: "돼요")
            },
            defaults: defaults,
            copy: { [unowned self] in copied.append($0) },
            record: { [unowned self] original, corrected, _ in recorded.append((original, corrected)); return UUID() },
            revert: { [unowned self] in reverted.append($0) }
        )
    }

    func testPasteCorrectsCopiesAndHighlights() async {
        let paste = make()
        paste.edited("그건 않 되요.")
        await paste.correct(.proofread)
        XCTAssertEqual(paste.text, "그건 안 돼요.")
        XCTAssertEqual(copied, ["그건 안 돼요."])
        XCTAssertEqual(paste.original, "그건 않 되요.")
        XCTAssertEqual(paste.status, .done(changes: 1))
        XCTAssertEqual(recorded.map(\.0), ["그건 않 되요."])
        let ns = paste.text as NSString
        XCTAssertEqual(paste.highlights.map { ns.substring(with: $0) }.joined(), "안 돼요")
        XCTAssertTrue(paste.replacesOnPaste, "결과가 보이는 중에 붙여 넣으면 새 글로 바꾼다")
    }

    /// 클립보드를 건드리지 않고 정해 둔 글을 붙여 넣는 칸
    private final class FakePasteView: PasteTextView {
        var pasted = ""
        override func pasteNormally() { insertText(pasted, replacementRange: selectedRange()) }
    }

    private func box(_ paste: PasteCorrector) -> (FakePasteView, PasteTextBox.Coordinator) {
        let view = FakePasteView(frame: .init(x: 0, y: 0, width: 300, height: 100)), c = PasteTextBox.Coordinator(corrector: paste)
        view.delegate = c
        return (view, c)
    }

    private func settle(_ paste: PasteCorrector) async {
        for _ in 0..<20 { await Task.yield(); try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(paste.isWorking)
    }

    func testPastingFixesRightAwayWithTheLastLevel() async {
        let paste = make()
        paste.edited("예전 글 않 돼.")
        await paste.correct(.polish)
        sent = []
        let (view, c) = box(paste)
        view.pasted = "그건 않 되요."
        c.paste(into: view)
        await settle(paste)
        XCTAssertEqual(sent.map(\.text), ["그건 않 되요."], "이전 글은 지우고 새 글만")
        XCTAssertEqual(sent.map(\.level), [.polish])
        XCTAssertEqual(paste.text, "그건 안 돼요.")
        XCTAssertEqual(copied.last, "그건 안 돼요.")
    }

    func testPastingIntoTextBeingWrittenOnlyInserts() async {
        let paste = make()
        let (view, c) = box(paste)
        view.insertText("쓰던 글 ", replacementRange: view.selectedRange())
        view.pasted = "그건 않 되요."
        c.paste(into: view)
        await settle(paste)
        XCTAssertEqual(paste.text, "쓰던 글 그건 않 되요.")
        XCTAssertEqual(sent.count, 0)
    }

    func testPastingNothingSendsNothing() async {
        let paste = make()
        let (view, c) = box(paste)
        c.paste(into: view)
        await settle(paste)
        XCTAssertEqual(sent.count, 0)
        XCTAssertEqual(paste.status, .idle)
    }

    func testNothingToFixDoesNotTouchTheClipboard() async {
        let paste = make()
        paste.edited("이미 맞는 문장이에요.")
        await paste.correct(.proofread)
        XCTAssertEqual(paste.status, .unchanged)
        XCTAssertEqual(copied, [])
        XCTAssertNil(paste.original)
        XCTAssertEqual(recorded.count, 0)
    }

    func testRestorePutsOriginalBackInBoxAndClipboard() async {
        let paste = make()
        paste.edited("그건 않 되요.")
        await paste.correct(.proofread)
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
        await paste.correct(.proofread)
        XCTAssertEqual(paste.text, "그건 않 되요.")
        XCTAssertEqual(copied, [])
        XCTAssertEqual(paste.status, .failed(CorrectionError.missingKey.localizedDescription))
    }

    func testSecretsAndTooLongTextAreNotSent() async {
        let paste = make()
        paste.edited("키는 " + "sk-or-" + String(repeating: "0", count: 30) + " 입니다")   // 비밀 검사기에 걸리지 않게 조립
        await paste.correct(.proofread)
        paste.edited(String(repeating: "가", count: PasteCorrector.maxLength + 1))
        await paste.correct(.proofread)
        XCTAssertEqual(sent.count, 0)
        guard case .failed = paste.status else { return XCTFail("상한을 넘으면 실패로 알린다") }
    }

    func testEmptyTextIsNotSent() async {
        let paste = make()
        paste.edited("  \n ")
        await paste.correct(.proofread)
        XCTAssertEqual(sent.count, 0)
        XCTAssertEqual(paste.status, .idle)
    }

    func testButtonsRecorrectFromOriginalAndRememberLevel() async {
        let paste = make()
        paste.edited("그건 않 되요.")
        await paste.correct(.proofread)
        XCTAssertEqual(paste.resultLevel, .proofread)
        await paste.correct(.polish)
        XCTAssertEqual(sent.map(\.text), ["그건 않 되요.", "그건 않 되요."], "다른 버튼은 고친 글이 아니라 원문을 보낸다")
        XCTAssertEqual(sent.map(\.level), [.proofread, .polish])
        XCTAssertEqual(paste.resultLevel, .polish)
        XCTAssertEqual(paste.original, "그건 않 되요.")
        XCTAssertEqual(make().lastLevel, .polish, "마지막 강도는 다시 켜도 기억한다")
    }

    func testEditedResultIsCorrectedAsIs() async {
        let paste = make()
        paste.edited("그건 않 되요.")
        await paste.correct(.proofread)
        paste.edited("그건 안 돼요. 또 않 해요")
        XCTAssertNil(paste.resultLevel)
        await paste.correct(.proofread)
        XCTAssertEqual(sent.last?.text, "그건 안 돼요. 또 않 해요", "손으로 고친 글은 그 글 그대로 보낸다")
    }

    func testLongTextIsSentInSectionsAndProtectedPartsStay() async {
        let paste = make()
        let para = "그건 않 되요. 이 문단은 교정 단위가 되도록 충분히 길게 이어서 씁니다. 같은 말을 한 번 더 이어서 씁니다."
        let code = "```\nlet 않 = 되요\n```"
        let text = para + "\n\n" + code + "\n\n" + para
        paste.edited(text)
        await paste.correct(.proofread)
        XCTAssertGreaterThanOrEqual(sent.count, 2, "섹션별로 나눠 보낸다")
        XCTAssertFalse(sent.contains { $0.text.contains("```") }, "코드는 보내지 않는다")
        let fixed = para.replacingOccurrences(of: "않 ", with: "안 ").replacingOccurrences(of: "되요", with: "돼요")
        XCTAssertEqual(paste.text, fixed + "\n\n" + code + "\n\n" + fixed)
    }

    func testTypingClearsHighlightsAndStopsReplacingOnPaste() async {
        let paste = make()
        paste.edited("그건 않 되요.")
        XCTAssertFalse(paste.replacesOnPaste, "칸에서 글을 쓰는 중이면 붙여넣기는 그 자리에 넣는다")
        await paste.correct(.proofread)
        paste.edited(paste.text + " 추가")
        XCTAssertEqual(paste.highlights, [])
        XCTAssertEqual(paste.status, .idle)
        XCTAssertNotNil(paste.original, "손으로 조금 고쳐도 원문으로 돌아갈 수 있다")
        paste.copyText()
        XCTAssertEqual(copied.last, "그건 안 돼요. 추가")
        XCTAssertEqual(paste.status, .copied)
    }

    func testRewriteProofreadsFirstLikeHotkeyPath() async {
        let paste = make()
        paste.edited("그건 않 되요.")
        await paste.correct(.rewrite)
        XCTAssertEqual(sent.map(\.level), [.proofread, .rewrite], "다시 쓰기는 교정 결과를 다시 쓴다")
        XCTAssertEqual(sent.last?.text, "그건 안 돼요.")
    }

    func testPasteReplacingResultForgetsPreviousOriginal() async {
        let paste = make()
        paste.edited("그건 않 되요.")
        await paste.correct(.proofread)
        XCTAssertTrue(paste.replacesOnPaste)
        paste.clearForPaste()
        paste.edited("새로 붙여 넣은 글")
        XCTAssertNil(paste.original, "새 글에 이전 글의 원문이 붙어 있으면 안 된다")
        XCTAssertNil(paste.resultLevel)
        paste.restore()
        XCTAssertEqual(paste.text, "새로 붙여 넣은 글")
        XCTAssertEqual(reverted.count, 0, "이전 기록을 되돌림으로 바꾸지 않는다")
        XCTAssertEqual(copied, ["그건 안 돼요."])
    }

    func testFailureCancelsOtherSectionsBeforeTheirNextStage() async throws {
        let paste = PasteCorrector(
            call: { [unowned self] text, level, _ in
                sent.append((text, level))
                if text.contains("실패") { throw CorrectionError.network("끊김") }
                try await Task.sleep(for: .milliseconds(200))   // 느린 섹션
                return text
            },
            defaults: defaults, copy: { [unowned self] in copied.append($0) }
        )
        let para = "이 문단은 교정 단위가 되도록 충분히 길게 이어서 씁니다. 같은 말을 한 번 더 이어서 씁니다."
        paste.edited("실패 " + para + "\n\n" + para)
        await paste.correct(.rewrite)
        guard case .failed = paste.status else { return XCTFail("실패를 알린다") }
        try await Task.sleep(for: .milliseconds(400))   // 남은 요청이 있었다면 이 사이에 다음 단계를 보냈을 것
        XCTAssertFalse(sent.contains { $0.level == .rewrite }, "실패한 뒤 다시 쓰기 단계를 보내지 않는다")
        XCTAssertEqual(copied, [])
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
