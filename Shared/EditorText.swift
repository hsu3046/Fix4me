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
        isSelection(selected, of: line) || overshoot(selected, of: line)?.lead == 0 || isListLine(selected, of: line)
    }

    /// 목록 항목 줄을 선택해 읽으면 번호가 빠진다: 글(AXValue)은 "2.둘째 항목", 같은 자리를 고르면 "둘째 항목".
    /// 위치 수는 번호를 센다(실측 Slack 2026-12-21) → 선택은 맞은 것이다. 예전에는 두 글자 어긋났다고 보고
    /// 앞으로 옮겨 가다 실패해 목록 안의 고칠 곳을 쓰지 못했다. 빠진 앞부분이 번호 모양일 때만 받는다.
    static func isListLine(_ selected: String, of line: String) -> Bool {
        let got = normalize(selected), whole = normalize(line)
        guard !got.isEmpty, whole.count > got.count, whole.hasSuffix(got) else { return false }
        let head = String(whole.dropLast(got.count))
        return isListMarker(head)   // 줄바꿈이 섞이면 번호 모양이 아니다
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

    /// 줄 위치 맞추기에 고를 범위: 줄의 마지막 글자를 뺀다(두 글자 넘게 남을 때만). Slack 은 선택 끝이 다음 목록
    /// 항목의 번호 바로 앞에 닿으면 그 항목 글 끝까지 넓혀 읽는다(실측 2026-12-21: "시험 첫 줄입니다"를 고르면
    /// 다음 항목 글까지 딸려 온다) → 목록 바로 앞 줄은 늘 어긋나 보여 위치를 맞추지 못했다. 줄 경계에 닿지 않게 고른다.
    static func alignmentRange(_ line: NSRange, in text: String) -> NSRange {
        guard line.length > 0 else { return line }
        let last = (text as NSString).rangeOfComposedCharacterSequence(at: NSMaxRange(line) - 1)
        let trimmed = NSRange(location: line.location, length: last.location - line.location)
        return trimmed.length >= 2 ? trimmed : line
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

    /// 줄 끝 공백은 원문대로 둔다. 눈에 안 보이는데 지우려면 줄 끝까지 바꿔야 해서, 웹 입력창에서는 뒤 줄바꿈까지
    /// 지워져 줄이 합쳐진다 (2026-12-22 Slack 기록 3건: "감사했습니다. ⏎" 의 공백을 지우다 합쳐짐).
    /// 줄 수가 달라졌으면 짝을 알 수 없으므로 마지막 줄만 맞춘다.
    static func keepingLineEndSpaces(of original: String, in corrected: String) -> String {
        let old = original.components(separatedBy: "\n")
        var new = corrected.components(separatedBy: "\n")
        func split(_ s: String) -> (body: String, tail: String) {
            let tail = String(s.reversed().prefix { $0.isWhitespace }.reversed())
            return (String(s.dropLast(tail.count)), tail)
        }
        if old.count == new.count {
            for i in new.indices { new[i] = split(new[i]).body + split(old[i]).tail }
        } else if let a = old.last, let b = new.last {
            new[new.count - 1] = split(b).body + split(a).tail
        }
        return new.joined(separator: "\n")
    }

    /// 앱 전용 아이콘 글자(유니코드 사설 영역) 하나인지. Slack 은 글머리표를 U+E506 으로 알려 준다 (실측 2026-12-30).
    /// 사용자가 직접 쓸 수 있는 애플 로고(U+F8FF)는 뺀다.
    private static func isIconGlyph(_ c: Character) -> Bool {
        c.unicodeScalars.count == 1 && (0xE000..<0xF8FF).contains(c.unicodeScalars.first!.value)
    }

    /// 줄 머리의 아이콘 글머리표는 원문대로 둔다. AI 가 지우거나 다른 글머리표로 바꾸는데, 화면에서 고를 수 없는 글자라
    /// 그대로 쓰려 하면 위치를 확인하지 못한다. 줄 수가 달라졌으면 짝을 알 수 없어 그대로 둔다.
    static func keepingListGlyphs(of original: String, in corrected: String) -> String {
        let old = original.components(separatedBy: "\n")
        var new = corrected.components(separatedBy: "\n")
        guard old.count == new.count else { return corrected }
        let bullets: Set<Character> = ["•", "◦", "▪", "‣", "·", "–", "-", "*", "●"]
        for i in old.indices {
            let line = old[i].drop { $0.isWhitespace }
            guard let glyph = line.first, isIconGlyph(glyph) else { continue }
            let rest = line.dropFirst().drop { $0.isWhitespace }
            let head = old[i].dropLast(rest.count)   // 들여쓰기 + 글머리표 + 뒤 공백
            var body = new[i].drop { $0.isWhitespace }
            if let first = body.first, first == glyph || bullets.contains(first) && first != rest.first {
                body = body.dropFirst().drop { $0.isWhitespace }
            }
            new[i] = String(head) + String(body)
        }
        return new.joined(separator: "\n")
    }

    /// 붙여 넣은 뒤의 글이 "예상한 글에서 붙여 넣은 자리 바로 뒤 줄바꿈 하나만 빠진" 것인지 (줄이 합쳐짐).
    /// end = 예상한 글에서 붙여 넣은 글이 끝나는 위치 (UTF-16).
    static func lostBreak(expected: String, now: String, at end: Int) -> Bool {
        let ns = expected as NSString
        guard end > 0, end < ns.length, ns.character(at: end) == 0x0A else { return false }
        return same(ns.replacingCharacters(in: NSRange(location: end, length: 1), with: ""), now)
    }

    /// 합쳐진 자리(at)에 줄바꿈을 되살리는 편집: 양옆 글자를 품어 줄바꿈이 붙여 넣는 글 **중간**에 오게 한다.
    /// Slack 은 붙여 넣는 글 끝의 줄바꿈을 버린다 (실측 2026-12-22: ".⏎" 0/2, ".⏎둘" 2/2).
    /// 옆이 공백·줄바꿈이거나 글의 처음·끝이면 위치가 모호하므로 nil.
    static func breakRepair(in now: String, at: Int) -> TextEdit? {
        let ns = now as NSString
        guard at > 0, at < ns.length else { return nil }
        let left = ns.rangeOfComposedCharacterSequence(at: at - 1), right = ns.rangeOfComposedCharacterSequence(at: at)
        let a = ns.substring(with: left), b = ns.substring(with: right)
        guard NSMaxRange(left) == at, right.location == at,
              !a.contains(where: \.isWhitespace), !b.contains(where: \.isWhitespace) else { return nil }
        return TextEdit(range: NSRange(location: left.location, length: left.length + right.length), text: a + "\n" + b)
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

    // MARK: - 목록 번호 (글처럼 읽히지만 고칠 수 없는 장식)

    /// 목록 번호·글머리표처럼 생긴 글인지: "1." "12." "a)" "iv." "•", 앱 전용 아이콘 글자 등
    static func isListMarker(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        if ["•", "◦", "▪", "‣", "·", "–", "-", "*"].contains(t) { return true }
        if t.count == 1, let c = t.first, isIconGlyph(c) { return true }
        return t.range(of: #"^([0-9]{1,3}|[a-zA-Z]|[ivxlcIVXLC]{1,6})[.)]$"#, options: .regularExpression) != nil
    }

    /// 접근성 트리의 글 조각들(앱이 준 순서, 번호인지 표시)을 글에서 차례로 찾아 번호 자리만 돌려준다.
    /// 번호는 줄 머리(앞에 공백만)에 있을 때만 받는다 — 본문의 "1." 과 헷갈리지 않게.
    static func markerRanges(_ pieces: [(text: String, marker: Bool)], in text: String) -> [NSRange] {
        let ns = text.replacingOccurrences(of: "\u{00A0}", with: " ") as NSString
        var cursor = 0, result: [NSRange] = []
        for piece in pieces {
            let wanted = piece.text.replacingOccurrences(of: "\u{00A0}", with: " ").trimmingCharacters(in: .newlines)
            guard !wanted.isEmpty, cursor < ns.length else { continue }
            let found = ns.range(of: wanted, options: .literal, range: NSRange(location: cursor, length: ns.length - cursor))
            guard found.location != NSNotFound else { continue }
            if piece.marker {
                let lineStart = ns.lineRange(for: NSRange(location: found.location, length: 0)).location
                let lead = ns.substring(with: NSRange(location: lineStart, length: found.location - lineStart))
                let gap = ns.substring(with: NSRange(location: cursor, length: found.location - cursor))
                guard lead.allSatisfy(\.isWhitespace), gap.allSatisfy(\.isWhitespace) else { continue }
                result.append(found)
            }
            cursor = NSMaxRange(found)
        }
        return result
    }

    /// 번호 자리를 건드리지 않게 고친 편집. 번호를 그대로 옮겨 적은 부분은 떼어 내고, 번호 바로 뒤에 넣는 공백은
    /// 버리고(화면에는 이미 띄어져 보인다), 번호 바로 뒤를 지울 때는 오른쪽 글자를 품는다. 번호 자체를 바꾸거나 걸쳐서 떼어 낼 수 없으면 nil (쓰지 않는다).
    /// 2026-12-21 Slack: 글로는 "1.팀 원" 으로 읽혀 교정이 "1. 팀원" 으로 고치면 번호를 선택할 수 없어 쓰기가 멈췄다.
    /// why: 쓰지 않기로 한 이유를 받는다(진단 기록용 — 위치·길이만, 글 내용 없음).
    static func avoiding(_ markers: [NSRange], _ edit: TextEdit, in text: String, why: ((String) -> Void)? = nil) -> TextEdit? {
        let ns = text as NSString
        var range = edit.range, new = edit.text
        for m in markers {
            let end = NSMaxRange(m)
            if range.location < m.location, NSMaxRange(range) > end { why?("contains marker \(m.location)+\(m.length)"); return nil }   // 번호를 품은 편집
            if range.location >= m.location, range.location < end {                         // 번호 안에서 시작
                let kept = ns.substring(with: NSRange(location: range.location, length: min(end, NSMaxRange(range)) - range.location))
                guard new.hasPrefix(kept) else { why?("changes marker start \(m.location)+\(m.length)"); return nil }
                new = String(new.dropFirst(kept.count))
                range = NSRange(location: min(end, NSMaxRange(range)), length: max(0, NSMaxRange(range) - end))
            } else if NSMaxRange(range) > m.location, NSMaxRange(range) <= end, range.length > 0 {   // 번호 안에서 끝남
                let kept = ns.substring(with: NSRange(location: m.location, length: NSMaxRange(range) - m.location))
                guard new.hasSuffix(kept) else { why?("changes marker end \(m.location)+\(m.length)"); return nil }
                new = String(new.dropLast(kept.count))
                range = NSRange(location: range.location, length: m.location - range.location)
            }
            // 번호 바로 뒤(사이에 공백만 있을 때도): 넣는 글은 왼쪽(번호)이 아니라 오른쪽 글자에 붙인다. 번호는 고를 수 없어
            // 왼쪽 글자를 품으면 위치를 확인하지 못한다 (2026-12-30 Slack: "3.2. 매일" 에서 "2." 를 지우려다 ".2." 를 골라 멈춤)
            if range.location >= end, isBlank(ns, from: end, to: range.location) {
                new = String(new.drop { $0 == " " || $0 == "\t" })
                if range.length == 0, new.isEmpty { why?("only space after marker \(m.location)+\(m.length)"); return nil }
                if range.length == 0 || new.isEmpty {
                    var next = NSMaxRange(range)
                    if new.isEmpty { while next < ns.length, isBlank(ns, from: next, to: next + 1) { next += 1 } }   // 지우기: 뒤 공백까지
                    guard next < ns.length, ns.character(at: next) != 0x0A else { why?("nothing right of marker \(m.location)+\(m.length)"); return nil }
                    let c = ns.rangeOfComposedCharacterSequence(at: next)
                    range = NSRange(location: range.location, length: NSMaxRange(c) - range.location)
                    new += ns.substring(with: c)
                }
            }
            // 번호 바로 앞이나 번호 안에 넣기 (예: "1." → "10.") — 둘 다 번호를 바꾸거나 고를 수 없는 자리에 붙는다
            if range.length == 0, range.location >= m.location, range.location < end { why?("insert at or inside marker \(m.location)+\(m.length)"); return nil }
        }
        guard range.length > 0 || !new.isEmpty, ns.substring(with: range) != new else { why?("nothing left after trimming"); return nil }
        return TextEdit(range: range, text: new)
    }

    /// 그 사이가 비었거나 같은 줄의 공백뿐인지
    private static func isBlank(_ ns: NSString, from start: Int, to end: Int) -> Bool {
        ns.substring(with: NSRange(location: start, length: end - start)).allSatisfy { $0.isWhitespace && !$0.isNewline }
    }

    /// 편집 목록(앞에서부터)에 적용. 번호를 피하느라 넓어진 편집이 앞 편집과 겹치면 뒤의 것을 뺀다.
    static func avoiding(_ markers: [NSRange], _ edits: [TextEdit], in text: String, why: ((TextEdit, String) -> Void)? = nil) -> [TextEdit] {
        var result: [TextEdit] = []
        for edit in edits {
            guard let e = avoiding(markers, edit, in: text, why: { why?(edit, $0) }) else { continue }
            if let last = result.last, e.range.location < NSMaxRange(last.range) { why?(edit, "overlaps previous edit"); continue }
            result.append(e)
        }
        return result
    }

    /// 범위(교정 단위)마다 번호를 피한 편집과, 그 편집대로 고친 그 범위의 글.
    /// 번호 바로 뒤를 지우는 편집은 오른쪽 글자를 품어 범위 밖까지 나갈 수 있다 (예: "1.2. 글" 에서 "1.2." 만 선택).
    /// 쓸 편집은 넓힌 그대로 두고, 범위의 글을 만들 때는 밖에서 품은 부분을 뺀다. 앞 범위의 편집과 겹치면 뒤의 것을 뺀다.
    static func avoiding(
        _ markers: [NSRange], perTarget: [[TextEdit]], targets: [NSRange], in text: String, why: ((TextEdit, String) -> Void)? = nil
    ) -> (edits: [[TextEdit]], corrected: [String]) {
        let ns = text as NSString
        var edits: [[TextEdit]] = [], corrected: [String] = [], end = 0
        for (target, raw) in zip(targets, perTarget) {
            let kept = avoiding(markers, raw, in: text, why: why).filter {
                guard $0.range.location < end else { return true }
                why?($0, "overlaps previous target")
                return false
            }
            if let last = kept.last { end = max(end, NSMaxRange(last.range)) }
            edits.append(kept)
            corrected.append(TextDiff.apply(kept.map { inside(target, $0, in: ns) }, to: ns.substring(with: target)))
        }
        return (edits, corrected)
    }

    /// 범위 기준 위치로 옮긴 편집. 범위 밖에서 품은 글자는 새 글의 끝에도 그대로 있으므로 양쪽에서 뺀다.
    private static func inside(_ target: NSRange, _ edit: TextEdit, in ns: NSString) -> TextEdit {
        let limit = NSMaxRange(target), start = min(edit.range.location, limit), end = min(NSMaxRange(edit.range), limit)
        var new = edit.text
        if NSMaxRange(edit.range) > limit {
            let outside = ns.substring(with: NSRange(location: limit, length: NSMaxRange(edit.range) - limit))
            new = String(new.dropLast(zip(new.reversed(), outside.reversed()).prefix { $0 == $1 }.count))
        }
        return TextEdit(range: NSRange(location: start - target.location, length: end - start), text: new)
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
