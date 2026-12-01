import Foundation

/// 날짜별 사용량 합계 파일 (이 Mac 에만, 글 내용 없음): ~/Library/Application Support/Fix4me/usage.json
/// 시스템 기록은 하루쯤만 남아서, 줄이기 전·후를 며칠 단위로 비교하려고 따로 둔다.
@MainActor
final class UsageLedger {
    static let shared = UsageLedger()

    let url: URL
    private(set) var days: [String: UsageDay]
    private(set) var lastError: String?

    init(url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Fix4me/usage.json")
        days = (try? JSONDecoder().decode([String: UsageDay].self, from: Data(contentsOf: self.url))) ?? [:]
    }

    static func key(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    func add(_ record: UsageRecord, on date: Date = .now) { update(date) { $0.add(record) } }
    func precompute(_ count: Int, on date: Date = .now) { update(date) { $0.precompute += count } }
    func applied(on date: Date = .now) { update(date) { $0.applied += 1 } }

    private func update(_ date: Date, _ change: (inout UsageDay) -> Void) {
        change(&days[Self.key(date), default: UsageDay()])
        save()
    }

    private func save() {
        do {
            let fm = FileManager.default, dir = url.deletingLastPathComponent()
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(days).write(to: url, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// 날짜별 표 (개발용 명령 --usage)
    func table() -> String {
        var lines = ["날짜        요청  미리 교정  적용  캐시 읽음   추정 비용"]
        for (day, u) in days.sorted(by: { $0.key < $1.key }) {
            let hit = u.input > 0 ? Double(u.cached) / Double(u.input) * 100 : 0
            lines.append(String(format: "%@  %5d  %9d  %4d  %8.0f%%   $%.4f", day, u.requests, u.precompute, u.applied, hit, u.estimatedCost))
        }
        return lines.joined(separator: "\n")
    }
}
