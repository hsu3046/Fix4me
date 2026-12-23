import AppKit
import SwiftUI

/// 붙여넣기 교정 칸. 붙여 넣으면 마지막으로 누른 강도로 바로 고친다. 다른 강도는 아래 버튼, 쓴 글은 ⌘↩(마지막 강도). 고친 부분은 옅게 칠한다.
/// SwiftUI TextEditor 는 붙여넣기를 구별할 수 없어서 NSTextView 를 쓴다.
struct PasteTextBox: NSViewRepresentable {
    let corrector: PasteCorrector

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = PasteTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        guard let view = scroll.documentView as? PasteTextView else { return scroll }
        view.delegate = context.coordinator
        view.isRichText = false            // 붙여 넣을 때 글꼴·색은 버리고 글만
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.font = Self.font
        view.textColor = .labelColor
        view.typingAttributes = Self.baseAttributes
        view.textContainerInset = .zero
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.onPaste = { [weak coordinator = context.coordinator] view in coordinator?.paste(into: view) }
        view.onSubmit = { [weak coordinator = context.coordinator] in coordinator?.correct() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.corrector = corrector
        guard let view = scroll.documentView as? PasteTextView else { return }
        view.isEditable = !corrector.isWorking
        // 칸의 글은 모델이 정한다 (고친 결과·원문으로). 타자로 바뀐 글은 이미 같다
        if view.string != corrector.text {
            context.coordinator.undo.removeAllActions()   // 옛 글 기준의 되돌리기가 새 글을 망치지 않게
            view.string = corrector.text
            view.setSelectedRange(NSRange(location: (corrector.text as NSString).length, length: 0))
        }
        Self.paint(view, highlights: corrector.highlights)
    }

    func makeCoordinator() -> Coordinator { Coordinator(corrector: corrector) }

    private static let font = NSFont.systemFont(ofSize: 13)
    private static var baseAttributes: [NSAttributedString.Key: Any] { [.font: font, .foregroundColor: NSColor.labelColor] }

    /// 고친 부분만 옅게 칠한다 (글 끝을 넘는 범위는 버린다)
    private static func paint(_ view: NSTextView, highlights: [NSRange]) {
        guard let storage = view.textStorage else { return }
        let whole = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.removeAttribute(.backgroundColor, range: whole)
        for range in highlights where NSMaxRange(range) <= storage.length {
            storage.addAttribute(.backgroundColor, value: NSColor.systemGreen.withAlphaComponent(0.22), range: range)
        }
        storage.endEditing()
        view.typingAttributes = baseAttributes   // 칠한 색이 새로 치는 글에 번지지 않게
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var corrector: PasteCorrector
        /// 이 칸만의 되돌리기 (설정 창의 다른 입력과 섞이지 않게)
        let undo = UndoManager()
        init(corrector: PasteCorrector) { self.corrector = corrector }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            corrector.edited(view.string)
        }

        /// 쓰는 중이 아니면 칸을 비우고 받아 마지막 강도로 바로 고친다. 칸에서 글을 쓰던 중이면 넣기만 한다
        /// (쓰던 글이 갑자기 바뀌지 않게 — 고치는 것은 버튼·⌘↩).
        func paste(into view: PasteTextView) {
            let fresh = corrector.replacesOnPaste
            if fresh {
                undo.removeAllActions()
                corrector.clearForPaste()
                view.string = ""
            }
            view.pasteNormally()
            if fresh { correct() }   // 글이 아닌 것(이미지 등)을 붙여 넣어 칸이 비었으면 보내지 않는다
        }

        func correct() {
            let corrector = corrector
            Task { await corrector.correct(corrector.lastLevel) }
        }
    }
}

class PasteTextView: NSTextView {
    var onPaste: ((PasteTextView) -> Void)?
    var onSubmit: (() -> Void)?

    override func paste(_ sender: Any?) {
        guard isEditable, let onPaste else { return super.paste(sender) }
        onPaste(self)
    }

    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }

    /// 붙여넣기 본래 동작 (선택 자리에 넣고, 되돌리기·변경 알림도 그대로)
    func pasteNormally() { super.paste(nil) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // ⌘↩ = 지금 칸의 글 고치기
        if window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.keyCode == 36 || event.keyCode == 76 {
            onSubmit?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
