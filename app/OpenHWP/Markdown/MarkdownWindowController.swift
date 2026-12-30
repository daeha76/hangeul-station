// 마크다운 창: 왼쪽 글(원문), 오른쪽 꾸민 화면. 보기 / 나란히 / 편집을 위쪽 단추로 바꾼다.
import AppKit
import MarkdownKit

@MainActor
final class MarkdownWindowController: NSWindowController, NSTextViewDelegate, NSToolbarDelegate, NSUserInterfaceValidations {
    enum Mode: Int, CaseIterable {
        case read, split, write
        var title: String { ["보기", "나란히", "편집"][rawValue] }
    }

    let editor = MarkdownTextView.make()
    let preview = MarkdownPreview()
    private let split = NSSplitView()
    private let status = NSTextField(labelWithString: "")
    private lazy var modeControl = NSSegmentedControl(labels: Mode.allCases.map(\.title), trackingMode: .selectOne,
                                                      target: self, action: #selector(modeChanged(_:)))
    private(set) var mode: Mode
    private var lastWritingMode = Mode.split
    private var encoding = TextFile.Encoding.utf8
    private var refresh: Task<Void, Never>?

    var text: String { editor.string }

    init(mode: Mode) {
        self.mode = mode
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 560, height: 360)
        super.init(window: window)
        shouldCascadeWindows = true
        layOut(window)
        let toolbar = NSToolbar(identifier: "markdown")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.center()
        editor.delegate = self
        apply(mode)
        NotificationCenter.default.addObserver(self, selector: #selector(textStored(_:)),
                                               name: NSTextStorage.didProcessEditingNotification, object: editor.textStorage)
        NotificationCenter.default.addObserver(self, selector: #selector(editorScrolled(_:)),
                                               name: NSView.boundsDidChangeNotification,
                                               object: editor.enclosingScrollView?.contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("코드로만 생성") }

    private func layOut(_ window: NSWindow) {
        guard let content = window.contentView, let scroll = editor.enclosingScrollView else { return }
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(scroll)
        split.addArrangedSubview(preview.webView)
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        for view in [split, status] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: content.topAnchor),
            split.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            status.topAnchor.constraint(equalTo: split.bottomAnchor, constant: 4),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            status.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -12),
            status.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -5),
        ])
    }

    // MARK: 내용

    func show(_ file: TextFile) {
        encoding = file.encoding
        editor.load(file.text)
        contentChanged(after: .zero)
    }

    func showEncoding(_ encoding: TextFile.Encoding) {
        self.encoding = encoding
        updateStatus()
    }

    /// textDidChange는 실행 취소 때 오지 않아(미리보기가 옛 글로 남았다) 글자가 바뀐 것 자체를 본다
    @objc private func textStored(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
        contentChanged(after: .milliseconds(150))
    }

    func undoManager(for view: NSTextView) -> UndoManager? { (document as? NSDocument)?.undoManager }

    /// 글이 멈추면 색과 미리보기를 새로 그린다. 해석은 메인 스레드 밖에서 한다
    private func contentChanged(after delay: Duration) {
        refresh?.cancel()
        refresh = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            editor.highlight()
            updateStatus()
            await showLatest()
        }
    }

    private func showLatest() async {
        await preview.show(text, folder: (document as? NSDocument)?.fileURL?.deletingLastPathComponent())
    }

    private func updateStatus() {
        let count = text.count
        status.stringValue = "\(count.formatted())자 · \(encoding.rawValue)"
    }

    @objc private func editorScrolled(_ notification: Notification) {
        guard mode == .split, let clip = notification.object as? NSClipView, let content = clip.documentView else { return }
        let range = content.frame.height - clip.bounds.height
        if range > 0 { preview.scroll(to: min(1, max(0, clip.bounds.minY / range))) }
    }

    // MARK: 화면 바꾸기

    func toggleReading() { apply(mode == .read ? lastWritingMode : .read) }

    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        if let mode = Mode(rawValue: sender.selectedSegment) { apply(mode) }
    }

    func apply(_ mode: Mode) {
        self.mode = mode
        if mode != .read { lastWritingMode = mode }
        editor.enclosingScrollView?.isHidden = mode == .read
        preview.webView.isHidden = mode == .write
        split.adjustSubviews()
        if mode == .split { split.setPosition(split.bounds.width / 2, ofDividerAt: 0) }
        modeControl.selectedSegment = mode.rawValue
        window?.makeFirstResponder(mode == .read ? preview.webView : editor)
        window?.toolbar?.validateVisibleItems()
    }

    // MARK: 내보내기

    func exportPDF(to url: URL) async throws {
        await showLatest()
        try await preview.exportPDF(to: url)
    }

    func print(title: String, window: NSWindow) async {
        await showLatest()
        preview.print(title: title, window: window)
    }

    // MARK: 도구 막대

    private struct Tool { let id, title, symbol: String; let action: Selector }
    private static let tools = [
        Tool(id: "heading", title: "제목", symbol: "number", action: #selector(MarkdownTextView.toggleHeading(_:))),
        Tool(id: "bold", title: "굵게 (⌘B)", symbol: "bold", action: #selector(MarkdownTextView.toggleBold(_:))),
        Tool(id: "italic", title: "기울임 (⌘I)", symbol: "italic", action: #selector(MarkdownTextView.toggleItalic(_:))),
        Tool(id: "list", title: "목록", symbol: "list.bullet", action: #selector(MarkdownTextView.toggleList(_:))),
        Tool(id: "task", title: "할 일", symbol: "checklist", action: #selector(MarkdownTextView.toggleTask(_:))),
        Tool(id: "quote", title: "인용", symbol: "text.quote", action: #selector(MarkdownTextView.toggleQuote(_:))),
    ]
    private static let modeItem = NSToolbarItem.Identifier("mode")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.tools.map { NSToolbarItem.Identifier($0.id) } + [.flexibleSpace, Self.modeItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        if id == Self.modeItem {
            item.label = "화면"
            item.view = modeControl
            return item
        }
        guard let tool = Self.tools.first(where: { $0.id == id.rawValue }) else { return nil }
        item.label = tool.title
        item.toolTip = tool.title
        item.image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.title)
        item.isBordered = true
        item.target = self
        item.action = #selector(runTool(_:))
        return item
    }

    @objc private func runTool(_ sender: NSToolbarItem) {
        guard let tool = Self.tools.first(where: { $0.id == sender.itemIdentifier.rawValue }) else { return }
        window?.makeFirstResponder(editor)
        NSApp.sendAction(tool.action, to: editor, from: sender)
    }

    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(runTool(_:)) ? mode != .read : true
    }
}
