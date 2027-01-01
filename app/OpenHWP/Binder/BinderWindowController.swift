// 묶음 창: 왼쪽 목록(BinderSidebar) + 오른쪽 넘겨보기(PDFView). 여러 문서가 한 권처럼 이어진다.
import AppKit
import BinderKit
import PDFKit
import UniformTypeIdentifiers

/// 어디를 누르고 있든 Page Up/Down·Home·End로 쪽을 넘긴다(목록이나 쪽 화면이 키를 먼저 가져가지 않게).
private final class BinderWindow: NSWindow {
    var onKey: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, attachedSheet == nil, onKey?(event) == true { return }
        super.sendEvent(event)
    }
}

@MainActor
final class BinderWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    private let binder: BinderDocument
    let sidebar: BinderSidebar
    let pdfView = PDFView()
    private let empty = NSTextField(wrappingLabelWithString: "")
    private let modes = NSSegmentedControl(labels: ["한 쪽", "이어서", "두 쪽"], trackingMode: .selectOne, target: nil, action: nil)
    /// 화면에 이어 붙인 쪽 (pdfView 문서의 쪽 번호와 같은 자리)
    private(set) var shown: [(item: BinderItem, page: BinderPage)] = []

    init(binder: BinderDocument) {
        self.binder = binder
        sidebar = BinderSidebar(binder: binder)
        let window = BinderWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 820),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
        window.minSize = NSSize(width: 640, height: 420)
        super.init(window: window)
        shouldCascadeWindows = true

        let split = NSSplitViewController()
        let left = NSSplitViewItem(sidebarWithViewController: sidebar)
        left.minimumThickness = 240
        left.maximumThickness = 420
        split.addSplitViewItem(left)
        split.addSplitViewItem(NSSplitViewItem(viewController: makeContent()))
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1180, height: 820))
        window.center()
        window.delegate = self
        window.onKey = { [weak self] in self?.handle($0) ?? false }

        let toolbar = NSToolbar(identifier: "BinderToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        window.toolbar = toolbar

        sidebar.onSelect = { [weak self] in self?.go(to: $0, $1) }
        binder.onChange = { [weak self] in self?.reload() }
        binder.onNotice = { [weak self] in self?.notify($0) }
        binder.askBrokenMove = { [weak self] in self?.ask($0, then: $1) }
        binder.askSave = { [weak self] made in
            guard let window = self?.window else { return nil }
            return await made.ask(in: window)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged(_:)), name: .PDFViewPageChanged, object: pdfView)
        reload()
    }

    private func ask(_ move: PageMove, then answer: @escaping ([Int]?) -> Void) {
        guard let window, let first = move.broken.first else { return }
        let alert = NSAlert()
        alert.messageText = "이어진 글이 끊겨요"
        alert.informativeText = "\(first - 1)쪽 끝과 \(first)쪽 처음은 한 문단이나 표로 이어져 있어요."
            + (move.broken.count > 1 ? " 이런 곳이 \(move.broken.count)군데예요." : "")
            + (move.together == nil ? "" : " 이어진 쪽을 붙여 둔 채로 옮길 수도 있어요.")
            + " (쪽 번호는 원래 문서 기준)"
        var choices: [[Int]?] = [move.after, nil]
        if let together = move.together {
            alert.addButton(withTitle: "붙여 둔 채로 옮기기")
            choices.insert(together, at: 0)
        }
        alert.addButton(withTitle: "끊고 옮기기")
        alert.addButton(withTitle: "취소")
        alert.beginSheetModal(for: window) { response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            answer(choices.indices.contains(index) ? choices[index] : nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("코드로만 생성") }

    private func makeContent() -> NSViewController {
        pdfView.displayMode = .singlePage
        pdfView.autoScales = true
        pdfView.displaysPageBreaks = true
        pdfView.backgroundColor = .underPageBackgroundColor
        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        empty.font = .systemFont(ofSize: 15)
        let view = NSView()
        for sub in [pdfView, empty] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            pdfView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pdfView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -40),
        ])
        let controller = NSViewController()
        controller.view = view
        return controller
    }

    // MARK: 화면 맞추기

    private func reload() {
        let current = currentPlace
        sidebar.reload()
        let pages = binder.includedPages
        let changed = pages.count != shown.count || !zip(pages, shown).allSatisfy { $0.page === $1.page }
        shown = pages
        if changed {
            pdfView.document = pages.isEmpty ? nil : binder.combinedPDF()
            pdfView.autoScales = true
            // 보던 쪽을 따라간다. 문서를 고쳐 다시 만들었으면 같은 문서의 같은 쪽 번호로
            if let current { select(index(of: current.item, current.page) ?? index(of: current.item, number: current.page.number) ?? 0) }
        }
        empty.isHidden = !pages.isEmpty
        if binder.items.isEmpty {
            empty.stringValue = "아직 한글 문서가 없어요.\nHWP·HWPX 파일을 왼쪽 목록에 끌어다 놓거나 ‘문서 추가’를 눌러 주세요.\n파일은 이 폴더로 복사되고 원본은 그대로 남아요."
        } else {
            empty.stringValue = binder.isPreparing ? "문서를 여는 중이에요…" : "보여 줄 쪽이 없어요."
        }
        updateSubtitle()
        window?.toolbar?.validateVisibleItems()
    }

    var currentIndex: Int? {
        guard let page = pdfView.currentPage, let index = pdfView.document?.index(for: page), shown.indices.contains(index) else { return nil }
        return index
    }
    private var currentPlace: (item: BinderItem, page: BinderPage)? { currentIndex.map { shown[$0] } }

    private func index(of item: BinderItem, _ page: BinderPage) -> Int? { shown.firstIndex { $0.page === page } }
    private func index(of item: BinderItem, number: Int) -> Int? {
        shown.firstIndex { $0.item === item && $0.page.number == number } ?? shown.firstIndex { $0.item === item }
    }

    func select(_ index: Int) {
        guard let document = pdfView.document, document.pageCount > 0,
              let page = document.page(at: min(max(index, 0), document.pageCount - 1)) else { return }
        pdfView.go(to: page)
    }

    private func go(to item: BinderItem, _ page: BinderPage?) {
        if let page, let index = index(of: item, page) { select(index) }
        else if page == nil, let first = shown.firstIndex(where: { $0.item === item }) { select(first) }
    }

    @objc private func pageChanged(_ notification: Notification) {
        updateSubtitle()
        if let place = currentPlace { sidebar.show(place.item, place.page) }
    }

    /// 제목 줄 아래: "신청서 2/5쪽 · 전체 7/21쪽"
    private func updateSubtitle() {
        guard let index = currentIndex else {
            window?.subtitle = binder.items.isEmpty ? "빈 묶음" : "문서 \(binder.included.count)개"
            return
        }
        let (item, page) = shown[index]
        let place = (item.pages.firstIndex { $0 === page } ?? 0) + 1
        let waiting = binder.isPreparing ? " · 나머지 문서 여는 중" : ""
        window?.subtitle = "\(item.title) \(place)/\(item.pages.count)쪽 · 전체 \(index + 1)/\(shown.count)쪽\(waiting)"
    }

    private func notify(_ message: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: window)
    }

    func windowDidBecomeKey(_ notification: Notification) { binder.refreshSoon() }

    // MARK: 키

    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .command, event.charactersIgnoringModifiers == "z" { // ⌘Z: 순서 되돌리기
            if binder.canUndoOrder { binder.undoOrder() } else { NSSound.beep() }
            return true
        }
        guard flags.isEmpty, let key = event.specialKey else { return false }
        let inList = (window?.firstResponder as? NSView)?.isDescendant(of: sidebar.view) == true
        let index = currentIndex ?? 0
        let step = pdfView.displayMode == .twoUp ? 2 : 1
        switch key {
        case .pageDown: select(index + step)
        case .pageUp: select(index - step)
        case .home: select(0)
        case .end: select(shown.count - 1)
        // 목록에서는 화살표가 줄 옮기기·펼치기다
        case .rightArrow where !inList: select(index + step)
        case .leftArrow where !inList: select(index - step)
        default: return false
        }
        return true
    }

    // MARK: 도구 막대

    private enum Tool: String, CaseIterable {
        case add, mode, edit, pdf, print
        var id: NSToolbarItem.Identifier { .init(rawValue) }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, Tool.add.id, .flexibleSpace, Tool.mode.id, .flexibleSpace,
         Tool.edit.id, Tool.pdf.id, Tool.print.id]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let tool = Tool(rawValue: id.rawValue) else { return nil }
        func button(_ label: String, _ symbol: String, _ target: AnyObject, _ action: Selector) -> NSToolbarItem {
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = label
            item.toolTip = label
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            item.isBordered = true
            item.target = target
            item.action = action
            return item
        }
        switch tool {
        case .add: return button("문서 추가", "plus", self, #selector(addDocuments(_:)))
        case .edit: return button("수정하기", "pencil", self, #selector(editCurrent(_:)))
        case .pdf: return button("PDF로 내보내기", "square.and.arrow.up", binder, #selector(BinderDocument.exportPDF(_:)))
        case .print: return button("인쇄", "printer", binder, #selector(NSDocument.printDocument(_:)))
        case .mode:
            modes.selectedSegment = 0
            modes.target = self
            modes.action = #selector(changeMode(_:))
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "보기"
            item.view = modes
            return item
        }
    }

    @objc func validateToolbarItem(_ item: NSToolbarItem) -> Bool { item.itemIdentifier != Tool.edit.id || currentIndex != nil }

    @objc private func changeMode(_ sender: NSSegmentedControl) {
        let index = currentIndex
        pdfView.displayMode = [.singlePage, .singlePageContinuous, .twoUp][sender.selectedSegment]
        pdfView.autoScales = true
        index.map(select)
    }

    /// 지금 보고 있는 쪽의 문서를 수정 화면으로 연다
    @objc private func editCurrent(_ sender: Any?) { currentPlace.map { binder.edit($0.item) } }

    /// 파일 > 바꾼 순서로 한글 문서 저장…: 지금 보고 있는 쪽의 문서
    @objc func saveReordered(_ sender: Any?) {
        guard let item = currentPlace?.item else { return }
        Task { await binder.saveReordered(item) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(saveReordered(_:)) || currentPlace.map { binder.canSaveReordered($0.item) } == true
    }

    @objc private func addDocuments(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.message = "묶음에 넣을 한글 문서를 고르세요. 이 폴더로 복사되고 원본은 그대로 남아요."
        panel.prompt = "넣기"
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [DocType.hwpx, DocType.hwp].compactMap { UTType($0) }
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.binder.add(panel.urls) }
        }
    }
}
