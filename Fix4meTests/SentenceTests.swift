import XCTest
@testable import Fix4me

final class SentencesTests: XCTestCase {
    private func parts(_ text: String) -> [String] {
        Sentences.split(text).map { (text as NSString).substring(with: $0.range) }
    }

    func testSplitsKoreanEnglishJapaneseAndKeepsTheTail() {
        let text = "이건 않 돼요. She dont know! 会議わ10時です。그리고 아직 쓰는 중"
        XCTAssertEqual(parts(text), ["이건 않 돼요.", "She dont know!", "会議わ10時です。", "그리고 아직 쓰는 중"])
        XCTAssertEqual(Sentences.split(text).map(\.isComplete), [true, true, true, false])
    }

    func testNumbersLinksEllipsisAndQuotesDoNotSplit() {
        XCTAssertEqual(parts("가격은 3.5배예요 example.com/a.b 확인... 그렇죠?\" 네"), ["가격은 3.5배예요 example.com/a.b 확인...", "그렇죠?\"", "네"])
    }

    func testNewlinesEndSentencesAndSeparatorsStay() {
        let text = "  첫 줄 인사\n\n둘째 줄.  셋째\n"
        XCTAssertEqual(parts(text), ["첫 줄 인사", "둘째 줄.", "셋째"])
        XCTAssertEqual(Sentences.split(text).map(\.isComplete), [true, true, true])
    }

    func testEmojiOffsetsAreUTF16() {
        let text = "좋아요 😀👨‍👩‍👧. 다음 문장"
        XCTAssertEqual(parts(text), ["좋아요 😀👨‍👩‍👧.", "다음 문장"])
    }

    func testRandomTextsSplitIntoTrimmedOrderedPieces() {
        var rng = SystemRandomNumberGenerator()
        let words = ["않 ", "안녕", "문장입니다. ", "\n", "\n\n", "ok ", "会議わ", "。", "3.5 ", "! ", "…", "😀", "\"끝.\" ", "  "]
        for _ in 0..<2000 {
            let text = (0..<Int.random(in: 0...14, using: &rng)).map { _ in words.randomElement(using: &rng)! }.joined()
            let pieces = Sentences.split(text)
            // 조각은 겹치지 않고 순서대로, 조각 밖은 공백뿐
            var end = 0
            for p in pieces { XCTAssertGreaterThanOrEqual(p.range.location, end); end = NSMaxRange(p.range) }
            let rest = NSMutableString(string: text)
            for p in pieces.reversed() { rest.replaceCharacters(in: p.range, with: "") }
            XCTAssertTrue((rest as String).allSatisfy(\.isWhitespace), text.debugDescription)
            for p in parts(text) { XCTAssertEqual(p, p.trimmingCharacters(in: .whitespacesAndNewlines)); XCTAssertFalse(p.isEmpty) }
        }
    }

    func testSmallEditsOfACorrectedSentenceAreRecognised() {
        XCTAssertTrue(Sentences.isEdit("이건 안 돼요, 정말로.", of: "이건 안 돼요."))
        XCTAssertTrue(Sentences.isEdit("I can't go tomorrow!", of: "I can't go tomorrow."))
        XCTAssertFalse(Sentences.isEdit("내일 회의는 취소예요.", of: "이건 안 돼요."))
        XCTAssertFalse(Sentences.isEdit("네.", of: "네!"), "짧은 문장은 같은 문장일 때만")
    }
}

final class AppRestTests: XCTestCase {
    func testRestsAfterLimitAndWakesOnUse() {
        var r = AppRest()
        r.sent("slack", count: AppRest.limit - 1)
        XCTAssertFalse(r.isResting("slack"))
        r.sent("slack", count: 1)
        XCTAssertTrue(r.isResting("slack")); XCTAssertFalse(r.isResting("line"))
        r.used("slack")
        XCTAssertFalse(r.isResting("slack"))
    }
}

@MainActor
final class SentenceServiceTests: XCTestCase {
    private var calls: [(String, CorrectionLevel)] = []
    private var on = true

    private func service() -> CorrectionService {
        CorrectionService(call: { [unowned self] text, level, _, _ in
            calls.append((text, level))
            return text.replacingOccurrences(of: "않 ", with: "안 ").replacingOccurrences(of: "이번주", with: "이번 주")
        }, dictionary: { [] }, isOn: { [unowned self] in on })
    }

    func testSectionGoesWholeOnce() async throws {
        let s = service()
        let out = try await s.correctSection("이건 않 돼요. 이번주에 봐요.", level: .polish, before: "")
        XCTAssertEqual(out, "이건 안 돼요. 이번 주에 봐요.")
        XCTAssertEqual(calls.map(\.0), ["이건 않 돼요. 이번주에 봐요."], "문장별로 쪼개지 않는다")
        _ = try await s.correctSection("이건 않 돼요. 이번주에 봐요.", level: .polish, before: "")
        XCTAssertEqual(calls.count, 1, "같은 글은 기억에서")
    }

    func testModelCannotRemoveLineEndSpaces() async throws {
        let s = CorrectionService(call: { _, _, _, _ in "이건 안 돼요.\n다음에 봐요." }, dictionary: { [] }, isOn: { true })
        let old = "이건 않 돼요. \n다음에 봐요."
        let out = try await s.correct(old, level: .polish, before: "")
        XCTAssertEqual(out, "이건 안 돼요. \n다음에 봐요.")
        XCTAssertEqual(s.cached(old, level: .polish), out, "미리보기도 같은 결과를 쓴다")
    }

    func testListGlyphsStayInTheResult() async throws {
        let s = CorrectionService(call: { _, _, _, _ in "방송 관계자한테\n검색 노출" }, dictionary: { [] }, isOn: { true })
        let old = "\u{E506}방송 관계자 한테\n\u{E506}검색 노출"
        let out = try await s.correct(old, level: .polish, before: "")
        XCTAssertEqual(out, "\u{E506}방송 관계자한테\n\u{E506}검색 노출")
        XCTAssertEqual(s.cached(old, level: .polish), out)
    }

    func testUnitsSkipLockedSentences() {
        let section = "고친 문장입니다. 새 문장 않 써요. 또 하나. 고친 둘째. 끝 조각"
        let locked: (String) -> Bool = { ["고친 문장입니다.", "고친 둘째."].contains($0) }
        let ns = section as NSString
        let units = CorrectionService.units(of: section, locked: locked)
        XCTAssertEqual(units.map { ns.substring(with: $0.range) }, ["새 문장 않 써요. 또 하나.", "끝 조각"])
        XCTAssertEqual(units.map(\.isComplete), [true, false])
        let text = "  처음 쓰는 글. 두 문장 "
        let whole = CorrectionService.units(of: text, locked: { _ in false })
        XCTAssertEqual(whole.map(\.range), [NSRange(location: 0, length: (text as NSString).length)], "잠근 게 없으면 통째")
        XCTAssertEqual(whole.map(\.isComplete), [false])
        XCTAssertTrue(CorrectionService.units(of: "고친 문장입니다.", locked: locked).isEmpty)
    }

    func testSectionIsReadyWhenEveryOpenUnitIsAndLockedTextStays() async throws {
        let s = service()
        let section = "고친 문장 않 바꿈. 새 문장 않 써요."
        let locked: (String) -> Bool = { $0 == "고친 문장 않 바꿈." }
        XCTAssertNil(s.cachedSection(section, level: .polish, locked: locked))
        _ = try await s.correct("새 문장 않 써요.", level: .polish, before: "")
        XCTAssertEqual(s.cachedSection(section, level: .polish, locked: locked), "고친 문장 않 바꿈. 새 문장 안 써요.")
        XCTAssertEqual(s.cachedSection("짧음. 고친 문장 않 바꿈.", level: .polish, locked: locked), "짧음. 고친 문장 않 바꿈.", "짧은 덩어리는 그대로")
    }

    /// 어긋나게 들어간 글은 통째로 잠긴다 → 단축키가 "준비된 결과(= 원문)"로 보면 늘 "고칠 곳 없음"이었다
    func testShortcutResendsWhenEverySentenceIsLocked() {
        let s = service()
        let section = "고친 문장 않 바꿈. 또 고친 문장."
        let all: (String) -> Bool = { _ in true }
        XCTAssertEqual(s.cachedSection(section, level: .polish, locked: all), section, "미리 교정에는 그대로 '준비됨'")
        XCTAssertNil(s.readySection(section, level: .polish, locked: all), "단축키는 새로 보낸다")
        let some: (String) -> Bool = { $0 == "고친 문장 않 바꿈." }
        XCTAssertEqual(s.readySection("고친 문장 않 바꿈. 짧음.", level: .polish, locked: some), "고친 문장 않 바꿈. 짧음.",
                       "열린 덩어리가 있으면 예전과 같다")
    }

    func testRewriteGoesWholeAndOffSendsNothing() async throws {
        let s = service()
        _ = try await s.correctSection("첫 문장. 둘째 문장.", level: .rewrite, before: "")
        XCTAssertEqual(calls.map(\.0), ["첫 문장. 둘째 문장.", "첫 문장. 둘째 문장."], "교정 → 다시 쓰기, 섹션 통째로")
        XCTAssertEqual(calls.map(\.1), [.proofread, .rewrite])
        on = false; calls = []
        do { _ = try await s.correctSection("새 글 않 됨.", level: .polish, before: ""); XCTFail() }
        catch { guard case .off = error as? CorrectionError else { return XCTFail("\(error)") } }
        XCTAssertTrue(calls.isEmpty)
    }

    func testContextIsTheTextBeforeTheSentence() {
        let section = "첫 문장입니다. 둘째 문장."
        let pieces = Sentences.split(section)
        XCTAssertEqual(CorrectionService.context(before: pieces[0].range, in: section, sectionBefore: "제목"), "제목")
        XCTAssertEqual(CorrectionService.context(before: pieces[1].range, in: section, sectionBefore: "제목"), "첫 문장입니다.")
    }
}

final class RequestBodyTests: XCTestCase {
    func testThinkingOnlyForRewriteAndDictionaryOutsideTheCache() throws {
        for level in CorrectionLevel.allCases {
            let body = OpenRouterClient.body(model: "m", level: level, user: "u", dictionary: ["누리숲"], maxTokens: 10)
            XCTAssertEqual(body["reasoning"] == nil, level == .rewrite, "\(level)")
            let system = try XCTUnwrap(((body["messages"] as? [[String: Any]])?.first)?["content"] as? [[String: Any]])
            XCTAssertNotNil(system[0]["cache_control"]); XCTAssertNil(system[1]["cache_control"])
            XCTAssertFalse((system[0]["text"] as? String ?? "").contains("누리숲"), "사전이 캐시 앞부분을 바꾸면 안 된다")
            XCTAssertTrue((system[1]["text"] as? String ?? "").contains("누리숲"))
            XCTAssertNotNil(body["session_id"])
        }
        let plain = OpenRouterClient.body(model: "m", level: .polish, user: "u", dictionary: [], maxTokens: 10)
        XCTAssertEqual(((plain["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])?.count, 1)
    }
}

@MainActor
final class UsageLedgerTests: XCTestCase {
    func testDailyTotalsAndCostSurviveReload() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "fix4me-usage-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let day1 = Date(timeIntervalSince1970: 1_800_000_000), day2 = day1.addingTimeInterval(86_400)
        let ledger = UsageLedger(url: url)
        let r = UsageRecord(level: .polish, input: 1000, cached: 900, written: 0, output: 100, thinking: 0, seconds: 1)
        ledger.add(r, on: day1); ledger.add(r, on: day1); ledger.precompute(3, on: day1); ledger.applied(on: day1)
        ledger.add(UsageRecord(level: .rewrite, input: 1000, cached: 0, written: 900, output: 50, thinking: 20, seconds: 2), on: day2)
        let reloaded = UsageLedger(url: url)
        let d1 = try XCTUnwrap(reloaded.days[UsageLedger.key(day1)])
        XCTAssertEqual(d1.requests, 2); XCTAssertEqual(d1.precompute, 3); XCTAssertEqual(d1.applied, 1); XCTAssertEqual(d1.byLevel, ["polish": 2])
        // (100×0.10 + 900×0.01 + 100×0.50) × 2 / 1e6
        XCTAssertEqual(d1.estimatedCost, 0.000138, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(reloaded.days[UsageLedger.key(day2)]).estimatedCost, (100 * 0.10 + 900 * 0.125 + 50 * 0.50) / 1e6, accuracy: 1e-12)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }
}
