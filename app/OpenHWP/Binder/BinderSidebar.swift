// 묶음 왼쪽 목록: 문서 > 쪽. 끌어서 순서를 바꾸고, 들어갈 자리는 목록이 줄로 미리 보여 준다.
// 먼 자리는 가장자리까지 끌면 목록이 따라 넘어가고, 오른쪽 클릭의 "자리 정해 옮기기…"로 번호를 적어도 된다.
import AppKit
import UniformTypeIdentifiers

@MainActor
final class BinderSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    private static let dragType = NSPasteboard.PasteboardType("dev.openhwp.binder.row")

    private let binder: BinderDocument
    let outline = NSOutlineView()
    /// 목록에서 고른 곳을 오른쪽 화면에 보여 준다
    var onSelect: ((BinderItem, BinderPage?) -> Void)?

    private var shownItems: [BinderItem] = []
    private var shownPages: [ObjectIdentifier: [BinderPage]] = [:]
    private var dragged: [Any] = []
    private var isSyncing = false

    init(binder: BinderDocument) {
        self.binder = binder
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("코드로만 생성") }

    override func loadView() {
        let column = NSTableColumn(identifier: .init("row"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.allowsMultipleSelection = true
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(openClicked(_:))
        outline.registerForDraggedTypes([Self.dragType, .fileURL])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.setAccessibilityLabel("묶음 문서와 쪽")
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        view = scroll
    }

    // MARK: 화면 맞추기

    /// 지금 순서와 화면의 차이만 움직인다(전체를 다시 그리면 펼침·스크롤이 튄다).
    func reload() {
        isSyncing = true
        defer { isSyncing = false }
        let old = shownItems
        shownItems = binder.items
        outline.beginUpdates()
        animate(from: old, to: shownItems, parent: nil)
        for item in shownItems where outline.isItemExpanded(item) {
            animate(from: shownPages[ObjectIdentifier(item)] ?? [], to: item.pages, parent: item)
        }
        shownPages = Dictionary(uniqueKeysWithValues: shownItems.map { (ObjectIdentifier($0), $0.pages) })
        outline.endUpdates()
        for item in shownItems { outline.reloadItem(item, reloadChildren: false) }
        for row in 0..<outline.numberOfRows where outline.item(atRow: row) is BinderPage {
            (outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? BinderCell)
                .map { fill($0, with: outline.item(atRow: row) as Any) }
        }
    }

    private func animate(from old: [NSObject], to new: [NSObject], parent: Any?) {
        var current = old
        for index in current.indices.reversed() where !new.contains(where: { $0 === current[index] }) {
            outline.removeItems(at: [index], inParent: parent, withAnimation: .effectFade)
            current.remove(at: index)
        }
        for (index, item) in new.enumerated() {
            if let from = current.firstIndex(where: { $0 === item }) {
                guard from != index else { continue }
                outline.moveItem(at: from, inParent: parent, to: index, inParent: parent)
                current.remove(at: from)
            } else {
                outline.insertItems(at: [index], inParent: parent, withAnimation: .effectGap)
            }
            current.insert(item, at: index)
        }
    }

    /// 오른쪽 화면에서 쪽을 넘기면 목록도 따라간다(접힌 문서는 문서 줄을 고른다).
    func show(_ item: BinderItem, _ page: BinderPage) {
        var row = outline.row(forItem: page)
        if row < 0 { row = outline.row(forItem: item) }
        guard row >= 0, !outline.selectedRowIndexes.contains(row) else { return }
        isSyncing = true
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
        isSyncing = false
    }

    // MARK: 목록 내용

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item else { return shownItems.count }
        return (item as? BinderItem)?.pages.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? BinderItem)?.pages[index] ?? shownItems[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is BinderItem }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat { item is BinderItem ? 72 : 88 }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? BinderCell ?? BinderCell()
        cell.identifier = id
        fill(cell, with: item)
        return cell
    }

    private func fill(_ cell: BinderCell, with row: Any) {
        if let item = row as? BinderItem {
            let detail: String
            if item.isReordering { detail = "바꾼 순서로 만드는 중…" }
            else if item.excluded { detail = "묶음에서 뺌" }
            else if let failure = item.failure { detail = failure }
            else if item.isWaiting, item.pages.isEmpty { detail = "여는 중…" }
            else { detail = "\(item.pages.count)쪽" + (binder.hasCustomPages(item) ? " · 쪽 순서 바꿈" : "") }
            cell.set(image: item.pages.first?.thumbnail, sheets: min(item.pages.count, 3), title: item.title,
                     detail: detail, dimmed: item.excluded, warning: item.failure != nil && !item.excluded)
        } else if let page = row as? BinderPage, let item = outline.parent(forItem: page) as? BinderItem {
            let place = (item.pages.firstIndex { $0 === page } ?? 0) + 1
            cell.set(image: page.thumbnail, sheets: 1, title: "\(place)쪽",
                     detail: place == page.number ? "" : "원래 \(page.number)쪽", dimmed: item.excluded, warning: false)
        }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncing, outline.selectedRowIndexes.count == 1 else { return }
        let row = outline.item(atRow: outline.selectedRow)
        if let item = row as? BinderItem { onSelect?(item, nil) }
        if let page = row as? BinderPage, let item = outline.parent(forItem: page) as? BinderItem { onSelect?(item, page) }
    }

    @objc private func openClicked(_ sender: Any?) {
        guard let row = outline.item(atRow: outline.clickedRow),
              let item = row as? BinderItem ?? outline.parent(forItem: row) as? BinderItem else { return }
        binder.edit(item)
    }

    // MARK: 끌어 옮기기

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        let entry = NSPasteboardItem()
        entry.setString("row", forType: Self.dragType)
        return entry
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt point: NSPoint,
                     forItems items: [Any]) { dragged = items }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt point: NSPoint,
                     operation: NSDragOperation) { dragged = [] }

    /// 놓을 수 있는 자리. 문서는 문서 사이에만, 쪽은 자기 문서 안에서만 옮긴다.
    enum Drop { case documents([BinderItem], Int), pages(BinderItem, [BinderPage], Int), files([URL], Int) }

    func drop(_ rows: [Any], files: [URL], on target: Any?, at childIndex: Int) -> Drop? {
        if !files.isEmpty { return .files(files, rootIndex(target, childIndex)) }
        let documents = rows.compactMap { $0 as? BinderItem }
        if !documents.isEmpty {
            // 문서와 쪽을 섞어 고르면 문서만 옮긴다(쪽은 문서를 따라간다)
            return .documents(documents, rootIndex(target, childIndex))
        }
        let pages = rows.compactMap { $0 as? BinderPage }
        guard let first = pages.first, let owner = outline.parent(forItem: first) as? BinderItem,
              pages.allSatisfy({ outline.parent(forItem: $0) as? BinderItem === owner }) else { return nil }
        if target as? BinderItem === owner { return .pages(owner, pages, childIndex < 0 ? 0 : childIndex) }
        if let page = target as? BinderPage, let index = owner.pages.firstIndex(where: { $0 === page }) {
            return .pages(owner, pages, index)
        }
        return nil
    }

    private func rootIndex(_ target: Any?, _ childIndex: Int) -> Int {
        guard let target else { return childIndex < 0 ? shownItems.count : childIndex }
        let item = target as? BinderItem ?? outline.parent(forItem: target) as? BinderItem
        guard let index = shownItems.firstIndex(where: { $0 === item }) else { return shownItems.count }
        // 문서 줄 위면 그 앞, 펼친 쪽들 사이면 그 문서 뒤
        return target is BinderItem && childIndex < 0 ? index : index + 1
    }

    private func drop(from info: NSDraggingInfo, on target: Any?, at index: Int) -> Drop? {
        if (info.draggingSource as? NSOutlineView) === outline { return drop(dragged, files: [], on: target, at: index) }
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        let files = (urls ?? []).filter(BinderDocument.accepts)
        return files.isEmpty ? nil : drop([], files: files, on: target, at: index)
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        switch drop(from: info, on: item, at: index) {
        case .documents(_, let at): outline.setDropItem(nil, dropChildIndex: at); return .move
        case .files(_, let at): outline.setDropItem(nil, dropChildIndex: at); return .copy
        case .pages(let owner, _, let at): outline.setDropItem(owner, dropChildIndex: at); return .move
        case nil: return []
        }
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let drop = drop(from: info, on: item, at: index) else { return false }
        perform(drop)
        return true
    }

    func perform(_ drop: Drop) {
        switch drop {
        case .documents(let items, let index): binder.moveDocuments(items, to: index)
        case .pages(let item, let pages, let index): binder.movePages(of: item, pages, to: index)
        case .files(let urls, let index): binder.add(urls, at: index)
        }
    }

    // MARK: 오른쪽 클릭 메뉴

    private var targets: [Any] {
        let clicked = outline.clickedRow
        let rows = clicked < 0 || outline.selectedRowIndexes.contains(clicked) ? outline.selectedRowIndexes : [clicked]
        return rows.compactMap { outline.item(atRow: $0) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector) { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        let items = targets.compactMap { $0 as? BinderItem }
        if !items.isEmpty {
            if items.count == 1 { add("수정하기", #selector(editTarget(_:))) }
            add("자리 정해 옮기기…", #selector(moveToPlace(_:)))
            if items.contains(where: { !$0.excluded }) { add("묶음에서 빼기", #selector(exclude(_:))) }
            if items.contains(where: \.excluded) { add("묶음에 다시 넣기", #selector(include(_:))) }
            if items.count == 1, binder.canSaveReordered(items[0]) { add("바꾼 순서로 한글 문서 저장…", #selector(saveReordered(_:))) }
            if items.contains(where: binder.hasCustomPages) { add("쪽 순서 원래대로", #selector(resetPages(_:))) }
            menu.addItem(.separator())
            add("Finder에서 보기", #selector(reveal(_:)))
        } else if !targets.isEmpty {
            add("자리 정해 옮기기…", #selector(moveToPlace(_:)))
        }
    }

    private var targetItems: [BinderItem] { targets.compactMap { $0 as? BinderItem } }
    @objc private func editTarget(_ sender: Any?) { targetItems.first.map(binder.edit) }
    @objc private func exclude(_ sender: Any?) { targetItems.forEach { binder.setExcluded(true, $0) } }
    @objc private func include(_ sender: Any?) { targetItems.forEach { binder.setExcluded(false, $0) } }
    @objc private func saveReordered(_ sender: Any?) { targetItems.first.map { item in Task { await binder.saveReordered(item) } } }
    @objc private func resetPages(_ sender: Any?) { targetItems.forEach(binder.resetPages) }
    @objc private func reveal(_ sender: Any?) { NSWorkspace.shared.activateFileViewerSelecting(targetItems.map(\.url)) }

    /// 100쪽을 3쪽 자리로 옮기는 것처럼 먼 이동
    @objc private func moveToPlace(_ sender: Any?) {
        let rows = targets
        let documents = rows.contains { $0 is BinderItem }
        guard let first = rows.first, let window = view.window else { return }
        let count = documents ? shownItems.count : (outline.parent(forItem: first) as? BinderItem)?.pages.count ?? 0
        let alert = NSAlert()
        alert.messageText = documents ? "몇 번째 문서로 옮길까요?" : "몇 쪽으로 옮길까요?"
        alert.informativeText = "1부터 \(count)까지 적어 주세요."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 24))
        field.alignment = .right
        alert.accessoryView = field
        alert.addButton(withTitle: "옮기기")
        alert.addButton(withTitle: "취소")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            guard let place = Int(field.stringValue.trimmingCharacters(in: .whitespaces)), (1...max(count, 1)).contains(place)
            else { NSSound.beep(); return }
            self.move(rows, toPlace: place)
        }
    }

    /// 옮긴 뒤 첫 번째 것이 `place`번째(1부터)가 되게 한다
    func move(_ rows: [Any], toPlace place: Int) {
        let documents = rows.compactMap { $0 as? BinderItem }
        if !documents.isEmpty {
            binder.moveDocuments(documents, to: Self.insertion(of: documents, in: shownItems, place: place))
        } else if let owner = rows.first.flatMap({ outline.parent(forItem: $0) }) as? BinderItem {
            let pages = rows.compactMap { $0 as? BinderPage }.filter { page in owner.pages.contains { $0 === page } }
            binder.movePages(of: owner, pages, to: Self.insertion(of: pages, in: owner.pages, place: place))
        }
    }

    /// 고른 것을 뺀 목록에서 `place`번째 앞 → 지금 목록에서의 자리
    private static func insertion(of moving: [NSObject], in all: [NSObject], place: Int) -> Int {
        let rest = all.indices.filter { i in !moving.contains { $0 === all[i] } }
        return place - 1 < rest.count ? rest[place - 1] : all.count
    }
}

/// 목록 한 줄: 작은 그림 + 이름 + 설명. 문서는 여러 장이 오른쪽 아래로 겹쳐 보인다.
final class BinderCell: NSTableCellView {
    private let sheet = SheetView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        title.lineBreakMode = .byTruncatingMiddle
        detail.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for label in [title, detail] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let text = NSStackView(views: [title, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        for sub in [sheet, text] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            addSubview(sub)
        }
        NSLayoutConstraint.activate([
            sheet.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            sheet.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            sheet.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            sheet.widthAnchor.constraint(equalToConstant: 64),
            text.leadingAnchor.constraint(equalTo: sheet.trailingAnchor, constant: 8),
            text.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        textField = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("코드로만 생성") }

    func set(image: NSImage?, sheets: Int, title: String, detail: String, dimmed: Bool, warning: Bool) {
        sheet.image = image
        sheet.sheets = max(sheets, 1)
        self.title.stringValue = title
        self.detail.stringValue = detail
        self.detail.isHidden = detail.isEmpty
        self.detail.textColor = warning ? .systemRed : .secondaryLabelColor
        toolTip = warning ? detail : nil
        alphaValue = dimmed ? 0.45 : 1
    }
}

private final class SheetView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var sheets = 1 { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let step: CGFloat = 4
        let room = NSSize(width: bounds.width - step * 2 - 1, height: bounds.height - step * 2 - 1)
        let source = image?.size ?? NSSize(width: 210, height: 297)
        let scale = min(room.width / source.width, room.height / source.height)
        let size = NSSize(width: source.width * scale, height: source.height * scale)
        let left = (room.width - size.width) / 2
        for depth in (0..<sheets).reversed() {
            let offset = CGFloat(depth) * step
            let rect = NSRect(x: left + offset + 0.5, y: offset + 0.5, width: size.width, height: size.height)
            NSColor.white.setFill()
            rect.fill()
            if depth == 0 { image?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
            NSColor.gray.withAlphaComponent(0.6).setStroke()
            NSBezierPath(rect: rect).stroke()
        }
    }
}
