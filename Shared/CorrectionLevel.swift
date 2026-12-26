import Foundation

/// 교정 강도. 설정에서 하나를 고르고 단축키(⌃⌥F)는 항상 그 강도로 동작한다.
enum CorrectionLevel: String, CaseIterable, Identifiable, Sendable {
    case proofread   // 틀린 글자만
    case polish      // + 잘 안 읽히는 문장을 그 문장 안에서
    case rewrite     // 글 전체를 다시 (구어체는 단정하게)

    var id: String { rawValue }

    // MARK: - 저장

    static let defaultsKey = "correctionLevel"

    /// 저장된 값이 없거나 알 수 없는 값이면 가장 보수적인 교정
    static var current: CorrectionLevel { load() }

    static func load(from store: any SettingsStore = SharedStore.store) -> CorrectionLevel {
        store.string(forKey: defaultsKey).flatMap(CorrectionLevel.init(rawValue:)) ?? .proofread
    }

    @discardableResult
    static func save(_ level: CorrectionLevel, to store: any SettingsStore = SharedStore.store) -> Bool {
        store.save(level.rawValue, forKey: defaultsKey)
    }

    /// 답하기 전에 생각하는지. 다시 쓰기만 (문장 구조를 바꾸며 뜻을 지켜야 해서). 나머지는 끄면 싸고 빠르다
    var thinks: Bool { self == .rewrite }

    // MARK: - 화면 문구

    var title: String {
        switch self {
        case .proofread: "문법 교정"
        case .polish: "문장 개선"
        case .rewrite: "다시 쓰기"
        }
    }

    /// HUD 진행 문구
    var workingTitle: String {
        switch self {
        case .proofread: "문법 교정 중…"
        case .polish: "문장 개선 중…"
        case .rewrite: "다시 쓰는 중…"
        }
    }

    var summary: String {
        switch self {
        case .proofread: "맞춤법·문법·오타·띄어쓰기만 고쳐요. 맞는 문장과 말투는 그대로 둬요."
        case .polish: "틀린 곳에 더해 꼬인 어순·겹친 말·번역투처럼 잘 안 읽히는 문장을 고쳐요. 말투는 그대로 둬요."
        case .rewrite: "문장을 합치고 순서를 바꿔 글 전체를 다시 써요. 내용과 높임은 유지하고 구어체는 단정하게 바꿔요."
        }
    }

    // MARK: - LLM 지시

    /// 시스템 프롬프트의 "무엇을 고칠지" 부분. 공통 규칙(언어·높임·형식 유지, JSON)은 OpenRouterClient 가 붙인다.
    /// 단계는 세기가 아니라 **손대는 범위**로 나눈다 (2026-12-26): 문법 교정 = 틀린 글자, 문장 개선 = 문장 하나 안,
    /// 다시 쓰기 = 글 전체. 앞의 둘은 쓴 사람의 말투(구어체·줄임말·완곡한 말끝)까지 지키고, 다시 쓰기는 높임만 지킨다.
    var instructions: String {
        switch self {
        case .proofread:
            """
            Task: PROOFREAD. The only question is "is this wrong?".
            Fix every error: spelling, typos, grammar, wrong tense or word form, missing articles, \
            capitalization (e.g. a lowercase "i" or sentence start), punctuation errors, particles, \
            Korean spacing (띄어쓰기), honorific errors, and ungrammatical or incomplete phrases \
            (fix those with the smallest natural change). \
            Do not rephrase text that is already correct.
            \(Self.voiceRule)
            """
        case .polish:
            """
            Task: POLISH each sentence. The question is "does this read smoothly the first time?".
            Fix all errors (spelling, typos, grammar, particles, Korean spacing (띄어쓰기), honorifics). \
            Then repair sentences that are hard to read or awkward, working inside each sentence:
            - untangle word order and put the real topic first;
            - cut repetition and roundabout phrasing (the same thing said twice, hedges stacked on hedges — keep one, \
            noun-heavy phrases that should be a verb: "검토를 진행하다" → "검토하다");
            - remove translationese and stiff constructions such as Korean "~에 있어서", "~에 대해서", double passives like \
            "~되어지다", and Japanese filler like 「〜の方」「〜という形になります」;
            - replace a word only when it does not fit its sentence.
            Do make these repairs whenever they apply, also in casual text. But an edit must make the sentence easier to read: \
            never swap a word or an ending for a synonym, and leave a sentence that already reads smoothly exactly as it is. \
            Keep the meaning and all information, and keep each sentence a sentence (do not merge or split them).
            Examples: "근데 저는 일정 조정을 하는 것이 필요하지 않을까 싶어요" → "근데 저는 일정을 조정해야 하지 않을까 싶어요" \
            (clumsy part repaired, 근데 and ~않을까 싶어요 kept); "솔직히 좀 애매하긴 하네요" → unchanged (casual but smooth).
            \(Self.voiceRule)
            """
        case .rewrite:
            """
            Task: REWRITE the whole text. The question is "does this get the point across best?".
            Rewrite it as a skilled native editor would to make it as clear, concise and natural as possible. \
            Do everything a copy edit does, and go further: restructure sentences, merge or split them, reorder \
            clauses and points so the main message comes first, say things once, and replace weak or vague wording with \
            specific wording. When the text has several sentences, rethink how they fit together instead of editing them one by one. \
            Keep all information, the meaning, the language and the politeness level (해요체 stays 해요체, 반말 stays 반말). \
            Within that politeness level, tidy chatty wording: drop fillers and turn slang and spoken contractions into neat everyday words. \
            Do not make it sound official, and do not add new facts, greetings or commentary.
            """
        }
    }

    /// 쓴 사람의 말투를 지키는 규칙 (문법 교정·문장 개선). 높임말 규칙만으로는 "근데 → 그런데", "안 들긴 하네요 → 안 들어요",
    /// "좋을 것 같습니다 → 좋겠습니다" 처럼 단어와 어감이 바뀌었다 (실측 2026-12-26).
    private static let voiceRule = """
        The result must still sound like the same person. Casual language is a choice, not an error. Keep as written:
        - spoken words, clipped spellings and slang (근데, 암튼, 걍, 이거, 이번 거, ~해야 될, kinda, yeah, もうちょい, なんか) — these are not typos; never replace them with standard or written forms;
        - softeners, hedges and the feeling of endings (좀, 솔직히, ~것 같아요, ~긴 해요, ~네요, ~거든요, ~고요, ~듯해요, maybe, かも) — \
        do not make a hedged sentence more direct or a direct one softer;
        - interjections, laughter, "~", "..", emoji (아, 음.., ㅎㅎ, lol).
        """

    /// "대답·번역" 같은 이상 응답을 거르는 길이 범위. 강도가 높을수록 정상 결과의 길이 변화가 크다.
    /// shortDelta: 원문 20자 미만일 때 허용하는 글자 수 차이, ratio: 그 이상일 때 허용하는 길이 비율.
    var lengthBounds: (shortDelta: Int, ratio: ClosedRange<Double>) {
        switch self {
        case .proofread: (12, 0.6...1.5)
        case .polish: (20, 0.5...1.7)
        case .rewrite: (30, 0.35...2.2)
        }
    }
}
