import SwiftUI

/// 원문은 취소선, 고친 글은 강조해서 보여 주는 글
enum DiffText {
    static func inline(_ segments: [TextDiff.Segment]) -> AttributedString {
        var out = AttributedString()
        var afterRemoval = false
        for segment in segments {
            switch segment {
            case let .same(t): out += AttributedString(t)
            case let .removed(t): out += removed(t)
            case let .added(t):
                // 화면에서만 살짝 띄운다 (취소선과 고친 글이 붙으면 한 단어로 읽힌다)
                if afterRemoval { out += AttributedString("\u{2009}") }
                out += added(t)
            }
            if case .removed = segment { afterRemoval = true } else { afterRemoval = false }
        }
        return out
    }

    /// 거의 다 바뀌면 원문 전체 → 고친 글 전체, 아니면 단어별 비교
    static func comparison(old: String, new: String) -> AttributedString {
        let segments = TextDiff.segments(old: old, new: new)
        return TextDiff.isMostlyChanged(segments) ? removed(old) + AttributedString("\n") + added(new) : inline(segments)
    }

    static func removed(_ t: String) -> AttributedString {
        var a = AttributedString(t)
        a.strikethroughStyle = .single
        a.foregroundColor = .red
        return a
    }

    static func added(_ t: String) -> AttributedString {
        var a = AttributedString(t)
        a.inlinePresentationIntent = .stronglyEmphasized
        a.foregroundColor = .green
        return a
    }
}
