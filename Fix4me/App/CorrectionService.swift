import Foundation

/// 캐시 + 진행 중인 요청 공유. 미리 교정이 보낸 요청을 단축키가 이어받아 두 번 보내지 않는다.
/// 문법 교정·문장 개선은 문장 단위로 보내고 문장별로 기억한다 — 이어 쓴 글도 새 문장만 보내면 된다.
@MainActor
final class CorrectionService {
    /// 실제 요청 한 번 (시험에서는 바꿔 끼운다)
    typealias Call = (_ text: String, _ level: CorrectionLevel, _ before: String, _ dictionary: [String]) async throws -> String

    private var cache = CorrectionCache(capacity: 600)
    private var inFlight: [CorrectionCache.Key: Task<String, Error>] = [:]
    private let call: Call
    private let dictionary: () -> [String]
    private let isOn: () -> Bool

    init(
        call: Call? = nil, dictionary: @escaping () -> [String] = { Prefs.dictionary }, isOn: @escaping () -> Bool = { SharedStore.isOn }
    ) {
        self.dictionary = dictionary
        self.isOn = isOn
        self.call = call ?? { text, level, before, dictionary in
            guard let apiKey = Keychain.read(Keychain.openRouterAccount), !apiKey.isEmpty else { throw CorrectionError.missingKey }
            return try await OpenRouterClient(apiKey: apiKey).correct(text, level: level, before: before, dictionary: dictionary)
        }
    }

    private func key(_ text: String, _ level: CorrectionLevel) -> CorrectionCache.Key {
        .init(level: level, text: text, dictionary: dictionary())
    }

    func cached(_ text: String, level: CorrectionLevel) -> String? { cache.value(for: key(text, level)) }

    func isInFlight(_ text: String, level: CorrectionLevel) -> Bool { inFlight[key(text, level)] != nil }

    /// 글 한 덩어리를 그대로 한 번에 (문장 하나, 또는 다시 쓰기의 섹션)
    func correct(_ text: String, level: CorrectionLevel, before: String) async throws -> String {
        guard isOn() else { throw CorrectionError.off }
        let key = key(text, level)
        if let hit = cache.value(for: key) { return hit }
        if let running = inFlight[key] { return Self.keepingFixtures(of: text, in: try await running.value) }

        let dictionary = key.dictionary
        let task = Task {
            try await CorrectionPipeline.run(text, level: level) { input, stage in
                // 마지막이 아닌 단계(다시 쓰기 앞의 교정)는 캐시·진행 중 요청을 함께 쓴다
                if stage != level { return try await correct(input, level: stage, before: before) }
                guard isOn() else { throw CorrectionError.off }   // 앞 단계를 기다리는 동안 껐을 수 있다
                return try await call(input, stage, before, dictionary)
            }
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        let result = Self.keepingFixtures(of: text, in: try await task.value)
        cache.insert(result, for: key)
        return result
    }

    /// 고치지 않고 원문대로 둘 것: 앱이 그린 글머리표, 줄 끝 공백
    private static func keepingFixtures(of text: String, in corrected: String) -> String {
        EditorText.keepingLineEndSpaces(of: text, in: EditorText.keepingListGlyphs(of: text, in: corrected))
    }

    // MARK: - 섹션

    /// 섹션을 통째로 고친다. 문장마다 따로 고치면 앞뒤를 못 봐서 문장 개선의 질이 떨어진다
    /// (실측 2026-12-01: 블라인드 판정 통째 17 · 문장별 6 · 비슷 6).
    func correctSection(_ section: String, level: CorrectionLevel, before: String) async throws -> String {
        try await correct(section, level: level, before: before)
    }

    /// 보낼 덩어리: 잠근(이미 고친) 문장을 뺀 연속 구간들. 잠근 문장이 없으면 섹션 통째.
    static func units(of section: String, locked: (String) -> Bool) -> [(range: NSRange, isComplete: Bool)] {
        let ns = section as NSString, pieces = Sentences.split(section)
        let open = pieces.map { !locked(ns.substring(with: $0.range)) }
        if open.allSatisfy({ $0 }) {
            return pieces.isEmpty ? [] : [(NSRange(location: 0, length: ns.length), pieces.last!.isComplete)]
        }
        var units: [(NSRange, Bool)] = [], start: Int?
        for (i, piece) in pieces.enumerated() {
            if open[i] { start = start ?? i }
            if let s = start, !open[i] || i == pieces.count - 1 {
                let last = open[i] ? i : i - 1
                let r = NSRange(location: pieces[s].range.location, length: NSMaxRange(pieces[last].range) - pieces[s].range.location)
                units.append((r, pieces[last].isComplete))
                start = nil
            }
        }
        return units
    }

    /// 단축키·적용용: 준비된 섹션 결과. 단 **모든 문장이 잠겨 있으면 nil** — 보낼 덩어리가 없어 원문이 그대로
    /// "준비된 결과"가 되면, 어긋나게 들어간 글도 다시 눌러 고칠 수 없다(늘 "고칠 곳 없음"). 단축키는 잠금과
    /// 상관없이 다시 고친다는 결정대로 섹션을 새로 보내게 한다. 미리 교정은 그대로 `cachedSection` 을 쓴다.
    func readySection(_ section: String, level: CorrectionLevel, locked: (String) -> Bool = { _ in false }) -> String? {
        guard !Self.units(of: section, locked: locked).isEmpty else { return nil }
        return cachedSection(section, level: level, locked: locked)
    }

    /// 모든 덩어리가 준비됐으면 섹션 결과 (잠근 문장과 짧은 덩어리는 그대로)
    func cachedSection(_ section: String, level: CorrectionLevel, locked: (String) -> Bool = { _ in false }) -> String? {
        let ns = section as NSString
        let result = NSMutableString(string: section)
        for unit in Self.units(of: section, locked: locked).reversed() {
            let text = ns.substring(with: unit.range)
            if !Self.isWorthSending(text) { continue }
            guard let hit = cached(text, level: level) else { return nil }
            result.replaceCharacters(in: unit.range, with: hit)
        }
        return result as String
    }

    func isSectionInFlight(_ section: String, level: CorrectionLevel, locked: (String) -> Bool = { _ in false }) -> Bool {
        let ns = section as NSString
        return Self.units(of: section, locked: locked).contains { isInFlight(ns.substring(with: $0.range), level: level) }
    }

    /// 너무 짧은 덩어리("네.")는 미리 보내지 않는다
    static func isWorthSending(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 6 }

    /// 덩어리의 참고 문맥: 섹션 안의 앞 글(이미 고친 문장, 최대 300자), 섹션 처음이면 섹션 앞 문맥
    static func context(before range: NSRange, in section: String, sectionBefore: String) -> String {
        let head = (section as NSString).substring(to: range.location).trimmingCharacters(in: .whitespacesAndNewlines)
        let text = head.isEmpty ? sectionBefore : head
        return String(text.suffix(300))
    }
}
