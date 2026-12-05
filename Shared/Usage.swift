import Foundation

/// 요청 한 번의 토큰 수 (글 내용 없음)
struct UsageRecord: Equatable, Sendable {
    let level: CorrectionLevel
    let input: Int, cached: Int, written: Int, output: Int, thinking: Int
    let seconds: Double
}

/// 요청이 끝날 때 앱이 받아 갈 곳. Mac 앱은 날짜별 합계 파일에 더한다 (iPhone·개발용 명령은 받지 않는다).
@MainActor
final class UsageSink {
    static let shared = UsageSink()
    var handler: ((UsageRecord) -> Void)?
    /// 요청마다 연결이 됐는지 (설정 창의 연결 표시)
    var connectionHandler: ((ConnectionResult) -> Void)?
    func report(_ record: UsageRecord) { handler?(record) }
    func report(_ connection: ConnectionResult) { connectionHandler?(connection) }
}

/// OpenRouter 에 닿았는지. 응답 내용이 이상한 것(빈 응답·형식)은 연결 문제가 아니라 ok.
enum ConnectionResult: Equatable, Sendable {
    case ok
    case failed(String)

    /// HTTP 상태로 판정 (0 = 응답 없음)
    static func from(status: Int, message: @autoclosure () -> String) -> ConnectionResult {
        status == 200 ? .ok : .failed(CorrectionError.http(status: status, message: message()).localizedDescription)
    }
}

/// 하루 합계. 금액은 토큰 × 단가 추정 (BYOK 라 OpenRouter 가 금액을 0으로 알려 준다)
struct UsageDay: Codable, Equatable, Sendable {
    var requests = 0, input = 0, cached = 0, written = 0, output = 0, thinking = 0
    var seconds = 0.0
    var byLevel: [String: Int] = [:]
    /// 미리 교정으로 보낸 덩어리 수, 실제로 글에 쓴 횟수 (단축키·적용)
    var precompute = 0, applied = 0

    /// Haiku 5.5 단가 (2026-12, 100만 토큰당 달러): 입력 0.10 · 캐시 읽기 0.01 · 캐시 쓰기(5분) 0.125 · 출력 0.50
    static let price = (input: 0.10, cacheRead: 0.01, cacheWrite: 0.125, output: 0.50)

    var estimatedCost: Double {
        let fresh = max(0, input - cached - written)
        return (Double(fresh) * Self.price.input + Double(cached) * Self.price.cacheRead
            + Double(written) * Self.price.cacheWrite + Double(output) * Self.price.output) / 1_000_000
    }

    mutating func add(_ r: UsageRecord) {
        requests += 1; input += r.input; cached += r.cached; written += r.written
        output += r.output; thinking += r.thinking; seconds += r.seconds
        byLevel[r.level.rawValue, default: 0] += 1
    }
}
