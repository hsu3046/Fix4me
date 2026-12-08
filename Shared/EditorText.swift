import Foundation

/// 입력창마다 다른 글·위치 표현을 맞추는 순수 함수.
enum EditorText {
    /// 위치를 세는 방식. 웹 편집기(contenteditable)는 글에는 줄바꿈을 넣어 주면서 위치에는 세지 않고,
    /// 반대로 빈 줄은 글에서 빼면서 위치에는 센다 (시험용 Chromium 실측). 그래서 줄마다 어긋난 만큼(extra)을 더한다.
    enum Mapping: Equatable, Sendable {
        case native
        case noNewlines(extra: Int)

        func map(_ range: NSRange, in text: String) -> NSRange {
            guard case let .noNewlines(extra) = self else { return range }
            let ns = text as NSString
            func newlines(before end: Int) -> Int {
                var n = 0
                for i in 0..<min(max(end, 0), ns.length) where ns.character(at: i) == 0x0A { n += 1 }
                return n
            }
            let start = range.location - newlines(before: range.location) + extra
            let end = NSMaxRange(range) - newlines(before: NSMaxRange(range)) + extra
            return NSRange(location: start, length: end - start)
        }
    }

    /// 선택된 글이 원하는 글에서 얼마나 어긋났는지 (옮겨야 할 글자 수). 겹치는 곳을 못 찾으면 nil.
    static func shift(from selected: String, to wanted: String) -> Int? {
        func offset(of part: String, in whole: String) -> Int? {
            let r = (normalizeSpaces(whole) as NSString).range(of: normalizeSpaces(part), options: .literal)
            return r.location == NSNotFound || r.location == 0 ? nil : r.location
        }
        guard selected.count >= 2, wanted.count >= 2 else { return nil }
        if let ahead = offset(of: String(wanted.prefix(8)), in: selected) { return ahead }      // 너무 앞을 잡았다 → 뒤로
        if let ahead = offset(of: String(wanted.prefix(max(2, wanted.count / 2))), in: selected) { return ahead }
        return offset(of: String(selected.prefix(8)), in: wanted).map { -$0 }                    // 너무 뒤를 잡았다 → 앞으로
    }

    private static func normalizeSpaces(_ s: String) -> String { s.replacingOccurrences(of: "\u{00A0}", with: " ") }

    /// 같은 글인지 (표현 차이만 무시): 줄바꿈 문자 종류, 줄바꿈 없는 공백, 맨 끝 줄바꿈
    static func same(_ a: String, _ b: String) -> Bool { normalize(a) == normalize(b) }

    /// 선택해서 읽은 글이 원하던 글인지. 여러 줄이면 앱마다 줄 사이를 다르게 잇기 때문에 줄바꿈 수는 보지 않는다.
    static func isSelection(_ selected: String, of wanted: String) -> Bool {
        // 앞뒤 줄바꿈 수는 정확히 같아야 한다. 웹 입력창에서 선택이 줄바꿈 하나만큼 넘쳐도 예전에는 같다고 봐서,
        // 붙여 넣을 때 그 줄바꿈이 지워지고 문단이 붙었다 (2026-12-05 진단 기록: expected 줄바꿈 2 → now 1).
        guard edgeBreaks(selected).lead.count == edgeBreaks(wanted).lead.count,
              edgeBreaks(selected).trail.count == edgeBreaks(wanted).trail.count else { return false }
        func lines(_ s: String) -> [String] { normalize(s).components(separatedBy: "\n").filter { !$0.isEmpty } }
        guard wanted.contains(where: \.isNewline) else { return normalize(selected) == normalize(wanted) }
        return lines(selected) == lines(wanted)
    }

    /// 줄 위치 맞추기용: 줄을 선택해 읽은 글이 그 줄인지. 뒤 줄바꿈만큼 넘친 선택(웹 입력창이 줄 전체를 고르면
    /// 끝 줄바꿈까지 고른다)도 시작 위치는 맞으므로 받는다 — 넘침은 실제로 고칠 범위를 고를 때 줄여서 확인한다.
    /// 앞으로 넘친 선택은 시작 위치가 어긋난 것이라 받지 않는다.
    static func isLineSelection(_ selected: String, of line: String) -> Bool {
        isSelection(selected, of: line) || overshoot(selected, of: line)?.lead == 0
    }

    /// 선택이 앞뒤 줄바꿈만큼 넘쳤으면 넘친 길이(UTF-16). 넘친 줄바꿈을 빼면 원문과 같을 때만, 아니면 nil.
    static func overshoot(_ selected: String, of wanted: String) -> (lead: Int, trail: Int)? {
        let got = edgeBreaks(selected), want = edgeBreaks(wanted)
        guard got.lead.count >= want.lead.count, got.trail.count >= want.trail.count,
              got.lead.count + got.trail.count > want.lead.count + want.trail.count else { return nil }
        let lead = got.lead.dropLast(want.lead.count), trail = got.trail.dropFirst(want.trail.count)
        let inner = String(selected.dropFirst(lead.count).dropLast(trail.count))
        guard isSelection(inner, of: wanted) else { return nil }
        return (lead.reduce(0) { $0 + String($1).utf16.count }, trail.reduce(0) { $0 + String($1).utf16.count })
    }

    /// 앞·뒤에 붙은 줄바꿈 글자들 ("\r\n" 은 한 글자)
    private static func edgeBreaks(_ s: String) -> (lead: [Character], trail: [Character]) {
        let chars = Array(s)
        let lead = Array(chars.prefix { $0.isNewline })
        guard lead.count < chars.count else { return (lead, []) }
        return (lead, Array(chars.reversed().prefix { $0.isNewline }.reversed()))
    }

    private static func normalize(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        while t.hasSuffix("\n") { t.removeLast() }
        return t
    }

    /// 범위를 품는 온전한 줄(들). 위치가 맞는지 확인할 때 쓴다 — 짧은 글자는 엉뚱한 곳과 우연히 같을 수 있다.
    static func lineRange(around range: NSRange, in text: String) -> NSRange {
        let ns = text as NSString
        var start = range.location, end = NSMaxRange(range)
        while start > 0, ns.character(at: start - 1) != 0x0A { start -= 1 }
        while end < ns.length, ns.character(at: end) != 0x0A { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    /// 붙여 넣을 글이 공백으로 시작·끝나거나 비어 있으면 같은 줄의 이웃 글자를 품어 넓힌다.
    /// 웹 편집기(X 등)는 붙여 넣은 글 끝의 공백을 버려, 띄어쓰기를 넣는 교정("다.2026" → "다. 2026")이 빠지고 글이 어긋났다.
    /// 빈 글은 붙여 넣을 수 없다(지우기). 줄바꿈은 넘지 않는다.
    static func solidEdges(_ edit: TextEdit, in text: String) -> TextEdit {
        let ns = text as NSString
        var range = edit.range, new = edit.text
        func soft(_ c: Character?) -> Bool { c.map { $0.isWhitespace && !$0.isNewline } ?? true }
        while soft(new.first), range.location > 0, ns.character(at: range.location - 1) != 0x0A {
            let c = ns.rangeOfComposedCharacterSequence(at: range.location - 1)
            new = ns.substring(with: c) + new
            range = NSRange(location: c.location, length: NSMaxRange(range) - c.location)
        }
        while soft(new.last), NSMaxRange(range) < ns.length, ns.character(at: NSMaxRange(range)) != 0x0A {
            let c = ns.rangeOfComposedCharacterSequence(at: NSMaxRange(range))
            new += ns.substring(with: c)
            range = NSRange(location: range.location, length: NSMaxRange(c) - range.location)
        }
        return TextEdit(range: range, text: new)
    }

    /// 바꿀 범위가 줄 끝(바로 뒤가 줄바꿈)에서 끝나면, 원문과 고친 글의 같은 끝 글자를 빼서 줄 끝에 닿지 않게 한다.
    /// 웹 입력창(X 등)은 위치에 줄바꿈을 세지 않아 "윗줄 끝"과 "아랫줄 시작"이 같은 위치다 → 선택 끝이 아랫줄
    /// 시작에 잡히면 선택된 글은 원문과 같아 보이는데, 붙여 넣는 순간 두 줄이 합쳐진다 (2026-12-08 write 기록 2건:
    /// 고친 곳 바로 뒤 줄바꿈 하나만 사라짐). 끝 글자가 다르면(줄 끝에 마침표를 붙이는 등) 그대로 둔다.
    static func offLineEnd(_ edit: TextEdit, in text: String) -> TextEdit {
        let ns = text as NSString, end = NSMaxRange(edit.range)
        guard end < ns.length, ns.character(at: end) == 0x0A, edit.range.length > 0, !edit.text.isEmpty else { return edit }
        let last = ns.rangeOfComposedCharacterSequence(at: end - 1)
        let oldLast = ns.substring(with: last)
        guard last.location > edit.range.location, edit.text.hasSuffix(oldLast), edit.text.count > 1,
              !oldLast.contains(where: \.isNewline) else { return edit }
        let new = String(edit.text.dropLast())
        // 남는 글이 공백으로 끝나면 웹 입력창이 그 공백을 버린다 (solidEdges 와 같은 이유)
        guard let tail = new.last, !tail.isWhitespace else { return edit }
        return TextEdit(range: NSRange(location: edit.range.location, length: last.location - edit.range.location), text: new)
    }

    /// 붙여 넣은 뒤의 글이 "예상한 글에서 붙여 넣은 자리 바로 뒤 줄바꿈 하나만 빠진" 것인지 (줄이 합쳐짐).
    /// end = 예상한 글에서 붙여 넣은 글이 끝나는 위치 (UTF-16).
    static func lostBreak(expected: String, now: String, at end: Int) -> Bool {
        let ns = expected as NSString
        guard end > 0, end < ns.length, ns.character(at: end) == 0x0A else { return false }
        return same(ns.replacingCharacters(in: NSRange(location: end, length: 1), with: ""), now)
    }

    /// 넣기만 하는 편집(길이 0)은 선택으로 위치를 확인할 수 없다 → 같은 줄의 옆 글자를 품어 바꾸기로 만든다.
    static func anchored(_ edit: TextEdit, in text: String) -> TextEdit {
        guard edit.range.length == 0 else { return edit }
        let ns = text as NSString
        let at = edit.range.location
        if at > 0, ns.character(at: at - 1) != 0x0A {
            let c = ns.rangeOfComposedCharacterSequence(at: at - 1)
            if NSMaxRange(c) == at { return TextEdit(range: c, text: ns.substring(with: c) + edit.text) }
        }
        if at < ns.length, ns.character(at: at) != 0x0A {
            let c = ns.rangeOfComposedCharacterSequence(at: at)
            if c.location == at { return TextEdit(range: c, text: edit.text + ns.substring(with: c)) }
        }
        return edit
    }

    /// 글 조각들(앱이 준 순서)에서 범위에 걸치는 것들의 위치를 합친다. 걸치는 조각이 없으면 nil.
    static func union(of pieces: [(text: String, rect: CGRect)], covering range: NSRange, in text: String) -> CGRect? {
        let ns = text.replacingOccurrences(of: "\u{00A0}", with: " ") as NSString   // 길이가 같은 치환
        var cursor = 0
        var result: CGRect?
        for piece in pieces {
            let wanted = piece.text.replacingOccurrences(of: "\u{00A0}", with: " ").trimmingCharacters(in: .newlines)
            guard !wanted.isEmpty, cursor < ns.length else { continue }
            let found = ns.range(of: wanted, options: .literal, range: NSRange(location: cursor, length: ns.length - cursor))
            guard found.location != NSNotFound else { continue }
            cursor = NSMaxRange(found)
            if NSIntersectionRange(found, range).length > 0, piece.rect.width > 0, piece.rect.height > 0 {
                result = result.map { $0.union(piece.rect) } ?? piece.rect
            }
        }
        return result
    }
}
