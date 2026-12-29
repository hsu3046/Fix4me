import Foundation
import OSLog

/// 편집을 뒤에서부터 하나씩 쓰는 순서. 글자를 고르고 붙여 넣는 일은 넘겨받은 replace 가 한다(앱에서는 `AXText.replace`).
@MainActor
enum EditWriter {
    struct Written {
        var edits: [TextEdit] = []          // 확인된 것만
        var method = AXText.WriteMethod.accessibility
        var mapping = EditorText.Mapping.native
        var mismatch = false                // 예상과 다른 글이 들어갔다
        var ignored = false                 // 위치는 맞았는데 앱이 붙여넣기를 받지 않았다
    }

    private static let log = Logger(subsystem: "com.aib.fix4me", category: "write")

    /// 잇달아 이만큼 막히면 그만둔다 (한 곳에 0.5초쯤 걸려, 위치를 아예 못 맞추는 앱에서 오래 붙잡지 않게)
    static let maxFailures = 3

    /// 뒤에서부터 써서 앞쪽 위치가 밀리지 않게 한다. 매번 지금 글이 예상과 같은지 확인하고, 다르면 멈춘다.
    /// 한 곳의 위치를 확인하지 못해 **쓰지 않았으면** 그곳만 건너뛴다.
    static func write(
        _ edits: [TextEdit], value: String,
        read: () -> String?, isFocused: () -> Bool, settle: () async -> Void,
        replace: (TextEdit, String) async -> AXText.WriteResult
    ) async -> Written {
        var result = Written(), current = value, failures = 0
        for (left, raw) in zip((0..<edits.count).reversed(), edits.reversed()) {
            guard let now = read(), EditorText.same(now, current) else { break }
            // 위치를 확인할 수 있게(길이 0 금지), 붙여 넣는 글 양 끝에 공백이 없게, 줄 끝에 닿지 않게
            let edit = EditorText.offLineEnd(EditorText.solidEdges(EditorText.anchored(raw, in: current), in: current), in: current)
            switch await replace(edit, current) {
            case let .done(method, mapping):
                if method == .paste { result.method = .paste }
                failures = 0
                result.mapping = mapping
                result.edits.insert(edit, at: 0)
                current = (current as NSString).replacingCharacters(in: edit.range, with: edit.text)
                // 웹 편집기는 붙여 넣은 뒤 한동안 다시 그린다 → 다음 곳을 고르기 전에 가라앉기를 기다린다
                if method == .paste, left > 0 { await settle() }
            case .untouched:
                // 글은 그대로다 → 이곳만 빼고 계속한다. 커서가 다른 데로 갔거나 잇달아 막히면 그만둔다
                failures += 1
                log.notice("skipped \(edit.range.location)+\(edit.range.length) failures=\(failures) left=\(left)")
                guard failures < maxFailures, isFocused() else { return result }
            case .ignored:
                result.ignored = true
                return result
            case .mismatch:
                result.mismatch = true
                return result
            }
        }
        return result
    }
}
