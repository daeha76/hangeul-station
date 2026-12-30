// 마크다운 원문 편집 칸. 계산은 MarkdownKit이 하고 여기서는 화면에 반영한다.
import AppKit
import MarkdownKit

final class MarkdownTextView: NSTextView {
    /// 이보다 긴 글은 칠 때마다 전체를 다시 칠하면 느려져 색을 넣지 않는다
    private static let highlightLimit = 200_000
    private static let bodyFont = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    private static let boldFont = NSFont.monospacedSystemFont(ofSize: 14, weight: .bold)

    static func make() -> MarkdownTextView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        let view = MarkdownTextView(frame: .zero)
        view.isRichText = false
        view.allowsUndo = true
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        // 원문을 몰래 바꾸는 자동 고침은 모두 끈다(따옴표·줄표가 바뀌면 문법이 깨진다)
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.font = bodyFont
        view.textColor = .textColor
        view.backgroundColor = .textBackgroundColor
        view.textContainerInset = NSSize(width: 16, height: 16)
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.3
        view.defaultParagraphStyle = paragraph
        view.typingAttributes = view.baseAttributes
        scroll.documentView = view
        scroll.contentView.postsBoundsChangedNotifications = true
        return view
    }

    private var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: Self.bodyFont, .foregroundColor: NSColor.textColor, .paragraphStyle: defaultParagraphStyle ?? .default]
    }

    func load(_ text: String) {
        textStorage?.setAttributedString(NSAttributedString(string: text, attributes: baseAttributes))
        typingAttributes = baseAttributes
        setSelectedRange(NSRange(location: 0, length: 0))
    }

    /// 한글 조합 중에는 건드리지 않는다(조합이 끊긴다)
    func highlight() {
        guard let storage = textStorage, !hasMarkedText(), storage.length <= Self.highlightLimit else { return }
        storage.beginEditing()
        storage.setAttributes(baseAttributes, range: NSRange(location: 0, length: storage.length))
        for span in MarkdownSyntax.spans(in: string) { storage.addAttributes(Self.style(span.kind), range: span.range) }
        storage.endEditing()
        typingAttributes = baseAttributes
    }

    private static func style(_ kind: MarkdownSyntax.Kind) -> [NSAttributedString.Key: Any] {
        switch kind {
        case .heading: [.font: boldFont, .foregroundColor: NSColor.controlAccentColor]
        case .strong: [.font: boldFont]
        case .emphasis: [.obliqueness: 0.15]
        case .code: [.foregroundColor: NSColor.systemBrown]
        case .marker: [.foregroundColor: NSColor.controlAccentColor]
        case .quote: [.foregroundColor: NSColor.secondaryLabelColor]
        case .link: [.foregroundColor: NSColor.linkColor]
        }
    }

    // MARK: 쓰기 도움

    override func insertNewline(_ sender: Any?) {
        if let edit = MarkdownEditing.newline(in: string as NSString, selection: selectedRange()) { apply(edit) }
        else { super.insertNewline(sender) }
    }

    @objc func toggleBold(_ sender: Any?) { wrap("**") }
    @objc func toggleItalic(_ sender: Any?) { wrap("*") }
    @objc func toggleHeading(_ sender: Any?) { linePrefix("# ") }
    @objc func toggleList(_ sender: Any?) { linePrefix("- ") }
    @objc func toggleTask(_ sender: Any?) { linePrefix("- [ ] ") }
    @objc func toggleQuote(_ sender: Any?) { linePrefix("> ") }

    private func wrap(_ mark: String) {
        apply(MarkdownEditing.toggleWrap(mark, in: string as NSString, selection: selectedRange()))
    }

    private func linePrefix(_ prefix: String) {
        apply(MarkdownEditing.toggleLinePrefix(prefix, in: string as NSString, selection: selectedRange()))
    }

    /// 실행 취소와 "고침" 표시가 이어지도록 사용자가 친 것과 같은 길로 바꾼다
    private func apply(_ edit: TextEdit) {
        guard shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }
        textStorage?.replaceCharacters(in: edit.range, with: NSAttributedString(string: edit.replacement, attributes: baseAttributes))
        didChangeText()
        setSelectedRange(edit.selection)
        scrollRangeToVisible(edit.selection)
    }

    // MARK: 단축키
    // 메뉴의 실행 취소·찾기는 HWP 편집기가 키를 직접 받도록 비워 두었다(MainMenu). 그래서 여기서 받는다.

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        // 한글 입력 상태에서도 같은 자리의 키로 알아보게 키 자리(keyCode)로 본다
        switch (event.keyCode, flags) {
        case (6, .command): undoManager?.undo()                    // ⌘Z
        case (6, [.command, .shift]): undoManager?.redo()          // ⇧⌘Z
        case (11, .command): toggleBold(nil)                       // ⌘B
        case (34, .command): toggleItalic(nil)                     // ⌘I
        case (3, .command): find(.showFindInterface)               // ⌘F
        case (5, .command): find(.nextMatch)                       // ⌘G
        case (5, [.command, .shift]): find(.previousMatch)         // ⇧⌘G
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    private func find(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
    }
}
