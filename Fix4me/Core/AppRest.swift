import Foundation

/// 고친 적 없는 앱은 미리 교정을 저절로 쉰다. 최근 요청 limit 번 동안 한 번도 고치지 않으면 쉬고,
/// 그 앱에서 단축키·적용으로 한 번 고치면(또는 메뉴에서 다시 켜면) 다시 한다. 앱 목록을 따로 관리하지 않아도 된다.
struct AppRest: Equatable {
    static let limit = 30
    private(set) var misses: [String: Int]

    init(misses: [String: Int] = [:]) { self.misses = misses }

    func isResting(_ app: String) -> Bool { (misses[app] ?? 0) >= Self.limit }
    mutating func sent(_ app: String, count: Int) { misses[app, default: 0] += count }
    mutating func used(_ app: String) { misses[app] = nil }

    /// 저장된 값 (UserDefaults, 앱 번들 ID → 고치지 않고 보낸 요청 수)
    @MainActor static var stored: AppRest {
        get { AppRest(misses: UserDefaults.standard.dictionary(forKey: "precomputeMisses") as? [String: Int] ?? [:]) }
        set { UserDefaults.standard.set(newValue.misses, forKey: "precomputeMisses") }
    }
}
