import Foundation

/// 교정 알림의 위치 (순수 함수, Cocoa 좌표). 글을 가리지 않도록 입력창 바깥에 둔다.
enum HUDLayout {
    struct Place: Equatable {
        let origin: CGPoint
        /// 펼칠 때 위로 자라는지 (아래쪽 끝이 그대로). 아니면 아래로 자란다
        let growsUp: Bool
    }

    private static let gap: CGFloat = 6

    /// 입력창 위 → 아래 → (둘 다 자리가 없는 큰 입력창) 오른쪽 아래 안쪽 구석. 입력창을 모르면 화면 오른쪽 위. 오른쪽 끝을 맞춘다.
    static func place(size: CGSize, field: CGRect?, screen: CGRect) -> Place {
        guard let field = field?.intersection(screen), !field.isNull, field.width >= 10, field.height >= 10 else {
            return Place(origin: CGPoint(x: screen.maxX - size.width - 12, y: screen.maxY - size.height - 8), growsUp: false)
        }
        let x = clampX(field.maxX - size.width, size.width, screen)
        if field.maxY + gap + size.height <= screen.maxY {
            return Place(origin: CGPoint(x: x, y: field.maxY + gap), growsUp: true)
        }
        if field.minY - gap - size.height >= screen.minY {
            return Place(origin: CGPoint(x: x, y: field.minY - gap - size.height), growsUp: false)
        }
        return Place(origin: CGPoint(x: clampX(field.maxX - size.width - 8, size.width, screen), y: field.minY + 8), growsUp: true)
    }

    /// 펼친 크기: 오른쪽 끝과 입력창 쪽 끝을 그대로 둔다
    static func expanded(_ size: CGSize, from pill: CGRect, growsUp: Bool, screen: CGRect) -> CGRect {
        let y = growsUp ? pill.minY : pill.maxY - size.height
        return CGRect(
            x: clampX(pill.maxX - size.width, size.width, screen),
            y: max(screen.minY + 4, min(y, screen.maxY - size.height - 4)), width: size.width, height: size.height
        )
    }

    private static func clampX(_ x: CGFloat, _ width: CGFloat, _ screen: CGRect) -> CGFloat {
        max(screen.minX + 4, min(x, screen.maxX - width - 4))
    }
}

/// 알림을 언제 펼치고 닫을지. 우연히 마우스 밑에 뜬 것은 움직이기 전까지 펼치지 않는다.
struct HUDHover {
    enum Step: Equatable { case none, expand, close }

    private static let shows: TimeInterval = 1.5
    private static let leaves: TimeInterval = 0.4
    private var deadline: Date
    private var expanded = false

    init(now: Date) { deadline = now.addingTimeInterval(Self.shows) }

    mutating func step(now: Date, inside: Bool, moved: Bool) -> Step {
        guard inside, moved else { return now >= deadline ? .close : .none }
        deadline = max(expanded ? .distantPast : deadline, now.addingTimeInterval(Self.leaves))
        guard !expanded else { return .none }
        expanded = true
        return .expand
    }
}
