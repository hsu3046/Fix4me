import AppKit
import Observation

/// 설정 창의 붙여넣기 교정: 붙여 넣으면 바로 고치고, 고친 글을 클립보드에 넣어 곧바로 ⌘V 할 수 있게 한다.
/// 사용자가 직접 붙여 넣은 글이라 '끄기' 상태여도 마지막 강도로 고친다. 미리 교정은 하지 않는다.
@MainActor
@Observable
final class PasteCorrector {
    /// 실제 요청 한 번 (시험에서는 바꿔 끼운다)
    typealias Call = (_ text: String, _ level: CorrectionLevel, _ before: String) async throws -> String

    enum Status: Equatable {
        case idle
        case working
        case done(changes: Int)
        case unchanged
        case restored
        case copied
        case failed(String)
    }

    /// 한 번에 보내는 글의 상한 (UTF-16). 넘으면 보내지 않는다.
    static let maxLength = 8_000
    private static let width = 4 // 동시 요청 수

    /// 칸에 보이는 글
    private(set) var text = ""
    /// 고치기 전 글 (원문으로 되돌리기용). 고친 결과가 칸에 있을 때만.
    private(set) var original: String?
    /// 고친 글에서 새로 들어간 부분 (UTF-16). 손으로 고치면 지운다.
    private(set) var highlights: [NSRange] = []
    private(set) var status = Status.idle

    var isWorking: Bool { status == .working }
    /// 붙여 넣으면 칸을 비우고 새로 받을지 — 사용자가 칸에서 글을 쓰는 중이 아니면 그렇다
    var replacesOnPaste: Bool { text.isEmpty || status != .idle }

    @ObservationIgnored private let call: Call
    @ObservationIgnored private let level: () -> CorrectionLevel
    @ObservationIgnored private let copy: (String) -> Void
    @ObservationIgnored private let record: (_ original: String, _ corrected: String, _ level: CorrectionLevel) -> UUID?
    @ObservationIgnored private let revert: (UUID) -> Void
    @ObservationIgnored private var recorded: UUID?

    init(
        call: Call? = nil,
        level: @escaping () -> CorrectionLevel = { .current },
        copy: @escaping (String) -> Void = PasteCorrector.writeToPasteboard,
        record: @escaping (String, String, CorrectionLevel) -> UUID? = { _, _, _ in nil },
        revert: @escaping (UUID) -> Void = { _ in }
    ) {
        self.call = call ?? { text, level, before in
            guard let apiKey = Keychain.read(Keychain.openRouterAccount), !apiKey.isEmpty else { throw CorrectionError.missingKey }
            return try await OpenRouterClient(apiKey: apiKey).correct(text, level: level, before: before, dictionary: Prefs.dictionary)
        }
        self.level = level
        self.copy = copy
        self.record = record
        self.revert = revert
    }

    nonisolated static func writeToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// 칸의 글이 손으로 바뀌었다 (타자·붙여넣기·지우기)
    func edited(_ newText: String) {
        guard newText != text, !isWorking else { return }
        text = newText
        highlights = []
        status = .idle
        if newText.isEmpty { forgetOriginal() }
    }

    /// 지금 칸의 글을 고친다 (붙여 넣은 직후, 또는 ⌘↩)
    func correct() async {
        let source = text
        guard !isWorking, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard (source as NSString).length <= Self.maxLength else {
            status = .failed("너무 길어요 — \(Self.maxLength.formatted())자까지 고칠 수 있어요")
            return
        }
        guard !PrecomputeFilter.looksSecret(source) else {
            status = .failed("키나 토큰처럼 보이는 글이 있어 보내지 않았어요")
            return
        }
        let level = level()
        status = .working
        do {
            let corrected = try await correctUnits(of: source, level: level)
            guard text == source else { status = .idle; return }   // 고치는 동안 칸이 바뀌었으면 버린다
            show(corrected, for: source, level: level)
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    /// 원문을 칸과 클립보드에 되돌린다
    func restore() {
        guard let original, !isWorking else { return }
        if let recorded { revert(recorded) }
        text = original
        highlights = []
        copy(original)
        status = .restored
        self.original = nil
        recorded = nil
    }

    /// 칸의 글을 다시 복사 (손으로 고친 뒤)
    func copyText() {
        guard !text.isEmpty, !isWorking else { return }
        copy(text)
        status = .copied
    }

    // MARK: - 내부

    /// 섹션별로 나눠 고친 뒤 원래 자리에 넣는다 (코드·인용·링크 같은 보호 구역은 그대로)
    private func correctUnits(of source: String, level: CorrectionLevel) async throws -> String {
        let ns = source as NSString
        let ranges = Sectioner.units(in: source, level: level)
        var results = ranges.map { ns.substring(with: $0) }
        for start in stride(from: 0, to: ranges.count, by: Self.width) {
            let batch = Array(start..<min(start + Self.width, ranges.count))
            let tasks = batch.map { i in
                let unit = results[i], before = Sectioner.context(before: ranges[i], in: source)
                return Task { try await call(unit, level, before) }
            }
            for (i, task) in zip(batch, tasks) { results[i] = try await task.value }
        }
        let output = NSMutableString(string: source)
        for (range, result) in zip(ranges, results).reversed() { output.replaceCharacters(in: range, with: result) }
        return output as String
    }

    private func show(_ corrected: String, for source: String, level: CorrectionLevel) {
        guard corrected != source else {
            status = .unchanged
            return
        }
        forgetOriginal()
        original = source
        text = corrected
        highlights = Self.addedRanges(old: source, new: corrected)
        copy(corrected)
        recorded = record(source, corrected, level)
        status = .done(changes: max(1, TextDiff.hunks(old: source, new: corrected).count))
    }

    private func forgetOriginal() {
        original = nil
        recorded = nil
    }

    /// 고친 글에서 새로 들어간 부분의 위치 (UTF-16)
    static func addedRanges(old: String, new: String) -> [NSRange] {
        var ranges: [NSRange] = [], position = 0
        for segment in TextDiff.segments(old: old, new: new) {
            switch segment {
            case let .same(t): position += t.utf16.count
            case .removed: break
            case let .added(t):
                let length = t.utf16.count
                if length > 0 { ranges.append(NSRange(location: position, length: length)) }
                position += length
            }
        }
        return ranges
    }
}
