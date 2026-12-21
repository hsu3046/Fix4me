import AppKit
import OSLog

/// 단축키 → 입력창 읽기 → LLM 교정 → 안전 확인 → 쓰기 의 전체 흐름.
@MainActor
final class CorrectionController {
    private let hud = HUDController()
    private let service: CorrectionService
    private let precomputer: Precomputer
    private let history: HistoryStore
    private let log = Logger(subsystem: "com.aib.fix4me", category: "correction")
    private var busy = false
    private var lastEdit: LastEdit?

    /// 되돌리기용 기록: 교정 후 글 기준으로 원래 내용을 되살리는 편집들 (앞에서부터)
    private struct LastEdit {
        let element: AXUIElement
        let undo: [TextEdit]
        let inserted: [String]   // 각 구간에 지금 있어야 하는 글
        let originals: [String]  // 교정 대상이던 원문 (되돌린 뒤 다시 보내지 않도록)
        let history: [UUID]      // 되돌리면 결과를 바꿀 기록
    }

    init(service: CorrectionService, precomputer: Precomputer, history: HistoryStore) {
        self.service = service
        self.precomputer = precomputer
        self.history = history
        precomputer.onApply = { [weak self] item, element in self?.applyOne(item, to: element) }
        precomputer.onIgnore = { [weak self] item, app in
            _ = self?.history.record(original: item.original, corrected: item.corrected, level: item.level, app: app, outcome: .ignored)
        }
    }

    func correctFocused() {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            await runCorrection()
        }
    }

    func revertLast() {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            await runRevert()
        }
    }

    // MARK: - 교정

    private func runCorrection() async {
        guard SharedStore.isOn else { return hud.show(.error(CorrectionError.off.localizedDescription), near: nil) }
        let field: FocusedText
        do {
            field = try await AXText.focused()
        } catch {
            hud.show(.error(error.localizedDescription), near: nil)
            return
        }
        // 설정은 누를 때마다 읽어 바로 반영한다
        let level = CorrectionLevel.current
        let scope = Prefs.scope
        let value = field.value as NSString
        guard value.length <= TextScope.wholeMaxLength || scope != .whole || field.selection.length > 0 else {
            hud.show(.error("너무 길어요 — 고칠 부분을 선택해 주세요"), near: AXText.visibleFrame(field.element))
            return
        }
        var targets = TextScope.plan(
            in: field.value, selection: field.selection, mode: scope, level: level,
            baseline: precomputer.baseline(for: field.element)
        )
        // 미리보기에서 무시한 문단은 뺀다 (직접 선택한 글은 예외)
        if field.selection.length == 0, !targets.isEmpty {
            targets.removeAll { precomputer.isIgnored(value.substring(with: $0), level: level, in: field.element) }
            if targets.isEmpty {
                hud.show(.error("무시한 글이에요 — 고치려면 선택하고 다시 눌러 주세요"), near: AXText.visibleFrame(field.element))
                return
            }
        }
        guard !targets.isEmpty else {
            hud.show(.error("교정할 텍스트가 없어요"), near: AXText.visibleFrame(field.element))
            return
        }
        guard targets.allSatisfy({ $0.length <= TextScope.maxLength }) else {
            hud.show(.error("너무 길어요 — \(TextScope.maxLength)자 이하로 선택해 주세요"), near: AXText.visibleFrame(field.element))
            return
        }

        let place = AXText.visibleFrame(field.element)
        let originals = targets.map { value.substring(with: $0) }
        if originals.contains(where: { service.readySection($0, level: level, locked: { [precomputer] in precomputer.locked($0, in: field.element) }) == nil }) {
            hud.show(.working(level.workingTitle), near: place)
        }

        let started = ContinuousClock.now
        let corrected: [String]
        do {
            corrected = try await correctAll(originals, ranges: targets, in: field.value, level: level, element: field.element)
        } catch {
            hud.show(.error(error.localizedDescription), near: place)
            return
        }
        let elapsed = ContinuousClock.now - started
        log.info("corrected level=\(level.rawValue, privacy: .public) targets=\(targets.count) in \(elapsed.seconds, format: .fixed(precision: 2))s")

        await finish(field: field, targets: targets, originals: originals, corrected: corrected, level: level)
    }

    /// 미리보기의 "적용": 그 문단만 고친다
    private func applyOne(_ item: IndicatorController.Item, to element: AXUIElement) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            // 미리보기를 띄운 뒤 글이나 입력창이 바뀌지 않았는지 확인
            guard AXText.isFocused(element), let app = NSWorkspace.shared.frontmostApplication,
                  case let .field(field) = AXText.peek(app, maxCharacters: TextScope.wholeMaxLength), CFEqual(field.element, element),
                  NSMaxRange(item.range) <= (field.value as NSString).length,
                  (field.value as NSString).substring(with: item.range) == item.original else {
                hud.show(.error("내용이 바뀌어 적용하지 않았어요"), near: AXText.visibleFrame(element))
                return
            }
            AXText.prepareForWriting(field.element)
            await finish(field: field, targets: [item.range], originals: [item.original], corrected: [item.corrected], level: item.level)
        }
    }

    /// 교정 결과를 입력창에 쓰고, 되돌리기를 기록하고, 알린다.
    private func finish(
        field: FocusedText, targets: [NSRange], originals: [String], corrected proposed: [String], level: CorrectionLevel
    ) async {
        // 고치고 나면 입력창 크기가 달라질 수 있어 알릴 때마다 다시 잰다
        var place: NSRect? { AXText.visibleFrame(field.element) }
        // 범위 안에서 실제로 바뀐 구간만, 글 전체 기준 위치로
        var perTarget: [[TextEdit]] = targets.indices.map { i in
            TextDiff.edits(old: originals[i], new: proposed[i]).map {
                TextEdit(range: NSRange(location: targets[i].location + $0.range.location, length: $0.range.length), text: $0.text)
            }
        }
        // 목록 번호(글에 섞여 읽히는 장식)는 고치지 않는다 → 실제로 쓸 교정문도 그만큼 원문대로 둔다
        var corrected = proposed
        var droppedForMarkers = 0
        if perTarget.contains(where: { !$0.isEmpty }) {
            let markers = AXText.listMarkers(in: field.element, value: field.value)
            if !markers.isEmpty {
                let before = perTarget.map(\.count).reduce(0, +)
                // 진단: 번호 때문에 뺀 편집과 그 이유 — 위치·길이만, 글 내용 없음
                let markerList = markers.map { "\($0.location)+\($0.length)" }.joined(separator: ",")
                perTarget = perTarget.map {
                    EditorText.avoiding(markers, $0, in: field.value) { edit, reason in
                        self.log.notice("list edit dropped at \(edit.range.location)+\(edit.range.length) new=\((edit.text as NSString).length) reason=\(reason, privacy: .public) markers=\(markerList, privacy: .public) value=\((field.value as NSString).length)")
                    }
                }
                for i in targets.indices {
                    corrected[i] = TextDiff.apply(perTarget[i].map {
                        TextEdit(range: NSRange(location: $0.range.location - targets[i].location, length: $0.range.length), text: $0.text)
                    }, to: originals[i])
                }
                droppedForMarkers = before - perTarget.map(\.count).reduce(0, +)
                log.notice("list markers=\(markers.count) edits \(before)->\(perTarget.map(\.count).reduce(0, +)) targets=\(targets.map { "\($0.location)+\($0.length)" }.joined(separator: ","), privacy: .public)")
            }
        }
        let edits = perTarget.flatMap { $0 }
        guard !edits.isEmpty else {
            precomputer.didWrite(field.value, before: field.value, processed: originals, to: field.element)
            // 고칠 것이 있었지만 모두 목록 번호에 걸쳐 쓰지 않았다 → "고칠 곳 없음"과 나눠 알린다
            hud.show(droppedForMarkers > 0 ? .error(Self.markerOnlyMessage) : .noChange, near: place)
            return
        }

        // 기다리는 동안 글이 바뀌었으면 옛 결과로 덮어쓰지 않는다 (스냅샷 대조)
        guard let latest = AXText.currentValue(field.element), EditorText.same(latest, field.value) else {
            hud.show(.error("기다리는 동안 내용이 바뀌어 취소했어요"), near: place)
            return
        }

        precomputer.suspended = true
        defer { precomputer.suspended = false }
        let writing = ContinuousClock.now
        let applied = await write(edits, to: field.element, value: field.value)
        let bundle = NSRunningApplication(processIdentifier: field.pid)?.bundleIdentifier ?? "?"
        log.notice("write app=\(bundle, privacy: .public) edits=\(applied.edits.count)/\(edits.count) method=\(applied.method.rawValue, privacy: .public) mismatch=\(applied.mismatch) in \((ContinuousClock.now - writing).seconds, format: .fixed(precision: 2))s")
        watchAfterWrite(field.element, app: bundle)
        guard !applied.mismatch else {
            // 예상과 다른 글이 들어갔다: 되돌리기 위치를 믿을 수 없으므로 앱의 실행 취소를 안내하고, 어긋난 글을 다시 보내지 않는다
            lastEdit = nil
            if let now = AXText.currentValue(field.element) {
                precomputer.didWrite(now, before: now, processed: [now], to: field.element)
            }
            log.notice("write mismatch app=\(NSRunningApplication(processIdentifier: field.pid)?.bundleIdentifier ?? "?", privacy: .public)")
            hud.show(.error("예상과 다르게 들어갔어요 — ⌘Z 로 되돌려 주세요"), near: place)
            return
        }
        guard !applied.edits.isEmpty else {
            hud.show(.error(Self.unwrittenMessage(app: field.appName, ignored: applied.ignored)), near: place)
            return
        }
        // 이 앱에서 고쳐 썼다 → 미리 교정이 쉬고 있었다면 다시 한다
        if let id = NSRunningApplication(processIdentifier: field.pid)?.bundleIdentifier { AppRest.stored.used(id) }
        UsageLedger.shared.applied()
        if applied.edits.count == edits.count, let now = AXText.currentValue(field.element) {
            precomputer.didWrite(now, before: field.value, processed: corrected, to: field.element)
        }
        // 다 쓴 경우만 기록한다 (일부만 쓴 결과는 교정 품질의 신호가 아니다)
        let app = NSRunningApplication(processIdentifier: field.pid)?.bundleIdentifier ?? ""
        let recorded = applied.edits.count != edits.count ? [] : zip(originals, corrected).compactMap {
            history.record(original: $0, corrected: $1, level: level, app: app, outcome: .applied)
        }
        lastEdit = LastEdit(
            element: field.element, undo: TextDiff.inverse(of: applied.edits, in: field.value), inserted: applied.edits.map(\.text),
            originals: originals, history: recorded
        )
        guard applied.edits.count == edits.count else {
            hud.show(.error("\(edits.count)곳 중 \(applied.edits.count)곳만 고쳤어요 — \(HotKeyCenter.revert.label) 로 되돌릴 수 있어요"), near: place)
            return
        }

        // 커서를 원래 있던 글자 옆으로. 읽어 온 커서 위치도 앱의 세는 방식이므로 글 기준과 같을 때만 옮긴다
        if applied.mapping == .native {
            let caret = TextDiff.shift(NSMaxRange(field.selection), by: edits)
            AXText.select(NSRange(location: caret, length: 0), in: field.element)
        }
        let hunks = zip(originals, corrected).flatMap { TextDiff.hunks(old: $0, new: $1) }
        let changes = zip(originals, corrected).filter { $0 != $1 }.map(HUDState.Change.init)
        hud.show(.done(count: hunks.count, changes: changes), near: place)
    }

    /// 쓴 뒤 4초 동안 글이 다시 바뀌는지 본다 (진단용, 글 내용은 남기지 않고 길이와 시각만)
    private func watchAfterWrite(_ element: AXUIElement, app: String) {
        let first = AXText.currentValue(element)
        let started = ContinuousClock.now
        Task {
            var last = first
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(100))
                let now = AXText.currentValue(element)
                guard now != last else { continue }
                log.notice("after-write app=\(app, privacy: .public) changed at \((ContinuousClock.now - started).seconds, format: .fixed(precision: 2))s len \(last?.utf16.count ?? -1)->\(now?.utf16.count ?? -1) backToFirst=\(now == first)")
                last = now
            }
        }
    }

    /// 범위마다 교정 (캐시에 있으면 즉시, 진행 중이면 이어받음). 하나라도 실패하면 아무것도 쓰지 않는다.
    private func correctAll(
        _ originals: [String], ranges: [NSRange], in value: String, level: CorrectionLevel, element: AXUIElement
    ) async throws -> [String] {
        var results = originals
        let width = 4 // 동시 요청 수
        for start in stride(from: 0, to: originals.count, by: width) {
            let batch = Array(start..<min(start + width, originals.count))
            let tasks = batch.map { i in
                let context = Sectioner.context(before: ranges[i], in: value)
                // 미리 준비한 결과(이미 고친 문장 + 새로 쓴 부분)가 있으면 그것을, 없으면 섹션 통째로
                if let ready = service.readySection(originals[i], level: level, locked: { [precomputer] in precomputer.locked($0, in: element) }) {
                    return Task { () async throws -> String in ready }
                }
                return Task { try await service.correctSection(originals[i], level: level, before: context) }
            }
            for (i, task) in zip(batch, tasks) { results[i] = try await task.value }
        }
        return results
    }

    /// 고칠 곳이 모두 목록 번호에 걸쳐 빠졌을 때의 알림 ("고칠 곳 없음"과 구별, 2026-12-21)
    static let markerOnlyMessage = "목록 번호에 걸친 교정이라 쓰지 않았어요"

    /// 하나도 못 썼을 때의 알림. 위치를 확인하지 못한 것과 앱이 붙여넣기를 받지 않은 것은 다르다
    /// (붙여넣기 무시는 다시 누르면 대개 들어간다 — 2026-12-08 브런치).
    static func unwrittenMessage(app: String, ignored: Bool) -> String {
        ignored ? "\(app)에서 붙여넣기가 들어가지 않았어요 — 다시 눌러 주세요" : "\(app)에서 고칠 위치를 확인하지 못해 쓰지 않았어요"
    }

    private struct Written {
        var edits: [TextEdit] = []          // 확인된 것만
        var method = AXText.WriteMethod.accessibility
        var mapping = EditorText.Mapping.native
        var mismatch = false                // 예상과 다른 글이 들어갔다
        var ignored = false                 // 위치는 맞았는데 앱이 붙여넣기를 받지 않았다
    }

    /// 뒤에서부터 써서 앞쪽 위치가 밀리지 않게 한다. 매번 지금 글이 예상과 같은지 확인하고, 다르면 멈춘다.
    private func write(_ edits: [TextEdit], to element: AXUIElement, value: String) async -> Written {
        var result = Written(), current = value
        for raw in edits.reversed() {
            guard let now = AXText.currentValue(element), EditorText.same(now, current) else { break }
            // 위치를 확인할 수 있게(길이 0 금지), 붙여 넣는 글 양 끝에 공백이 없게, 줄 끝에 닿지 않게
            let edit = EditorText.offLineEnd(EditorText.solidEdges(EditorText.anchored(raw, in: current), in: current), in: current)
            switch await AXText.replace(in: element, edit: edit, value: current) {
            case let .done(method, mapping):
                if method == .paste { result.method = .paste }
                result.mapping = mapping
                result.edits.insert(edit, at: 0)
                current = (current as NSString).replacingCharacters(in: edit.range, with: edit.text)
                // 웹 편집기는 붙여 넣은 뒤 한동안 다시 그린다 → 다음 곳을 고르기 전에 가라앉기를 기다린다
                if method == .paste, result.edits.count < edits.count { await AXText.settle(element) }
            case .untouched:
                return result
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

    // MARK: - 되돌리기

    private func runRevert() async {
        guard let edit = lastEdit else {
            hud.show(.error("되돌릴 교정이 없어요"), near: nil)
            return
        }
        lastEdit = nil
        // 같은 입력창, 같은 자리에 교정 결과가 그대로 있을 때만 되돌린다
        guard let value = AXText.currentValue(edit.element),
              zip(edit.undo, edit.inserted).allSatisfy({ e, text in
                  NSMaxRange(e.range) <= (value as NSString).length && (value as NSString).substring(with: e.range) == text
              }) else {
            hud.show(.error("이미 내용이 바뀌었어요 — ⌘Z 를 써 주세요"), near: AXText.visibleFrame(edit.element))
            return
        }
        precomputer.suspended = true
        defer { precomputer.suspended = false }
        let applied = await write(edit.undo, to: edit.element, value: value)
        if let now = AXText.currentValue(edit.element) {
            precomputer.didWrite(now, before: value, processed: edit.originals, to: edit.element)
        }
        let ok = !applied.mismatch && applied.edits.count == edit.undo.count
        if ok { history.update(edit.history, outcome: .reverted) }
        hud.show(ok ? .reverted : .error("다 되돌리지 못했어요 — ⌘Z 를 써 주세요"),
                 near: AXText.visibleFrame(edit.element))
    }
}

private extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
