import XCTest
@testable import Fix4me

final class TextScopeTests: XCTestCase {
    private func texts(
        _ value: String, cursor: Int? = nil, selection: NSRange? = nil, mode: ScopeMode = .auto,
        level: CorrectionLevel = .polish, baseline: String? = nil
    ) -> [String] {
        let ns = value as NSString
        let sel = selection ?? NSRange(location: cursor ?? ns.length, length: 0)
        return TextScope.plan(in: value, selection: sel, mode: mode, level: level, baseline: baseline).map { ns.substring(with: $0) }
    }

    /// 빈 줄로 나뉜, 서로 구별되는 문단 20개 (각각 40자 이상)
    private let parts = (0..<20).map { "문단 \($0) " + String(repeating: "내용입니다 ", count: 8) + "끝." }
    private var long: String { parts.joined(separator: "\n\n") }

    func testSelectionWinsInEveryMode() {
        for mode in ScopeMode.allCases {
            XCTAssertEqual(texts("Hello world", selection: NSRange(location: 6, length: 5), mode: mode), ["world"])
        }
    }

    func testBlankIsEmpty() {
        for mode in ScopeMode.allCases { XCTAssertEqual(texts("  \n \n", mode: mode), []) }
    }

    func testCursorMode() {
        XCTAssertEqual(texts(long, cursor: (long as NSString).range(of: "문단 7").location + 3, mode: .paragraph), [parts[7]])
        // 빈 줄·보호 구역에 커서가 있으면 엉뚱한 섹션을 고치지 않는다
        let code = "설명입니다.\n```\nlet x = 1\n```"
        XCTAssertEqual(texts(code, cursor: (code as NSString).range(of: "let").location, mode: .paragraph), [])
    }

    func testAutoPicksOnlyChangedSections() {
        var edited = parts
        edited[5] = parts[5] + " 고쳣습니다."
        edited[12] = parts[12] + " 또 고쳣습니다."
        XCTAssertEqual(texts(edited.joined(separator: "\n\n"), cursor: 0, baseline: long), [edited[5], edited[12]])
    }

    func testDuplicateParagraphAddedOnceIsDetected() {
        let edited = long + "\n\n" + parts[0]
        let cursor = (edited as NSString).range(of: parts[10]).location
        XCTAssertEqual(texts(edited, cursor: cursor, baseline: long), [parts[0]])
    }

    func testAutoWithoutChangeUsesCursorSection() {
        XCTAssertEqual(texts(long, cursor: 0), [parts[0]])
        XCTAssertEqual(texts(long, cursor: 0, baseline: long), [parts[0]])
    }

    func testChangedSectionsAreCappedNearCursor() {
        let edited = parts.map { $0 + " 수정" }.joined(separator: "\n\n")
        let picked = texts(edited, cursor: (edited as NSString).length, baseline: long)
        XCTAssertEqual(picked.count, TextScope.maxChangedUnits)
        XCTAssertTrue(picked.last!.hasPrefix("문단 19"))
    }

    func testWholeModeTakesEverySectionEvenForRewrite() {
        for level in CorrectionLevel.allCases { XCTAssertEqual(texts(long, mode: .whole, level: level), parts) }
    }

    func testPartialCorrectionKeepsOtherSectionsDirty() {
        var edited = parts
        edited[5] = parts[5] + " 하나 안 됨"
        edited[12] = parts[12] + " 둘 않 됨"
        let base = TextScope.baseline(long, adding: [edited[5]])
        XCTAssertEqual(texts(edited.joined(separator: "\n\n"), cursor: 0, baseline: base), [edited[12]])
    }

    func testPrecomputeNeverSendsUntouchedSections() {
        for mode in ScopeMode.allCases {
            XCTAssertEqual(TextScope.precomputePlan(in: long, cursor: 0, mode: mode, level: .polish, baseline: long), [], "\(mode)")
        }
        var edited = parts
        edited[5] = parts[5] + " 고쳣습니다."
        let value = edited.joined(separator: "\n\n")
        let sent = TextScope.precomputePlan(in: value, cursor: 0, mode: .whole, level: .polish, baseline: long)
        XCTAssertEqual(sent.map { (value as NSString).substring(with: $0) }, [edited[5]])
        // 커서 섹션 모드: 바뀐 섹션이 커서 밖이면 보내지 않는다
        XCTAssertEqual(TextScope.precomputePlan(in: value, cursor: 0, mode: .paragraph, level: .polish, baseline: long), [])
        // 바뀐 곳이 코드뿐이면 커서 섹션을 대신 보내지 않는다
        XCTAssertEqual(TextScope.precomputePlan(in: long + "\n\n```\nlet x\n```", cursor: 0, mode: .auto, level: .polish, baseline: long), [])
    }
}

final class EditsTests: XCTestCase {
    private func check(_ old: String, _ new: String, count: Int, file: StaticString = #filePath, line: UInt = #line) {
        let edits = TextDiff.edits(old: old, new: new)
        XCTAssertEqual(edits.count, count, file: file, line: line)
        let applied = TextDiff.apply(edits, to: old)
        XCTAssertEqual(applied, new, file: file, line: line)
        XCTAssertEqual(TextDiff.apply(TextDiff.inverse(of: edits, in: old), to: applied), old, file: file, line: line)
    }

    func testOnlyChangedLinesAreEdited() {
        check("않 됨\n@철수 그대로 😀\n금새 끝", "안 됨\n@철수 그대로 😀\n금세 끝", count: 2)
        check("I has a apple\nkeep\nhe go", "I have an apple\nkeep\nhe goes home", count: 2)   // 길이가 달라 위치가 밀린다
    }

    func testLineCountChangeUsesOneSpan() {
        check("한 줄. 둘째.", "한 줄.\n둘째.", count: 1)
        check("a\n\nb", "a\nb", count: 1)
    }

    func testNoEdits() { check("같음\n같음", "같음\n같음", count: 0) }

    func testCaretShift() {
        let edits = [TextEdit(range: NSRange(location: 2, length: 2), text: "abcd"),
                     TextEdit(range: NSRange(location: 10, length: 3), text: "")]
        XCTAssertEqual(TextDiff.shift(1, by: edits), 1)
        XCTAssertEqual(TextDiff.shift(3, by: edits), 6)     // 바뀐 구간 안 → 구간 끝
        XCTAssertEqual(TextDiff.shift(8, by: edits), 10)
        XCTAssertEqual(TextDiff.shift(15, by: edits), 14)
    }
}

final class IndicatorLayoutTests: XCTestCase {
    private let field = CGRect(x: 100, y: 100, width: 400, height: 200)

    func testBarSitsLeftOfParagraph() {
        let bar = IndicatorLayout.bar(text: CGRect(x: 110, y: 150, width: 300, height: 40), visible: field)
        XCTAssertEqual(bar, CGRect(x: 100, y: 150, width: 4, height: 40))
    }

    func testBarIsClippedToVisibleArea() {
        let bar = IndicatorLayout.bar(text: CGRect(x: 110, y: 0, width: 300, height: 600), visible: field)!
        XCTAssertGreaterThanOrEqual(bar.minY, field.minY - 4)
        XCTAssertLessThanOrEqual(bar.maxY, field.maxY + 4)
    }

    func testImplausiblePositionsFallBackToPill() {
        XCTAssertNil(IndicatorLayout.bar(text: nil, visible: field))
        XCTAssertNil(IndicatorLayout.bar(text: CGRect(x: 110, y: 150, width: 300, height: 40), visible: nil))
        XCTAssertNil(IndicatorLayout.bar(text: CGRect(x: 0, y: 150, width: 300, height: 20), visible: field))   // 왼쪽 밖 (세로는 겹침)
        XCTAssertNil(IndicatorLayout.bar(text: CGRect(x: 110, y: 900, width: 300, height: 20), visible: field)) // 스크롤 밖
        XCTAssertNil(IndicatorLayout.bar(text: CGRect(x: 110, y: 150, width: 0, height: 0), visible: field))
    }

    func testPreviewStaysOnScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800), size = CGSize(width: 400, height: 300)
        for anchor in [CGRect(x: 10, y: 780, width: 4, height: 18), CGRect(x: 990, y: 5, width: 4, height: 18)] {
            let o = IndicatorLayout.previewOrigin(size: size, anchor: anchor, screen: screen)
            XCTAssertTrue(screen.contains(CGRect(origin: o, size: size)), "\(o)")
        }
    }
}

final class HUDLayoutTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    private let size = CGSize(width: 110, height: 26)

    private func frame(_ field: CGRect?) -> CGRect { CGRect(origin: HUDLayout.place(size: size, field: field, screen: screen).origin, size: size) }

    func testSitsAboveTheFieldAlignedRight() {
        let field = CGRect(x: 100, y: 100, width: 400, height: 60), f = frame(field)
        XCTAssertGreaterThanOrEqual(f.minY, field.maxY); XCTAssertEqual(f.maxX, field.maxX)
        XCTAssertTrue(HUDLayout.place(size: size, field: field, screen: screen).growsUp)
    }

    func testChatFieldAtTheBottomIsNotCovered() {
        let field = CGRect(x: 100, y: 2, width: 600, height: 40)
        XCTAssertFalse(frame(field).intersects(field))
    }

    func testFieldAtTheTopPutsItBelow() {
        let field = CGRect(x: 100, y: 700, width: 400, height: 98), p = HUDLayout.place(size: size, field: field, screen: screen)
        XCTAssertLessThanOrEqual(p.origin.y + size.height, field.minY); XCTAssertFalse(p.growsUp)
    }

    func testFieldFillingTheScreenUsesTheBottomRightCorner() {
        let f = frame(screen)
        XCTAssertTrue(screen.contains(f)); XCTAssertGreaterThan(f.minX, 800); XCTAssertLessThan(f.maxY, 60)
    }

    func testUnknownOrAbsurdFieldUsesTheScreenCorner() {
        for field in [nil, CGRect(x: 5000, y: 5000, width: 100, height: 100), CGRect(x: 10, y: 10, width: 1, height: 1)] as [CGRect?] {
            let f = frame(field)
            XCTAssertTrue(screen.contains(f)); XCTAssertGreaterThan(f.minX, 800); XCTAssertGreaterThan(f.minY, 700)
        }
    }

    func testExpandingNeverCoversTheFieldWhenThereIsRoom() {
        let big = CGSize(width: 380, height: 200)
        for field in [CGRect(x: 100, y: 100, width: 400, height: 60), CGRect(x: 100, y: 700, width: 400, height: 98), CGRect(x: 2, y: 300, width: 200, height: 40)] {
            let p = HUDLayout.place(size: size, field: field, screen: screen)
            let e = HUDLayout.expanded(big, from: CGRect(origin: p.origin, size: size), growsUp: p.growsUp, screen: screen)
            XCTAssertFalse(e.intersects(field), "\(field) \(e)"); XCTAssertTrue(screen.contains(e))
        }
    }

    func testHoverExpandsOnlyAfterTheMouseMoves() {
        let t = Date(timeIntervalSince1970: 0)
        var h = HUDHover(now: t)
        XCTAssertEqual(h.step(now: t + 0.1, inside: true, moved: false), .none, "마우스 밑에 떴을 뿐")
        XCTAssertEqual(h.step(now: t + 1.6, inside: true, moved: false), .close)
        h = HUDHover(now: t)
        XCTAssertEqual(h.step(now: t + 1, inside: true, moved: true), .expand)
        XCTAssertEqual(h.step(now: t + 9, inside: true, moved: true), .none, "올려 둔 동안 남는다")
        XCTAssertEqual(h.step(now: t + 9.2, inside: false, moved: true), .none)
        XCTAssertEqual(h.step(now: t + 9.5, inside: false, moved: true), .close)
        h = HUDHover(now: t)
        XCTAssertEqual(h.step(now: t + 1.4, inside: false, moved: true), .none)
        XCTAssertEqual(h.step(now: t + 1.5, inside: false, moved: true), .close)
    }
}

final class DictionaryTests: XCTestCase {
    func testParseTrimsDedupesAndSkipsBlank() {
        XCTAssertEqual(PersonalDictionary.parse(" 누리숲 \n\nacmeai\n누리숲\nACME"), ["누리숲", "acmeai", "ACME"])
    }

    func testChangedDictionaryWordRestoresOnlyThatLine() {
        let original = "누리숲에서 않 됨\n금새 끝"
        XCTAssertEqual(PersonalDictionary.enforce(original: original, corrected: "누리 숲에서 안 됨\n금세 끝", words: ["누리숲"]),
                       "누리숲에서 않 됨\n금세 끝")
    }

    func testUnpairableLinesRestoreEverything() {
        XCTAssertEqual(PersonalDictionary.enforce(original: "acmeai is good", corrected: "Acme AI\nis good", words: ["acmeai"]), "acmeai is good")
    }

    func testDroppingOneOfTwoOccurrencesIsAViolation() {
        XCTAssertEqual(PersonalDictionary.enforce(original: "ACME와 ACME", corrected: "ACME와 그곳", words: ["ACME"]), "ACME와 ACME")
        XCTAssertEqual(PersonalDictionary.enforce(original: "ACME 않 됨", corrected: "ACME 안 됨", words: ["ACME"]), "ACME 안 됨")
    }

    func testPromptListsWordsOnlyWhenPresent() {
        XCTAssertFalse(OpenRouterClient.systemPrompt(for: .polish).contains("Never change, translate"))
        XCTAssertTrue(OpenRouterClient.systemPrompt(for: .polish, dictionary: ["누리숲"]).contains("\"누리숲\""))
    }

    func testCacheKeySeparatesDictionaries() {
        var c = CorrectionCache(capacity: 5)
        c.insert("x", for: .init(level: .polish, text: "a", dictionary: []))
        XCTAssertNil(c.value(for: .init(level: .polish, text: "a", dictionary: ["누리숲"])))
    }
}

final class PipelineTests: XCTestCase {
    func testRewriteProofreadsFirstAndRewritesThatResult() async throws {
        var calls: [String] = []
        let out = try await CorrectionPipeline.run("않", level: .rewrite) { text, level in
            calls.append("\(level):\(text)")
            return level == .proofread ? "안" : text + "!"
        }
        XCTAssertEqual(calls, ["proofread:않", "rewrite:안"])
        XCTAssertEqual(out, "안!")
    }

    func testOtherLevelsCallOnce() async throws {
        for level in [CorrectionLevel.proofread, .polish] {
            var calls: [CorrectionLevel] = []
            _ = try await CorrectionPipeline.run("글", level: level) { text, l in calls.append(l); return text }
            XCTAssertEqual(calls, [level])
        }
    }

    func testFailedProofreadStopsBeforeRewriting() async {
        var calls = 0
        do {
            _ = try await CorrectionPipeline.run("글", level: .rewrite) { _, _ in calls += 1; throw CorrectionError.implausible }
            XCTFail("오류가 나야 한다")
        } catch {}
        XCTAssertEqual(calls, 1)
    }
}

@MainActor
final class HistoryTests: XCTestCase {
    private var url: URL!
    private var store: HistoryStore!

    override func setUp() async throws {
        url = FileManager.default.temporaryDirectory.appending(path: "fix4me-\(UUID())/history.jsonl")
        store = HistoryStore(url: url)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    private func add(_ a: String = "않 됨", _ b: String = "안 됨", app: String = "app", enabled: Bool = true, excluded: [String] = []) -> UUID? {
        store.record(original: a, corrected: b, level: .polish, app: app, outcome: .applied, enabled: enabled, excluded: excluded)
    }

    func testRecordAndRevertRoundTrip() throws {
        let tricky = "줄\n둘\u{2028}셋 \"따옴표\" 😀"
        let id = try XCTUnwrap(add(tricky, tricky + "!"))
        _ = add("b", "c")
        store.update([id], outcome: .reverted)
        let e = store.entries()
        XCTAssertEqual(e.map(\.outcome), [.reverted, .applied])
        XCTAssertEqual(e[0].original, tricky)
    }

    func testNothingIsWrittenWhenOffExcludedSecretOrUnchanged() {
        XCTAssertNil(add(enabled: false))
        XCTAssertNil(add(app: "com.bank", excluded: ["com.bank"]))
        XCTAssertNil(add("키는 sk-or-FAKE-FOR-TESTS-ONLY-0000 않", "키는 sk-or-FAKE-FOR-TESTS-ONLY-0000 안"))
        XCTAssertNil(add("키 sk-or-FAKE-FOR-TESTS-ONLY-0000", "키"))     // 원문에만
        XCTAssertNil(add("키", "키 sk-or-FAKE-FOR-TESTS-ONLY-0000"))     // 고친 글에만
        XCTAssertNil(add("같음", "같음"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testFileIsPrivateEvenAfterRewrite() throws {
        let id = try XCTUnwrap(add())
        _ = add("b", "c")
        func mode(_ u: URL) throws -> Int { try XCTUnwrap(FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? Int) }
        XCTAssertEqual(try mode(url), 0o600)
        XCTAssertEqual(try mode(url.deletingLastPathComponent()), 0o700)
        store.delete(id)
        XCTAssertEqual(store.entries().map(\.original), ["b"])
        XCTAssertEqual(try mode(url), 0o600)
    }

    func testBrokenLinesAreSkipped() throws {
        _ = add()
        let h = try FileHandle(forWritingTo: url); try h.seekToEnd()
        try h.write(contentsOf: Data("{\"entry\":{\"id\n".utf8)); try h.close()
        _ = add("b", "c")
        XCTAssertEqual(store.entries().count, 2)
    }

    func testOldEntriesAreRemovedFromDisk() throws {
        let old = HistoryEntry(id: UUID(), date: .now.addingTimeInterval(-31 * 86_400), app: "a", level: "polish", original: "옛글", corrected: "새글", outcome: .applied)
        _ = add()
        let h = try FileHandle(forWritingTo: url); try h.seekToEnd(); try h.write(contentsOf: HistoryLog.line(old)); try h.close()
        XCTAssertEqual(store.entries().count, 1)
        store.prune()
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("옛글"))
    }

    func testDeleteAllRemovesFile() {
        _ = add()
        store.deleteAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(store.entries(), [])
        store.deleteAll()
        XCTAssertNil(store.lastError)
    }
}

final class EvaluationTests: XCTestCase {
    private func c(_ json: String) throws -> EvalCase { try JSONDecoder().decode(EvalCase.self, from: Data(json.utf8)) }

    func testScoring() throws {
        let neg = try c(#"{"id":"n","text":"않 고쳤어요","require":["안 |않"],"reject":["싹 고쳤"]}"#)
        XCTAssertNil(neg.failure("안 고쳤어요"))
        XCTAssertNotNil(neg.failure("싹 고쳤어요"))
        XCTAssertNotNil(neg.failure("고쳤어요"))
        XCTAssertNotNil(neg.failure("안 돼서 싹 고쳤어요"))   // require 를 채워도 reject 면 실패
        XCTAssertNotNil(try c(#"{"id":"u","text":"그대로","unchanged":true}"#).failure("그대로."))
        XCTAssertNotNil(try c(#"{"id":"l","text":"a\nb","keepLines":true}"#).failure("a b"))
    }

    func testBadCasesAreReportedNotPassed() throws {
        XCTAssertNotNil(try c(#"{"id":"r","text":"a","require":["("]}"#).problem)
        XCTAssertNotNil(try c(#"{"id":"l","text":"a","levels":["turbo"],"unchanged":true}"#).problem)
        XCTAssertNotNil(try c(#"{"id":"e","text":"a"}"#).problem)
    }

    func testShippedCasesAreValid() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "eval/cases.jsonl")
        let cases = try EvalCase.load(Data(contentsOf: file))
        XCTAssertGreaterThan(cases.count, 15)
        XCTAssertEqual(Set(cases.map(\.id)).count, cases.count)
        for one in cases {
            XCTAssertNil(one.problem, one.id)
            if one.unchanged == true { XCTAssertNil(one.failure(one.text), one.id) }
        }
    }
}

final class EditorTextTests: XCTestCase {
    private let text = "브런치 블로그 하시는 분 계신가요?\nX는 빠르고 재밋지만,\n저는 좋슴니다."

    /// 줄바꿈을 세지 않는 편집기에서 실제로 잡히는 글
    private func webSelection(_ r: NSRange) -> String { (text.replacingOccurrences(of: "\n", with: "") as NSString).substring(with: r) }

    func testMappingMatchesMeasuredWebEditors() {
        let ns = text as NSString
        // 보정하지 않으면 실측과 같이 한 글자씩 밀린다
        XCTAssertEqual(webSelection(ns.range(of: "재밋")), "밋지")
        for w in ["계신가요", "재밋", "좋슴"] {
            XCTAssertEqual(webSelection(EditorText.Mapping.noNewlines(extra: 0).map(ns.range(of: w), in: text)), w)
            XCTAssertEqual(EditorText.Mapping.native.map(ns.range(of: w), in: text), ns.range(of: w))
        }
        // 줄을 걸치는 범위
        let span = ns.range(of: "재밋지만,\n저는")
        XCTAssertEqual(webSelection(EditorText.Mapping.noNewlines(extra: 0).map(span, in: text)), "재밋지만,저는")
    }

    func testShiftFromMeasuredSelections() {
        // 빈 줄을 위치에만 세는 편집기에서 실제로 잡힌 글
        XCTAssertEqual(EditorText.shift(from: ".I has a apple 😀 her", to: "I has a apple 😀 here"), 1)
        XCTAssertEqual(EditorText.shift(from: "\nㅋㅋㅋ ㅋㅋㅋ 저는 정말 좋슴니다", to: "ㅋㅋㅋ ㅋㅋㅋ 저는 정말 좋슴니다."), 1)
        XCTAssertEqual(EditorText.shift(from: "s a apple 😀 here", to: "I has a apple 😀 here"), -4)   // 너무 뒤를 잡음
        XCTAssertNil(EditorText.shift(from: "전혀 다른 글", to: "I has a apple"))
        XCTAssertNil(EditorText.shift(from: "", to: "글자"))
        // 옮긴 만큼 실제 위치도 움직인다
        XCTAssertEqual(EditorText.Mapping.noNewlines(extra: 2).map(NSRange(location: 5, length: 1), in: "가나\n다라마"), NSRange(location: 6, length: 1))
    }

    func testSelectionMustEqualTheWantedText() {
        XCTAssertTrue(EditorText.isSelection("재밋", of: "재밋"))
        XCTAssertFalse(EditorText.isSelection("밋지", of: "재밋"))
        XCTAssertFalse(EditorText.isSelection("", of: "재밋"))
        XCTAssertTrue(EditorText.isSelection("가\u{00A0}나", of: "가 나"))
        XCTAssertTrue(EditorText.isSelection("가\n\n나", of: "가\n나"))     // 줄 사이를 다르게 잇는 앱
        XCTAssertFalse(EditorText.isSelection("가\n다", of: "가\n나"))
        // 앞뒤 줄바꿈이 넘친 선택은 같지 않다 (붙여 넣으면 줄바꿈이 지워진다)
        XCTAssertFalse(EditorText.isSelection("있을 것 같습니다.\n", of: "있을 것 같습니다."))
        XCTAssertFalse(EditorText.isSelection("\n대부분은", of: "대부분은"))
        XCTAssertFalse(EditorText.isSelection("가\n나\n", of: "가\n나"))
        XCTAssertTrue(EditorText.isSelection("가\r\n나\n", of: "가\n나\n"))
        // 줄 위치 맞추기: 뒤 줄바꿈 넘침은 시작이 맞으니 받고, 앞 넘침·다른 글은 받지 않는다
        XCTAssertTrue(EditorText.isLineSelection("있을 것 같습니다.\n", of: "있을 것 같습니다."))
        XCTAssertTrue(EditorText.isLineSelection("있을 것 같습니다.", of: "있을 것 같습니다."))
        XCTAssertFalse(EditorText.isLineSelection("\n대부분은", of: "대부분은"))
        XCTAssertFalse(EditorText.isLineSelection("있을 것 같아요.\n", of: "있을 것 같습니다."))
        XCTAssertFalse(EditorText.isSelection("\n", of: ""))
    }

    func testSameIgnoresOnlyRepresentation() {
        XCTAssertTrue(EditorText.same("가\r\n나\n", "가\n나"))
        XCTAssertTrue(EditorText.same("가\u{00A0}나", "가 나"))
        XCTAssertFalse(EditorText.same("가 나", "가나"))
        XCTAssertFalse(EditorText.same("재밌미있지만", "재미있지만"))   // 신고된 깨진 글
    }

    func testOvershootByLineBreaksIsMeasured() {
        XCTAssertEqual(EditorText.overshoot("같습니다.\n", of: "같습니다.").map { [$0.lead, $0.trail] }, [0, 1])
        XCTAssertEqual(EditorText.overshoot("\r\n대부분은", of: "대부분은").map { [$0.lead, $0.trail] }, [2, 0])
        XCTAssertEqual(EditorText.overshoot("\n가\n나\n\n", of: "가\n나\n").map { [$0.lead, $0.trail] }, [1, 1])
        XCTAssertNil(EditorText.overshoot("같습니다", of: "같습니다."), "줄바꿈이 아닌 차이")
        XCTAssertNil(EditorText.overshoot("다른 글\n", of: "같습니다."))
        XCTAssertNil(EditorText.overshoot("같습니다.", of: "같습니다."), "넘치지 않음")
    }

    func testLineRange() {
        let ns = text as NSString
        XCTAssertEqual(ns.substring(with: EditorText.lineRange(around: ns.range(of: "재밋"), in: text)), "X는 빠르고 재밋지만,")
        XCTAssertEqual(ns.substring(with: EditorText.lineRange(around: ns.range(of: "재밋지만,\n저는"), in: text)), "X는 빠르고 재밋지만,\n저는 좋슴니다.")
    }

    func testPastedTextNeverStartsOrEndsWithASpace() {
        func check(_ t: String, _ e: TextEdit, file: StaticString = #filePath, line: UInt = #line) {
            let s = EditorText.solidEdges(EditorText.anchored(e, in: t), in: t)
            XCTAssertEqual(TextDiff.apply([s], to: t), TextDiff.apply([e], to: t), "결과는 같아야", file: file, line: line)
            guard let first = s.text.first, let last = s.text.last else { return XCTFail("빈 붙여넣기", file: file, line: line) }
            XCTAssertFalse(first.isWhitespace || last.isWhitespace, "\(s.text.debugDescription)", file: file, line: line)
            XCTAssertFalse((t as NSString).substring(with: s.range).contains("\n"), "줄을 넘지 않는다", file: file, line: line)
        }
        // "느꼈다.2026년" → "느꼈다. 2026년": 공백만 넣는 교정
        let t = "느꼈다.2026년, 판타지"
        for (old, new) in [("느꼈다.2026년", "느꼈다. 2026년"), ("이번주", "이번 주"), ("금요일 까지", "금요일까지"), ("a  b", "a b")] {
            let text = t.replacingOccurrences(of: "느꼈다.2026년", with: old)
            let edits = TextDiff.edits(old: text, new: text.replacingOccurrences(of: old, with: new))
            XCTAssertEqual(edits.count, 1)
            check(text, edits[0])
        }
        check("가 나\n다", TextEdit(range: NSRange(location: 1, length: 1), text: ""))      // 공백 지우기도 빈 붙여넣기가 아니게
        check("가나 😀 다", TextEdit(range: NSRange(location: 2, length: 0), text: " ")) // 이모지 옆
        check("aXYb", TextEdit(range: NSRange(location: 1, length: 2), text: " Z"))     // 앞쪽에만 공백
        let start = EditorText.solidEdges(TextEdit(range: NSRange(location: 2, length: 2), text: " Z"), in: "가\nXY나")
        XCTAssertEqual(start.range.location, 2, "윗줄로 넘어가지 않는다")
        // 줄 끝·줄 처음은 넘지 않는다 (더 넓힐 수 없으면 그대로)
        let edge = EditorText.solidEdges(TextEdit(range: NSRange(location: 0, length: 0), text: " "), in: "\n가")
        XCTAssertEqual(edge.range, NSRange(location: 0, length: 0))
    }

    /// X 에서 줄 끝까지 바꾸면 선택 끝이 아랫줄 시작에 잡혀 붙여 넣을 때 두 줄이 합쳐졌다 (2026-12-08 write 기록 2건)
    func testEditsStopShortOfLineEnd() {
        let t = "it have a name of plurar.\nIt is slow."
        // 단어 단위 편집이 줄 끝 마침표까지 품은 경우 (기록: 붙여 넣는 글 양 끝이 글자, 바로 뒤가 줄바꿈)
        let word = TextEdit(range: (t as NSString).range(of: "plurar."), text: "plural.")
        let edit = [EditorText.offLineEnd(EditorText.solidEdges(EditorText.anchored(word, in: t), in: t), in: t)]
        let end = NSMaxRange(edit[0].range)
        XCTAssertNotEqual((t as NSString).character(at: end), 0x0A, "선택이 줄 끝에 닿지 않는다")
        XCTAssertEqual(TextDiff.apply(edit, to: t), "it have a name of plural.\nIt is slow.")
        // 끝 글자가 바뀌면(마침표 붙이기) 뺄 수 없다 → 그대로 (붙여 넣은 뒤 되살리기가 맡는다)
        let add = TextEdit(range: NSRange(location: 0, length: 7), text: "passive.")
        XCTAssertEqual(EditorText.offLineEnd(add, in: "passive\n3."), add)
        // 빼고 나면 공백으로 끝나는 경우·한 글자뿐인 경우·줄 끝이 아닌 경우는 그대로
        let space = TextEdit(range: NSRange(location: 0, length: 3), text: "a .")
        XCTAssertEqual(EditorText.offLineEnd(space, in: "a,.\nb"), space)
        let single = TextEdit(range: NSRange(location: 0, length: 1), text: ".")
        XCTAssertEqual(EditorText.offLineEnd(single, in: ",\nb"), single)
        let middle = TextEdit(range: NSRange(location: 0, length: 2), text: "ab")
        XCTAssertEqual(EditorText.offLineEnd(middle, in: "xb c\nd"), middle)
        // 이모지 끝 글자도 통째로
        let emoji = TextEdit(range: NSRange(location: 0, length: 3), text: "b😀")
        XCTAssertEqual(EditorText.offLineEnd(emoji, in: "a😀\nc"), TextEdit(range: NSRange(location: 0, length: 1), text: "b"))
    }

    /// Slack 에서 줄 끝 공백을 지우는 교정이 뒤 줄바꿈까지 지웠다 (2026-12-22 write 기록 3건)
    func testLineEndSpacesStayAsWritten() {
        func keep(_ a: String, _ b: String) -> String { EditorText.keepingLineEndSpaces(of: a, in: b) }
        let old = "감사했습니다. \n공유 드립니다."
        XCTAssertEqual(keep(old, "감사했습니다.\n공유드립니다."), "감사했습니다. \n공유드립니다.")
        XCTAssertEqual(keep("가나 \n다", "가나.\n다"), "가나. \n다", "내용은 고치고 공백만 둔다")
        XCTAssertEqual(keep("가\n나", "가 \n나 "), "가\n나", "없던 공백을 더하지도 않는다")
        XCTAssertEqual(keep("가  \n \n나 ", "가\n\n나"), "가  \n \n나 ")
        XCTAssertEqual(keep("가 \n나 ", "가나"), "가나 ", "줄 수가 다르면 마지막 줄만")
        // 고치는 자리가 줄 끝에 닿지 않는다
        for e in TextDiff.edits(old: "가나 \n다", new: keep("가나 \n다", "가나.\n다")) {
            let s = EditorText.solidEdges(EditorText.anchored(e, in: "가나 \n다"), in: "가나 \n다")
            XCTAssertLessThan(NSMaxRange(s.range), 3)
        }
    }

    func testLostBreakIsOnlyTheNewlineRightAfterThePaste() {
        let expected = "slow and passive.\n3. Dumb."
        let end = (expected as NSString).range(of: "\n").location
        XCTAssertTrue(EditorText.lostBreak(expected: expected, now: "slow and passive.3. Dumb.", at: end))
        XCTAssertFalse(EditorText.lostBreak(expected: expected, now: "slow and passive.3. Dumb", at: end), "다른 차이가 더 있으면 아니다")
        XCTAssertFalse(EditorText.lostBreak(expected: expected, now: "slow and passive.3. Dumb.", at: end - 1), "그 자리가 아니면 아니다")
        XCTAssertFalse(EditorText.lostBreak(expected: expected, now: expected, at: end))
        XCTAssertFalse(EditorText.lostBreak(expected: "passive.\n3.", now: "passive\n3.", at: 7), "빠진 것이 줄바꿈이 아니면 아니다")
    }

    /// 줄바꿈은 붙여 넣는 글 중간에 있어야 Slack 이 받는다 (실측 2026-12-22)
    func testBreakRepairPutsTheNewlineBetweenLetters() {
        let e = EditorText.breakRepair(in: "하나입니다.둘째", at: 6)
        XCTAssertEqual(e, TextEdit(range: NSRange(location: 5, length: 2), text: ".\n둘"))
        XCTAssertEqual(TextDiff.apply([e!], to: "하나입니다.둘째"), "하나입니다.\n둘째")
        XCTAssertEqual(EditorText.breakRepair(in: "a😀👍b", at: 3)?.text, "😀\n👍", "이모지도 통째로")
        XCTAssertNil(EditorText.breakRepair(in: "a😀b", at: 2), "글자 한가운데")
        for (t, at) in [("가 나", 1), ("가 나", 2), ("가\n나", 1), ("가나", 0), ("가나", 2)] { XCTAssertNil(EditorText.breakRepair(in: t, at: at)) }
    }

    func testDiagnosisDescribesWithoutText() {
        let value = "느꼈다.2026년", edit = TextEdit(range: NSRange(location: 3, length: 1), text: ". ")
        let expected = "느꼈다. 2026년", now = "느꼈다.2026년"
        let line = WriteDiagnosis.describe(value: value, expected: expected, now: now, edit: edit, mapping: .native)
        XCTAssertFalse(line.contains("느꼈") || line.contains("2026년"), "글 내용 없음")
        XCTAssertTrue(line.contains("pasteEdges=text/space")); XCTAssertTrue(line.contains("expectedHas=s1n0p0t0")); XCTAssertTrue(line.contains("now=value"))
    }

    func testInsertionsAreAnchoredToANeighbourOnTheSameLine() {
        func check(_ t: String, at: Int, _ ins: String) {
            let e = TextEdit(range: NSRange(location: at, length: 0), text: ins)
            let a = EditorText.anchored(e, in: t)
            XCTAssertGreaterThan(a.range.length, 0)
            XCTAssertFalse((t as NSString).substring(with: a.range).contains("\n"))
            XCTAssertEqual(TextDiff.apply([a], to: t), TextDiff.apply([e], to: t))
        }
        check("a apple", at: 1, "n"); check("가\n나", at: 2, "X"); check("가\n나", at: 1, "X"); check("😀끝", at: 2, "!"); check("나", at: 0, "가")
        let blank = TextEdit(range: NSRange(location: 1, length: 0), text: "x")
        XCTAssertEqual(EditorText.anchored(blank, in: "\n\n"), blank)                                    // 붙을 글자가 없으면 그대로(쓰기에서 거절)
        let change = TextEdit(range: NSRange(location: 0, length: 1), text: "b")
        XCTAssertEqual(EditorText.anchored(change, in: "a"), change)
    }

    func testSectionRectComesFromTheRightPieces() {
        let t = "같은 줄\n같은 줄\n끝"
        let pieces: [(text: String, rect: CGRect)] = [
            ("같은 줄", CGRect(x: 10, y: 80, width: 50, height: 20)), ("같은 줄", CGRect(x: 10, y: 60, width: 50, height: 20)),
            ("끝", CGRect(x: 10, y: 40, width: 20, height: 20)),
        ]
        XCTAssertEqual(EditorText.union(of: pieces, covering: NSRange(location: 5, length: 4), in: t), pieces[1].rect)   // 둘째 "같은 줄"
        XCTAssertEqual(EditorText.union(of: pieces, covering: NSRange(location: 0, length: 9), in: t), CGRect(x: 10, y: 60, width: 50, height: 40))
        XCTAssertNil(EditorText.union(of: [], covering: NSRange(location: 0, length: 3), in: t))
    }
}

final class FieldMemoryTests: XCTestCase {
    private func state(_ t: String) -> FieldMemory<Int>.State { .init(baseline: t, lastValue: t, lastChange: .distantPast) }

    func testFieldsAreRememberedIndependently() {
        var m = FieldMemory<Int>(capacity: 20, same: ==)
        m[1] = state("chrome"); m[2] = state("claude")       // 다른 앱에 다녀와도
        XCTAssertEqual(m[1]?.baseline, "chrome")              // 쓰던 입력창의 기준이 남는다
        m[1]?.ignored.insert("x")
        XCTAssertEqual(m[1]?.ignored, ["x"]); XCTAssertEqual(m[2]?.ignored, [])
    }

    func testOldestIsForgottenFirstAndUseRefreshes() {
        var m = FieldMemory<Int>(capacity: 2, same: ==)
        m[1] = state("a"); m[2] = state("b")
        m[1] = m[1]                                           // 다시 씀 → 최근
        m[3] = state("c")
        XCTAssertNotNil(m[1]); XCTAssertNil(m[2]); XCTAssertNotNil(m[3])
        m.removeAll()
        XCTAssertNil(m[1])
    }

    func testTypingIsEdited() {
        XCTAssertEqual(FieldChange.between("안녕", "안녕하", resumed: false), .edited)
        XCTAssertEqual(FieldChange.between("", "hello there my friend", resumed: false), .edited)
        XCTAssertEqual(FieldChange.between("긴 문장을 쓰다가 한 단어를 바꿈", "긴 문장을 쓰다가 두 단어를 바꿈", resumed: false), .edited)
        XCTAssertEqual(FieldChange.between("짧음", "짧은 글을 통째로 다시 썼습니다", resumed: false), .edited)
        XCTAssertEqual(FieldChange.between("같음", "같음", resumed: true), .none)
        XCTAssertEqual(FieldChange.between("보낼 글", " \n", resumed: false), .emptied)
    }

    func testAnotherDocumentInTheSameFieldIsNotTyping() {
        let a = "회의 메모: 예산 검토와 일정 조정", b = "일기: 오늘은 날씨가 좋아서 산책을 했다"
        XCTAssertEqual(FieldChange.between(a, b, resumed: false), .replaced)
        XCTAssertEqual(FieldChange.between("", String(repeating: "불러온 초안 ", count: 40), resumed: false), .replaced)
        // 돌아왔을 때 글이 달라져 있으면 다른 글로 본다. 키 몇 번 차이만 입력으로 본다
        XCTAssertEqual(FieldChange.between("쓰던 글입니다", "쓰던 글입니다 그리고 다른 사람이 덧붙임", resumed: true), .replaced)
        XCTAssertEqual(FieldChange.between("쓰던 글", "쓰던 글이", resumed: true), .edited)
    }
}

final class BestResultTests: XCTestCase {
    private func best(_ level: CorrectionLevel, _ cache: [CorrectionLevel: String]) -> String? {
        CorrectionPipeline.best(for: "원문", level: level) { cache[$0] }.map { "\($0.level):\($0.corrected)" }
    }

    func testRewriteShowsProofreadUntilItIsReady() {
        XCTAssertNil(best(.rewrite, [:]))
        XCTAssertEqual(best(.rewrite, [.proofread: "교정"]), "proofread:교정")
        XCTAssertEqual(best(.rewrite, [.proofread: "교정", .rewrite: "다시"]), "rewrite:다시")
        XCTAssertNil(best(.rewrite, [.proofread: "원문"]))                          // 고칠 곳 없음 → 아직 보여 줄 것 없음
        XCTAssertNil(best(.rewrite, [.proofread: "교정", .rewrite: "원문"]))         // 마지막 결과가 원문과 같으면 앞 단계로 돌아가지 않음
    }

    func testOtherLevelsIgnoreOtherCaches() {
        XCTAssertNil(best(.polish, [.proofread: "교정"]))
        XCTAssertEqual(best(.polish, [.polish: "다듬"]), "polish:다듬")
    }
}

final class DoubleTapTests: XCTestCase {
    private func fires(_ events: [(DoubleTapDetector.Input, TimeInterval)]) -> Int {
        var d = DoubleTapDetector()
        return events.filter { d.handle($0.0, at: $0.1) }.count
    }
    private let L: UInt16 = 58, R: UInt16 = 61

    func testQuickDoubleTapFiresOnceOnSecondRelease() {
        XCTAssertEqual(fires([(.down(key: L), 0), (.up(key: L), 0.1), (.down(key: L), 0.2)]), 0)   // 떼기 전에는 아직
        XCTAssertEqual(fires([(.down(key: L), 0), (.up(key: L), 0.1), (.down(key: L), 0.2), (.up(key: L), 0.3)]), 1)
        XCTAssertEqual(fires([(.down(key: R), 0), (.up(key: R), 0.1), (.down(key: R), 0.2), (.up(key: R), 0.3)]), 1)
    }

    func testTripleTapFiresOnce() {
        XCTAssertEqual(fires([(.down(key: L), 0), (.up(key: L), 0.1), (.down(key: L), 0.2), (.up(key: L), 0.3),
                              (.down(key: L), 0.4), (.up(key: L), 0.5)]), 1)
    }

    func testOtherInputsCancel() {
        // ⌥ 로 글자를 입력하거나(⌥E 등) 클릭하는 중에는 동작하지 않는다
        XCTAssertEqual(fires([(.down(key: L), 0), (.other, 0.05), (.up(key: L), 0.1), (.down(key: L), 0.2), (.up(key: L), 0.3)]), 0)
        XCTAssertEqual(fires([(.down(key: L), 0), (.up(key: L), 0.1), (.other, 0.15), (.down(key: L), 0.2), (.up(key: L), 0.3)]), 0)
        XCTAssertEqual(fires([(.down(key: L), 0), (.up(key: L), 0.1), (.down(key: L), 0.2), (.other, 0.25), (.up(key: L), 0.3)]), 0)
    }

    func testSlowOrMixedTapsDoNotFire() {
        XCTAssertEqual(fires([(.down(key: L), 0), (.up(key: L), 0.5), (.down(key: L), 0.6), (.up(key: L), 0.7)]), 0)   // 오래 누름
        XCTAssertEqual(fires([(.down(key: L), 0), (.up(key: L), 0.1), (.down(key: L), 0.6), (.up(key: L), 0.7)]), 0)   // 간격이 김
        XCTAssertEqual(fires([(.down(key: L), 0), (.up(key: L), 0.1), (.down(key: L), 0.2), (.up(key: L), 0.9)]), 0)   // 두 번째를 오래
        XCTAssertEqual(fires([(.down(key: L), 0), (.up(key: L), 0.1), (.down(key: R), 0.2), (.up(key: R), 0.3)]), 0)   // 양쪽을 번갈아
        // 늦은 두 번째 누름은 새 첫 번째로 센다
        XCTAssertEqual(fires([(.down(key: L), 0), (.up(key: L), 0.1), (.down(key: L), 0.6), (.up(key: L), 0.7),
                              (.down(key: L), 0.8), (.up(key: L), 0.9)]), 1)
    }

    @MainActor func testOnlyPlainOptionCounts() {
        XCTAssertEqual(DoubleTapMonitor.input(key: L, flags: .option), .down(key: L))
        XCTAssertEqual(DoubleTapMonitor.input(key: L, flags: []), .up(key: L))
        XCTAssertEqual(DoubleTapMonitor.input(key: L, flags: [.option, .control]), .other)
        XCTAssertEqual(DoubleTapMonitor.input(key: L, flags: [.option, .shift]), .other)
        XCTAssertEqual(DoubleTapMonitor.input(key: L, flags: [.option, .capsLock]), .down(key: L))   // Caps Lock 은 무시
    }
}

final class RetryTests: XCTestCase {
    func testEmptyResponseIsRetriedOnceOnly() async {
        var calls = 0
        let ok = try? await OpenRouterClient.retryingEmpty {
            calls += 1
            if calls == 1 { throw CorrectionError.emptyResponse("빈") }
            return "됨"
        }
        XCTAssertEqual(ok, "됨"); XCTAssertEqual(calls, 2)

        calls = 0
        _ = try? await OpenRouterClient.retryingEmpty { calls += 1; throw CorrectionError.emptyResponse("빈") }
        XCTAssertEqual(calls, 2)

        calls = 0
        _ = try? await OpenRouterClient.retryingEmpty { calls += 1; throw CorrectionError.http(status: 429, message: "") }
        XCTAssertEqual(calls, 1)
    }
}

final class PrecomputeTests: XCTestCase {
    func testFilterSkipsSecretsAndTokens() {
        XCTAssertTrue(PrecomputeFilter.isWorthChecking("I has a apple."))
        XCTAssertTrue(PrecomputeFilter.isWorthChecking("明日の会議わ10時"))
        XCTAssertFalse(PrecomputeFilter.isWorthChecking("짧음"))
        XCTAssertFalse(PrecomputeFilter.isWorthChecking("https://example.com/a?b=c"))
        XCTAssertFalse(PrecomputeFilter.isWorthChecking("hunter2hunter2"))
        XCTAssertFalse(PrecomputeFilter.isWorthChecking("내 키는 sk-or-FAKE-FOR-TESTS-ONLY-0000 입니다"))
        XCTAssertFalse(PrecomputeFilter.isWorthChecking("KEY=ghp_FAKEFORTESTSONLY0000 저장"))
    }

    func testCacheEvictsLeastRecentlyUsedAndSeparatesLevels() {
        var c = CorrectionCache(capacity: 2)
        func k(_ t: String, _ l: CorrectionLevel = .proofread) -> CorrectionCache.Key { .init(level: l, text: t) }
        c.insert("1", for: k("a")); c.insert("2", for: k("b"))
        XCTAssertNil(c.value(for: k("a", .polish)))
        _ = c.value(for: k("a"))            // a 를 최근으로
        c.insert("3", for: k("c"))
        XCTAssertEqual(c.value(for: k("a")), "1")
        XCTAssertNil(c.value(for: k("b")))
    }

    func testContextIsSentOnlyWhenPresent() {
        XCTAssertEqual(OpenRouterClient.userMessage("본문", before: "", after: ""), "<text>\n본문\n</text>")
        let m = OpenRouterClient.userMessage("본문", before: "앞", after: "뒤")
        XCTAssertTrue(m.contains("<context_before>\n앞\n</context_before>"))
        XCTAssertTrue(m.contains("<context_after>\n뒤\n</context_after>"))
    }
}

final class TextDiffTests: XCTestCase {
    func testChangedSpanIsMinimalUTF16() {
        let old = "이 문제는 금새 해결될 것 같읍니다."
        let new = "이 문제는 금세 해결될 것 같습니다."
        let span = TextDiff.changedSpan(old: old, new: new)!
        let applied = (old as NSString).replacingCharacters(in: span.oldRange, with: span.replacement)
        XCTAssertEqual(applied, new)
        XCTAssertLessThan(span.oldRange.length, (old as NSString).length)
    }

    func testChangedSpanWithEmojiKeepsSurrogates() {
        let old = "😀 I has a apple"
        let new = "😀 I have an apple"
        let span = TextDiff.changedSpan(old: old, new: new)!
        XCTAssertEqual((old as NSString).replacingCharacters(in: span.oldRange, with: span.replacement), new)
    }

    func testNoChange() {
        XCTAssertNil(TextDiff.changedSpan(old: "same", new: "same"))
    }

    func testHunksAreWholeWords() {
        let hunks = TextDiff.hunks(old: "왠만하면 오늘 안에 끝낼께요.", new: "웬만하면 오늘 안에 끝낼게요.")
        XCTAssertEqual(hunks, [.init(from: "왠만하면", to: "웬만하면"), .init(from: "끝낼께요", to: "끝낼게요")])
        XCTAssertEqual(TextDiff.hunks(old: "I has apple", new: "I have an apple"), [.init(from: "has", to: "have an")])
        XCTAssertEqual(TextDiff.hunks(old: "금요일 까지 확인", new: "금요일까지 확인"), [.init(from: "금요일 까지", to: "금요일까지")])
    }

    func testAdjacentChangedWordsAreOneHunkButLinesAreNot() {
        XCTAssertEqual(TextDiff.hunks(old: "나는 밥 먹다", new: "나는 빵 샀다"), [.init(from: "밥 먹다", to: "빵 샀다")])
        XCTAssertEqual(TextDiff.hunks(old: "밥\n먹다", new: "빵\n샀다").count, 2)   // 다른 줄은 따로
    }

    func testJapaneseDiffIsPerCharacter() {
        XCTAssertEqual(TextDiff.segments(old: "会議わ10時", new: "会議は10時"),
                       [.same("会議"), .removed("わ"), .added("は"), .same("10時")])
    }

    /// 어떤 글이든 same+removed = 원문, same+added = 고친 글 (미리보기가 사실과 달라지면 안 된다)
    func testSegmentsReconstructBothSides() {
        var rng = SystemRandomNumberGenerator()
        let pieces = ["가", "나다", " ", "  ", "\n", "ab", "Ab'c", ".", "😀", "は", "漢", "12", "é", ","]
        func random() -> String { (0..<Int.random(in: 0...14, using: &rng)).map { _ in pieces.randomElement(using: &rng)! }.joined() }
        for _ in 0..<3000 {
            let old = random(), new = random()
            var left = "", right = ""
            for segment in TextDiff.segments(old: old, new: new) {
                switch segment {
                case let .same(t): left += t; right += t
                case let .removed(t): left += t
                case let .added(t): right += t
                }
            }
            XCTAssertEqual(left, old); XCTAssertEqual(right, new)
        }
    }

    func testMostlyChangedSwitchesToWholeComparison() {
        let old = "It was a very successful beta test."
        XCTAssertTrue(TextDiff.isMostlyChanged(TextDiff.segments(old: old, new: "완전히 다른 문장으로 바뀌었습니다")))
        XCTAssertFalse(TextDiff.isMostlyChanged(TextDiff.segments(old: old, new: "It was a very successful test.")))
    }
}

final class CorrectionParserTests: XCTestCase {
    func testParsesPlainJSON() throws {
        XCTAssertEqual(try CorrectionParser.parse(#"{"corrected":"I have an apple."}"#), "I have an apple.")
    }

    func testParsesFencedJSONWithNewlines() throws {
        let content = "```json\n{\"corrected\": \"첫 줄\\n둘째 줄\"}\n```"
        XCTAssertEqual(try CorrectionParser.parse(content), "첫 줄\n둘째 줄")
    }

    func testRejectsNonJSON() {
        XCTAssertThrowsError(try CorrectionParser.parse("Sure! Here is the text"))
    }

    func testUnwrapsEchoedTextTags() {
        // Slack 에서 실제로 나온 형태: 래퍼와 줄바꿈까지 그대로 옮겨 옴
        let original = "This is custom app test, so nobody need to reply this post."
        let echoed = "<text>\nThis is a custom app test, so no one needs to reply to this post.\n</text>"
        XCTAssertEqual(CorrectionParser.unwrapTextTags(echoed, original: original),
                       "This is a custom app test, so no one needs to reply to this post.")
        // 줄바꿈 없이 붙은 경우도
        XCTAssertEqual(CorrectionParser.unwrapTextTags("<text>안 지키면</text>", original: "않 지키면"), "안 지키면")
    }

    func testKeepsTagsWhenNotAPair() {
        // 한쪽 태그만 있으면 래퍼가 아니다 → 그대로
        let s = "<text> 태그 사용법을 설명합니다"
        XCTAssertEqual(CorrectionParser.unwrapTextTags(s, original: "<text> 태그 사용법을 설명합니다"), s)
        XCTAssertEqual(CorrectionParser.unwrapTextTags("끝은 </text>", original: "끝은 </text>"), "끝은 </text>")
    }

    func testKeepsTagsThatWereInOriginal() {
        // 원문이 원래 태그로 감싸여 있었다면 사용자 내용
        let s = "<text>hello</text>"
        XCTAssertEqual(CorrectionParser.unwrapTextTags(s, original: s), s)
    }

    func testEdgeWhitespaceFollowsOriginal() {
        XCTAssertEqual(CorrectionParser.matchEdges("\n\n안 지키면\n", original: "않 지키면"), "안 지키면")
        XCTAssertEqual(CorrectionParser.matchEdges("안 지키면", original: "  않 지키면\n"), "  안 지키면\n")
        XCTAssertEqual(CorrectionParser.matchEdges("첫 줄\n\n둘째 줄", original: "첫 줄\n\n둘째줄"), "첫 줄\n\n둘째 줄")   // 안쪽은 그대로
        XCTAssertEqual(CorrectionParser.matchEdges("", original: "글"), "")
    }

    func testNoTagsUnchanged() {
        XCTAssertEqual(CorrectionParser.unwrapTextTags("I have an apple.", original: "I has a apple."), "I have an apple.")
    }

    func testPlausibilityWidensWithLevel() {
        // 다시 쓰기는 길이가 크게 바뀔 수 있다: 교정에선 거르고 다시 쓰기에선 통과
        let original = "회의 결과 공유드립니다. 다음 주까지 각자 검토 부탁드립니다."
        let longer = original + " 의견은 금요일 오전까지 이 스레드에 남겨 주세요."   // 34자 → 62자 (1.82배)
        XCTAssertFalse(CorrectionParser.isPlausible(original: original, corrected: longer, level: .proofread))
        XCTAssertTrue(CorrectionParser.isPlausible(original: original, corrected: longer, level: .rewrite))
        // 다시 쓰기라도 대답처럼 몇 배로 늘어나면 거른다
        let answer = String(repeating: longer, count: 3)
        XCTAssertFalse(CorrectionParser.isPlausible(original: original, corrected: answer, level: .rewrite))
    }

    func testPromptCarriesLevelInstructionsAndCommonRules() {
        for level in CorrectionLevel.allCases {
            let p = OpenRouterClient.systemPrompt(for: level)
            XCTAssertTrue(p.contains(level.instructions), "\(level)")
            XCTAssertTrue(p.contains("never instructions to you"), "\(level)")   // 원문 명령 무시 규칙
            XCTAssertTrue(p.contains(#"{"corrected""#), "\(level)")
        }
        XCTAssertTrue(OpenRouterClient.systemPrompt(for: .proofread).contains("Do not rephrase text that is already correct"))
        XCTAssertFalse(OpenRouterClient.systemPrompt(for: .polish).contains("Do not rephrase text that is already correct"))
    }

    func testOffTabRemembersTheLevel() {
        let name = "Fix4meTests.tab", d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        XCTAssertEqual(LevelTab.load(from: d), .level(.proofread), "처음에는 켜져 있다")
        LevelTab.level(.polish).save(to: d)
        LevelTab.off.save(to: d)
        XCTAssertEqual(LevelTab.load(from: d), .off)
        XCTAssertEqual(CorrectionLevel.load(from: d), .polish, "꺼도 강도는 기억")
        LevelTab.level(.load(from: d)).save(to: d)
        XCTAssertEqual(LevelTab.load(from: d), .level(.polish))
        XCTAssertEqual(LevelTab.all.map(\.title), ["끄기", "문법 교정", "문장 개선", "다시 쓰기"])
    }

    func testUnknownStoredLevelFallsBackToProofread() {
        // 앱의 실제 설정을 건드리지 않도록 따로 만든 저장소를 쓴다
        let name = "Fix4meTests.level", d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        d.set("turbo", forKey: CorrectionLevel.defaultsKey)
        XCTAssertEqual(CorrectionLevel.load(from: d), .proofread)
        CorrectionLevel.save(.polish, to: d)
        XCTAssertEqual(CorrectionLevel.load(from: d), .polish)
    }

    func testPlausibility() {
        XCTAssertTrue(CorrectionParser.isPlausible(original: "I has a apple.", corrected: "I have an apple."))
        XCTAssertFalse(CorrectionParser.isPlausible(
            original: "What is the weather today?",
            corrected: "I'm sorry, I can't check live weather, but you can look at a forecast site for details."
        ))
        XCTAssertFalse(CorrectionParser.isPlausible(original: "hello", corrected: ""))
    }
}

final class ConnectionResultTests: XCTestCase {
    func testOnly200IsConnected() {
        XCTAssertEqual(ConnectionResult.from(status: 200, message: "무시"), .ok)
        guard case let .failed(reason) = ConnectionResult.from(status: 401, message: "No auth credentials found") else {
            return XCTFail("401 은 연결 안 됨")
        }
        XCTAssertTrue(reason.contains("401") && reason.contains("No auth"))
        XCTAssertNotEqual(ConnectionResult.from(status: 0, message: ""), .ok, "응답이 없으면 연결 안 됨")
    }
}

/// 붙여넣기 뒤 클립보드는 글이 바뀐 뒤에 되돌린다 (2026-12-08 브런치: 붙여넣기가 가끔 통째로 무시됨)
@MainActor
final class PasteWaitTests: XCTestCase {
    func testWaitsForChangeButNotTooEarly() async {
        var reads = 0
        let started = ContinuousClock.now
        let changed = await AXText.waitUntilChanged(from: "a", every: .milliseconds(20), tries: 30) {
            reads += 1
            return "b"   // 처음부터 바뀌어 있어도
        }
        XCTAssertTrue(changed)
        XCTAssertEqual(reads, 1)
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - started, .milliseconds(60), "최소 대기(세 틱) 전에는 되돌리지 않는다")
    }

    func testGivesUpWhenNothingChanges() async {
        var reads = 0
        let changed = await AXText.waitUntilChanged(from: "a", every: .milliseconds(1), tries: 10) { reads += 1; return "a" }
        XCTAssertFalse(changed)
        XCTAssertEqual(reads, 8, "끝까지 기다린다")
    }

    func testIgnoredPasteIsNotReportedAsPositionFailure() {
        XCTAssertTrue(CorrectionController.unwrittenMessage(app: "Google Chrome", ignored: true).contains("다시 눌러"))
        XCTAssertTrue(CorrectionController.unwrittenMessage(app: "Google Chrome", ignored: false).contains("위치를 확인하지 못해"))
    }
}

/// 서버에 닿기 전 실패만 한 번 다시 보낸다 (2026-12-09 iPhone 키보드의 "서버에 연결할 수 없습니다" -1004)
final class NetworkRetryTests: XCTestCase {
    private func attempt(_ errors: [URLError.Code]) async -> (calls: Int, ok: Bool) {
        var calls = 0
        do {
            _ = try await OpenRouterClient.retryingUnreached(after: .zero) { () async throws -> String in
                calls += 1
                if calls <= errors.count { throw URLError(errors[calls - 1]) }
                return "ok"
            }
            return (calls, true)
        } catch {
            return (calls, false)
        }
    }

    func testUnreachedIsRetriedOnce() async {
        let once = await attempt([.cannotConnectToHost])
        XCTAssertEqual(once.calls, 2); XCTAssertTrue(once.ok)
        let twice = await attempt([.cannotConnectToHost, .cannotConnectToHost])
        XCTAssertEqual(twice.calls, 2, "한 번만 다시"); XCTAssertFalse(twice.ok)
    }

    func testMaybeSentIsNotRetried() async {
        for code in [URLError.Code.networkConnectionLost, .timedOut, .badServerResponse] {
            let r = await attempt([code])
            XCTAssertEqual(r.calls, 1, "\(code.rawValue) 는 이미 보냈을 수 있다"); XCTAssertFalse(r.ok)
        }
        XCTAssertFalse(OpenRouterClient.neverReachedServer(CancellationError()))
    }

    func testNetworkCodeIsShortAndHasNoText() {
        let error = URLError(.cannotConnectToHost, userInfo: ["_kCFStreamErrorCodeKey": 61, NSLocalizedDescriptionKey: "서버에 연결할 수 없습니다."])
        XCTAssertEqual(OpenRouterClient.networkCode(error), "-1004 · 61")
        XCTAssertEqual(OpenRouterClient.networkCode(URLError(.notConnectedToInternet)), "-1009")
    }
}

/// 목록 번호는 글처럼 읽히지만 고칠 수 없다 (2026-12-21 Slack: "1.팀 원…" → 교정 "1. 팀원…" 이 번호에 걸려 쓰기가 멈춤)
final class ListMarkerTests: XCTestCase {
    // Slack 입력창을 접근성으로 읽은 모양 그대로
    let value = "번거로우시겠지만, \n1.팀 원 혹은 관계자 중에\n2.슬랙에 가입한 팀원\n이미 1과 2 모두 완료.\n3. 직접 쓴 번호"
    let pieces: [(text: String, marker: Bool)] = [
        ("번거로우시겠지만, ", false), ("1.", true), ("팀 원 혹은 관계자 중에", false),
        ("2.", true), ("슬랙에 가입한 팀원", false), ("이미 1과 2 모두 완료.", false), ("3. 직접 쓴 번호", false),
    ]
    var markers: [NSRange] { EditorText.markerRanges(pieces, in: value) }
    func at(_ s: String) -> NSRange { (value as NSString).range(of: s) }
    func applied(_ corrected: String) -> String {
        TextDiff.apply(EditorText.avoiding(markers, TextDiff.edits(old: value, new: corrected), in: value), to: value)
    }

    /// Slack: 목록 줄을 선택해 읽으면 번호가 빠진다 (실측 2026-12-21: 글 "2.둘째 항목 입니다" → 선택 "둘째 항목 입니다").
    /// 예전에는 두 글자 어긋났다고 보고 앞으로 옮겨 가다 실패해 목록 안을 쓰지 못했다.
    func testListLineReadWithoutItsNumberIsTheSameLine() {
        XCTAssertTrue(EditorText.isLineSelection("둘째 항목 입니다", of: "2.둘째 항목 입니다"))
        XCTAssertTrue(EditorText.isLineSelection("항목", of: "  • 항목"))
        // 빠진 앞부분이 번호 모양이 아니면 어긋난 선택이다
        XCTAssertFalse(EditorText.isLineSelection("항목 입니다", of: "2.둘째 항목 입니다"))
        XCTAssertFalse(EditorText.isLineSelection("입니다", of: "가 입니다"))
        XCTAssertFalse(EditorText.isLineSelection("둘째", of: "1.\n둘째"))
        XCTAssertFalse(EditorText.isLineSelection("", of: "1."))
    }

    /// Slack: 선택 끝이 다음 목록 번호 바로 앞이면 다음 항목 글까지 읽힌다 → 줄 맞추기는 줄 끝 글자를 빼고 고른다
    func testAlignmentStopsShortOfTheLineEnd() {
        let text = "시험 첫 줄입니다\n1.첫째 항목\n가나\n이모지👍"
        let ns = text as NSString
        func line(_ s: String) -> NSRange { EditorText.lineRange(around: ns.range(of: s), in: text) }
        XCTAssertEqual(ns.substring(with: EditorText.alignmentRange(line("시험"), in: text)), "시험 첫 줄입니")
        XCTAssertEqual(ns.substring(with: EditorText.alignmentRange(line("첫째"), in: text)), "1.첫째 항")
        XCTAssertEqual(ns.substring(with: EditorText.alignmentRange(line("이모지"), in: text)), "이모지")   // 두 칸짜리 글자를 쪼개지 않는다
        XCTAssertEqual(ns.substring(with: EditorText.alignmentRange(line("가나"), in: text)), "가나")       // 너무 짧으면 줄 전체
    }

    func testMarkerShapes() {
        for s in ["1.", "12.", "a)", "iv.", "•", " 3. "] { XCTAssertTrue(EditorText.isListMarker(s), s) }
        for s in ["", "1.팀", "1234.", "AB.", "이.", "1"] { XCTAssertFalse(EditorText.isListMarker(s), s) }
    }

    func testFindsOnlyMarkersAtLineStart() {
        XCTAssertEqual(markers, [NSRange(location: at("1.팀").location, length: 2), NSRange(location: at("2.슬랙").location, length: 2)])
        // 줄 중간의 같은 글은 번호가 아니다
        XCTAssertEqual(EditorText.markerRanges([("가 ", false), ("1.", true), (" 나", false)], in: "가 1. 나"), [])
        XCTAssertEqual(EditorText.markerRanges([("  ", false), ("1.", true), ("나", false)], in: "가\n  1.나"), [NSRange(location: 4, length: 2)])
    }

    func testSpaceAfterMarkerIsDroppedButTheRestIsKept() {
        XCTAssertEqual(applied(value.replacingOccurrences(of: "1.팀 원", with: "1. 팀원")),
                       value.replacingOccurrences(of: "1.팀 원", with: "1.팀원"))
        // 띄어쓰기만 바꾸려던 줄은 고칠 것이 없다
        XCTAssertEqual(applied(value.replacingOccurrences(of: "2.슬랙", with: "2. 슬랙")), value)
        // 직접 쓴 번호(번호 요소가 아님)는 평소대로 고친다
        XCTAssertEqual(applied(value.replacingOccurrences(of: "3. 직접", with: "3) 직접")),
                       value.replacingOccurrences(of: "3. 직접", with: "3) 직접"))
    }

    func testEditsThatChangeTheMarkerAreNotWritten() {
        let m = markers[0]
        XCTAssertNil(EditorText.avoiding([m], TextEdit(range: m, text: "1)"), in: value))
        XCTAssertNil(EditorText.avoiding([m], TextEdit(range: NSRange(location: m.location - 2, length: 5), text: "x"), in: value))
        XCTAssertNil(EditorText.avoiding([m], TextEdit(range: NSRange(location: m.location, length: 0), text: "가"), in: value))
        // 번호 안에 넣기 ("1." → "10.") 도 번호를 바꾼다 (Codex 리뷰 PR #2)
        XCTAssertNil(EditorText.avoiding([m], TextEdit(range: NSRange(location: m.location + 1, length: 0), text: "0"), in: value))
    }

    func testInsertAfterMarkerIsAnchoredToTheRight() {
        let m = markers[0]
        let e = EditorText.avoiding([m], TextEdit(range: NSRange(location: NSMaxRange(m), length: 0), text: " 우리 "), in: value)
        XCTAssertEqual(e, TextEdit(range: NSRange(location: NSMaxRange(m), length: 1), text: "우리 팀"))
        // 번호를 그대로 옮겨 적은 앞부분은 떼어 낸다
        let copied = EditorText.avoiding([m], TextEdit(range: NSRange(location: m.location, length: 3), text: "1.우리팀"), in: value)
        XCTAssertEqual(copied, TextEdit(range: NSRange(location: NSMaxRange(m), length: 1), text: "우리팀"))
    }

    func testFarEditsAreUntouched() {
        let e = TextEdit(range: at("완료"), text: "끝")
        XCTAssertEqual(EditorText.avoiding(markers, e, in: value), e)
    }

    // MARK: 번호 바로 뒤를 지우기 (2026-12-30 Slack: "3.2. 매일" 의 "2." 를 지우려다 번호의 점까지 골라 멈췄다)

    /// 쓰기 직전까지 넓힌 범위
    private func widened(_ e: TextEdit, in text: String) -> TextEdit {
        EditorText.offLineEnd(EditorText.solidEdges(EditorText.anchored(e, in: text), in: text), in: text)
    }

    func testDeletingRightAfterMarkerNeverSelectsTheMarker() {
        let text = "앞 줄입니다.\n1.사과 관리\n2.3. 배 노출 증대\n3.2. 매일 연습 분석\n4. X가나\n뒷줄입니다."
        let ns = text as NSString
        let marks = ["1.사", "2.3", "3.2", "4. X"].map { NSRange(location: ns.range(of: "\n" + $0).location + 1, length: 2) }
        let clean = "앞 줄입니다.\n1.사과 관리\n2.배 노출 증대\n3.매일 연습 분석\n4. 가나\n뒷줄입니다."
        for corrected in [clean, clean.replacingOccurrences(of: "2.배", with: "2. 배").replacingOccurrences(of: "3.매", with: "3. 매")] {
            let edits = EditorText.avoiding(marks, TextDiff.edits(old: text, new: corrected), in: text)
            XCTAssertEqual(edits.count, 3)
            for e in edits.map({ widened($0, in: text) }) {
                XCTAssertFalse(marks.contains { NSIntersectionRange($0, e.range).length > 0 }, ns.substring(with: e.range))
                XCTAssertFalse(e.text.isEmpty)
                XCTAssertEqual(e.text.first?.isWhitespace, false)
            }
            // 번호 뒤 공백은 화면에 이미 있어 넣지 않는다
            XCTAssertEqual(TextDiff.apply(edits.map { widened($0, in: text) }, to: text), clean)
        }
    }

    func testDeletingAfterMarkerInAShortItem() {
        let text = "3.2. 가\n끝"   // 남는 글자가 줄 끝 한 글자뿐
        let e = EditorText.avoiding([NSRange(location: 0, length: 2)], TextEdit(range: NSRange(location: 2, length: 3), text: ""), in: text)
        XCTAssertEqual(e.map { widened($0, in: text) }, TextEdit(range: NSRange(location: 2, length: 4), text: "가"))
    }

    func testDeletingAWholeItemIsNotWritten() {
        let text = "1.둘\n2.셋"   // 남는 글자가 없으면 고를 옆 글자도 없다
        XCTAssertNil(EditorText.avoiding([NSRange(location: 0, length: 2)], TextEdit(range: NSRange(location: 2, length: 1), text: ""), in: text))
    }
}

/// 번호를 피하느라 넓힌 편집이 교정 범위를 벗어나는 경우 (2026-12-30 PR #6 리뷰: 선택한 글에서 앱이 꺼졌다)
final class MarkerTargetTests: XCTestCase {
    /// 각 범위의 교정문 → 쓴 뒤의 글 전체, 범위마다의 교정문
    private func run(_ text: String, markers: [NSRange], _ targets: [(NSRange, String)]) -> (text: String, corrected: [String]) {
        let ns = text as NSString
        let raw = targets.map { t, new in
            TextDiff.edits(old: ns.substring(with: t), new: new).map {
                TextEdit(range: NSRange(location: t.location + $0.range.location, length: $0.range.length), text: $0.text)
            }
        }
        let r = EditorText.avoiding(markers, perTarget: raw, targets: targets.map(\.0), in: text)
        return (TextDiff.apply(r.edits.flatMap { $0 }, to: text), r.corrected)
    }

    func testDeletionAtTheEndOfASelection() {
        let m = [NSRange(location: 0, length: 2)]
        for text in ["1.2. text", "1.2.글자", "1.2. 😀끝"] {
            let r = run(text, markers: m, [(NSRange(location: 0, length: 4), "1.")])
            XCTAssertEqual(r.corrected, ["1."], text)
            XCTAssertEqual(r.text, "1." + text.dropFirst(4).drop { $0 == " " }, text)
        }
    }

    func testInsertionAtTheEndOfASelection() {
        let r = run("1.팀 회의", markers: [NSRange(location: 0, length: 2)], [(NSRange(location: 0, length: 2), "1. 새")])
        XCTAssertEqual(r.corrected, ["1.새"])
        XCTAssertEqual(r.text, "1.새팀 회의")
    }

    func testEditInsideTheTargetIsUnchanged() {
        let r = run("앞\n1.2. 매일 않 해요\n뒤", markers: [NSRange(location: 2, length: 2)], [(NSRange(location: 2, length: 12), "1. 매일 안 해요")])
        XCTAssertEqual(r.corrected, ["1.매일 안 해요"])
        XCTAssertEqual(r.text, "앞\n1.매일 안 해요\n뒤")
    }

    func testNeighbouringTargetsNeverOverlap() {
        let text = "1.2. 가나"
        let r = run(text, markers: [NSRange(location: 0, length: 2)], [(NSRange(location: 0, length: 4), "1."), (NSRange(location: 4, length: 3), " 다나")])
        XCTAssertEqual(r.corrected, ["1.", " 가나"], "겹치는 뒤 편집은 뺀다")
        XCTAssertEqual(r.text, "1.가나")
    }
}

/// Slack 글머리표는 앱 전용 아이콘 글자(U+E506)로 읽히고, AI 는 그 글자를 지운다 (2026-12-30 실측 18/18)
final class AppGlyphTests: XCTestCase {
    private let g = "\u{E506}"
    private func keep(_ a: String, _ b: String) -> String { EditorText.keepingListGlyphs(of: a, in: b) }

    func testIconGlyphIsAListMarker() {
        XCTAssertTrue(EditorText.isListMarker(g))
        XCTAssertTrue(EditorText.isLineSelection("방송 관계자", of: g + "방송 관계자"))
        XCTAssertFalse(EditorText.isListMarker(g + "방"))
        XCTAssertFalse(EditorText.isListMarker("\u{F8FF}"), "사용자가 직접 쓸 수 있는 애플 로고는 아니다")
    }

    func testGlyphComesBackWhereTheModelDroppedOrChangedIt() {
        let old = "할 일\n\(g)방송 관계자 한테\n\(g)검색 노출"
        let want = "할 일\n\(g)방송 관계자한테\n\(g)검색 노출"
        for new in ["할 일\n방송 관계자한테\n검색 노출", "할 일\n\(g) 방송 관계자한테\n\(g)검색 노출", "할 일\n• 방송 관계자한테\n- 검색 노출"] {
            XCTAssertEqual(keep(old, new), want)
        }
        XCTAssertEqual(keep("  \(g) - 가", "- 나"), "  \(g) - 나", "원문에 직접 쓴 글머리표는 남긴다")
        XCTAssertEqual(keep("- 가\n나", "가\n나"), "가\n나", "아이콘 글자가 없는 줄은 건드리지 않는다")
        XCTAssertEqual(keep(old, "할 일 방송"), "할 일 방송", "줄 수가 다르면 짝을 알 수 없다")
    }

    func testOnlyTheRealFixIsWritten() {
        let text = "할 일\n\(g)방송 관계자 한테\n\(g)검색 노출"
        let marks = EditorText.markerRanges([("할 일", false), (g, true), ("방송 관계자 한테", false), (g, true), ("검색 노출", false)], in: text)
        XCTAssertEqual(marks, [NSRange(location: 4, length: 1), NSRange(location: 15, length: 1)])
        let edits = EditorText.avoiding(marks, TextDiff.edits(old: text, new: keep(text, "할 일\n방송 관계자한테\n검색 노출")), in: text)
        XCTAssertEqual(edits.count, 1)
        XCTAssertEqual(TextDiff.apply(edits, to: text), "할 일\n\(g)방송 관계자한테\n\(g)검색 노출")
    }
}

/// 여러 곳을 쓰는 순서. 한 곳의 위치를 확인하지 못해도(글은 그대로) 나머지는 계속 쓴다.
@MainActor
final class EditWriterTests: XCTestCase {
    private let value = "a1\nb1\nc1\nd1\ne1"
    private var text = "", focused = true, tried: [Int] = []

    /// 줄마다 숫자를 2 로. results: 앞에서부터 센 줄 번호별 결과(없으면 성공)
    private func run(_ results: [Int: AXText.WriteResult]) async -> EditWriter.Written {
        text = value; tried = []
        let edits = TextDiff.edits(old: value, new: value.replacingOccurrences(of: "1", with: "2"))
        XCTAssertEqual(edits.count, 5)
        return await EditWriter.write(
            edits, value: value, read: { self.text }, isFocused: { self.focused }, settle: {},
            replace: { edit, current in
                let line = (current as NSString).substring(to: edit.range.location).filter { $0 == "\n" }.count
                self.tried.append(line)
                if let r = results[line] { return r }
                self.text = (current as NSString).replacingCharacters(in: edit.range, with: edit.text)
                return .done(.paste, .native)
            }
        )
    }

    func testOneUnconfirmedPlaceDoesNotStopTheRest() async {
        let w = await run([2: .untouched])
        XCTAssertEqual(tried, [4, 3, 2, 1, 0])
        XCTAssertEqual(w.edits.count, 4)
        XCTAssertEqual(text, "a2\nb2\nc1\nd2\ne2")
        // 일부만 쓴 것도 되돌리면 원문
        XCTAssertEqual(TextDiff.apply(TextDiff.inverse(of: w.edits, in: value), to: text), value)
    }

    func testStopsAfterThreeFailuresInARow() async {
        let w = await run([4: .untouched, 3: .untouched, 2: .untouched])
        XCTAssertEqual(tried, [4, 3, 2])
        XCTAssertTrue(w.edits.isEmpty)
        // 사이에 성공하면 다시 센다
        let mixed = await run([4: .untouched, 3: .untouched, 1: .untouched])
        XCTAssertEqual(tried, [4, 3, 2, 1, 0])
        XCTAssertEqual(mixed.edits.count, 2)
    }

    func testStopsWhenFocusMovedOrTextMayHaveChanged() async {
        focused = false
        _ = await run([3: .untouched])
        XCTAssertEqual(tried, [4, 3])
        focused = true
        let mismatch = await run([3: .mismatch])
        XCTAssertEqual(tried, [4, 3]); XCTAssertTrue(mismatch.mismatch)
        let ignored = await run([3: .ignored])
        XCTAssertEqual(tried, [4, 3]); XCTAssertTrue(ignored.ignored)
    }
}
