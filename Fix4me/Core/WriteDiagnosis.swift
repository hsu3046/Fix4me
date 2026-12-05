import Foundation

/// 쓰기가 예상과 다를 때 무엇이 달랐는지 — 글 내용 없이 위치·길이·글자 종류만 (순수 함수).
///   /usr/bin/log show --last 1d --predicate 'subsystem == "com.aib.fix4me" AND category == "write"'
enum WriteDiagnosis {
    static func describe(value: String, expected: String, now: String, edit: TextEdit, mapping: EditorText.Mapping) -> String {
        let pasted = edit.text
        var parts = [
            "edit=\(edit.range.location)+\(edit.range.length)→\(pasted.utf16.count)",
            "pasteEdges=\(edgeKind(pasted.first))/\(edgeKind(pasted.last))",
            "mapping=\(mapping)",
            "len value=\(value.utf16.count) expected=\(expected.utf16.count) now=\(now.utf16.count)",
            "newlines value=\(count(value, \.isNewline)) expected=\(count(expected, \.isNewline)) now=\(count(now, \.isNewline))",
        ]
        let d = difference(expected, now)
        parts.append("diff at=\(d.at - edit.range.location) expectedHas=\(classes(d.expected)) nowHas=\(classes(d.now))")
        parts.append(now == value ? "now=value" : "now≠value")
        return parts.joined(separator: " ")
    }

    /// 앞뒤 공통 부분을 뺀 가운데 (UTF-16 위치)
    static func difference(_ a: String, _ b: String) -> (at: Int, expected: String, now: String) {
        let x = Array(a), y = Array(b)
        var p = 0
        while p < min(x.count, y.count), x[p] == y[p] { p += 1 }
        var s = 0
        while s < min(x.count, y.count) - p, x[x.count - 1 - s] == y[y.count - 1 - s] { s += 1 }
        return (String(x[0..<p]).utf16.count, String(x[p..<(x.count - s)]), String(y[p..<(y.count - s)]))
    }

    /// 글자 종류별 개수: s=공백 n=줄바꿈 p=문장부호 t=그 밖의 글자
    static func classes(_ s: String) -> String {
        let sp = count(s) { $0.isWhitespace && !$0.isNewline }, nl = count(s, \.isNewline)
        let pu = count(s) { $0.isPunctuation }, other = s.count - sp - nl - pu
        return "s\(sp)n\(nl)p\(pu)t\(other)"
    }

    private static func edgeKind(_ c: Character?) -> String {
        guard let c else { return "empty" }
        return c.isNewline ? "newline" : c.isWhitespace ? "space" : "text"
    }

    private static func count(_ s: String, _ test: (Character) -> Bool) -> Int { s.reduce(0) { $0 + (test($1) ? 1 : 0) } }
}
