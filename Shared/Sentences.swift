import Foundation

/// 문장 나누기 (순수 함수, UTF-16 위치). 보내는 때를 정하고, 이미 고친 문장을 알아보는 데 쓴다.
enum Sentences {
    struct Piece: Equatable {
        /// 앞뒤 공백을 뺀 문장 본문
        let range: NSRange
        /// 끝났는지 (끝 문장부호 또는 줄바꿈). 마지막 조각은 아직 쓰는 중일 수 있다
        let isComplete: Bool
    }

    private static let enders: Set<Character> = [".", "?", "!", "。", "？", "！", "…", "‼", "⁉"]
    private static let fullWidth: Set<Character> = ["。", "？", "！"]
    /// 문장부호 뒤에 붙어도 같은 문장으로 보는 닫는 기호
    private static let closers: Set<Character> = ["\"", "'", "”", "’", ")", "）", "」", "』", "]", "】", "》", "〉"]

    static func split(_ text: String) -> [Piece] {
        var pieces: [Piece] = []
        let chars = Array(text)
        var offsets: [Int] = [0]   // 글자 i 의 UTF-16 시작
        offsets.reserveCapacity(chars.count + 1)
        for c in chars { offsets.append(offsets.last! + c.utf16.count) }

        var start: Int?   // 지금 문장의 첫 글자
        var i = 0
        func close(_ end: Int, complete: Bool) {
            guard let s = start else { return }
            var e = end
            while e > s, chars[e - 1].isWhitespace { e -= 1 }
            if e > s { pieces.append(Piece(range: NSRange(location: offsets[s], length: offsets[e] - offsets[s]), isComplete: complete)) }
            start = nil
        }
        while i < chars.count {
            let c = chars[i]
            if c.isNewline { close(i, complete: true); i += 1; continue }
            if start == nil {
                if !c.isWhitespace { start = i }
                i += 1
                continue
            }
            if enders.contains(c) {
                var j = i + 1
                while j < chars.count, enders.contains(chars[j]) || closers.contains(chars[j]) { j += 1 }
                // 끝 문장부호 뒤가 공백·줄바꿈·글의 끝일 때만 문장이 끝난다 (3.5, example.com 은 이어진다).
                // 일본어·중국어의 전각 문장부호는 띄어 쓰지 않으므로 바로 끝난다
                if j == chars.count || chars[j].isWhitespace || fullWidth.contains(c) {
                    close(j, complete: true)
                    i = j
                    continue
                }
                i = j
                continue
            }
            i += 1
        }
        close(chars.count, complete: false)
        return pieces
    }

    /// 고친 문장을 사용자가 조금 손본 것인지 (앞뒤 공통 부분이 긴 쪽의 60% 이상)
    static func isEdit(_ a: String, of b: String) -> Bool {
        if a == b { return true }
        let x = Array(a), y = Array(b), longer = max(x.count, y.count)
        guard longer >= 6 else { return false }
        var p = 0
        while p < min(x.count, y.count), x[p] == y[p] { p += 1 }
        var s = 0
        while s < min(x.count, y.count) - p, x[x.count - 1 - s] == y[y.count - 1 - s] { s += 1 }
        return Double(p + s) >= Double(longer) * 0.6
    }
}

/// 미리 교정을 보내는 때: 끝난 문장으로 끝나면 1.2초, 쓰는 중인 조각(문장부호 없이 끝나는 채팅 등)이면 3초 멈춘 뒤
enum SentencePlan {
    static let completeIdle: TimeInterval = 1.2
    static let tailIdle: TimeInterval = 3.0
}
