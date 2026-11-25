import AppKit
import SwiftUI

enum HUDState: Equatable {
    struct Change: Equatable { let original: String, corrected: String }

    case working(String)   // 진행 문구 (강도별: 문법 교정 중… / 문장 개선 중…)
    case done(count: Int, changes: [Change])
    case noChange
    case reverted
    case error(String)
}

/// 입력창 바깥에 뜨는 한 줄 알림. 글을 가리지 않고, 포커스를 빼앗지 않고, 클릭도 통과시킨다.
/// 고친 뒤에는 마우스를 올리면 무엇이 바뀌었는지 펼친다.
@MainActor
final class HUDController {
    private let panel: NSPanel
    private let hosting = NSHostingView(rootView: HUDView(state: .working(""), expanded: false))
    private var loop: Task<Void, Never>?

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 40),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered, defer: true
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = hosting
    }

    /// field: 입력창에서 보이는 영역(Cocoa 좌표). 모르면 화면 오른쪽 위.
    func show(_ state: HUDState, near field: NSRect?) {
        loop?.cancel()
        hosting.rootView = HUDView(state: state, expanded: false)
        let size = hosting.fittingSize
        let screen = field.flatMap { f in NSScreen.screens.max { area($0.frame, f) < area($1.frame, f) } } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let place = HUDLayout.place(size: size, field: field, screen: visible)
        panel.setFrame(NSRect(origin: place.origin, size: size), display: true)
        panel.orderFrontRegardless()

        switch state {
        case .working: return   // 진행 중에는 자동으로 숨기지 않는다
        case .done: follow(state, place: place, screen: visible)
        case .noChange, .reverted: hide(after: .seconds(1.5))
        case .error: hide(after: .seconds(4))   // 읽을 시간을 더 준다
        }
    }

    private func area(_ a: NSRect, _ b: NSRect) -> CGFloat {
        let r = a.intersection(b)
        return r.isNull ? 0 : r.width * r.height
    }

    private func hide(after delay: Duration) {
        loop = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.panel.orderOut(nil)
        }
    }

    /// 마우스를 올리면 펼치고, 벗어나면 잠시 뒤 닫는다
    private func follow(_ state: HUDState, place: HUDLayout.Place, screen: NSRect) {
        let start = NSEvent.mouseLocation
        var hover = HUDHover(now: .now)
        loop = Task { [weak self] in
            while !Task.isCancelled, let self {
                let mouse = NSEvent.mouseLocation
                switch hover.step(now: .now, inside: panel.frame.insetBy(dx: -4, dy: -4).contains(mouse), moved: mouse != start) {
                case .none: break
                case .expand:
                    let pill = panel.frame
                    hosting.rootView = HUDView(state: state, expanded: true)
                    panel.setFrame(HUDLayout.expanded(hosting.fittingSize, from: pill, growsUp: place.growsUp, screen: screen), display: true)
                case .close:
                    panel.orderOut(nil)
                    return
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }
}

struct HUDView: View {
    let state: HUDState
    let expanded: Bool

    var body: some View {
        if case let .done(_, changes) = state, expanded {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(changes.prefix(3).enumerated()), id: \.offset) { _, c in
                    Text(DiffText.comparison(old: c.original, new: c.corrected)).lineLimit(8)
                }
                if changes.count > 3 { Text("외 \(changes.count - 3)곳").foregroundStyle(.secondary) }
                Text("되돌리기 \(HotKeyCenter.revert.label)").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .font(.system(size: 13)).lineSpacing(3)
            .padding(12)
            .frame(width: 380, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        } else {
            HStack(spacing: 6) {
                icon.font(.system(size: 12))
                Text(title).font(.system(size: 12, weight: .medium))
                if case .done = state {
                    Text(HotKeyCenter.revert.label).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .frame(maxWidth: 360, alignment: .leading)
            .fixedSize()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
        }
    }

    @ViewBuilder private var icon: some View {
        switch state {
        case .working: ProgressView().controlSize(.mini)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .noChange: Image(systemName: "hand.thumbsup.fill").foregroundStyle(.blue)
        case .reverted: Image(systemName: "arrow.uturn.backward.circle.fill").foregroundStyle(.orange)
        case .error: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
        }
    }

    private var title: String {
        switch state {
        case let .working(title): title
        case let .done(count, _): "\(count)곳"
        case .noChange: "고칠 곳 없음"
        case .reverted: "되돌렸어요"
        case let .error(message): message
        }
    }
}
