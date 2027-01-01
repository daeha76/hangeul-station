// 문서 묶음 = 맥의 실제 폴더. 폴더 안 HWP·HWPX를 한 권처럼 이어 보고, 순서를 바꾸고, 한 번에 PDF·인쇄로 뽑는다.
// 비유: 서류철. 서류는 폴더에 그대로 있고, 앱은 차례표(BinderOrder)만 적는다. 문서 내용은 사용자가 바꾼 순서로 저장할 때(BinderReorder)만 고친다.
import AppKit
import BinderKit
import PDFKit

@MainActor
final class BinderPage: NSObject {
    /// 문서에서의 원래 쪽 번호(1부터)
    let number: Int
    let pdf: PDFPage
    lazy var thumbnail: NSImage = pdf.thumbnail(of: NSSize(width: 180, height: 180), for: .mediaBox)

    init(number: Int, pdf: PDFPage) {
        self.number = number
        self.pdf = pdf
    }
}

@MainActor
final class BinderItem: NSObject {
    /// 파일이 바뀌었는지 보는 표시(수정 시각 + 크기)
    struct Stamp: Equatable { let modified: Date?; let size: Int? }
    enum State { case waiting, ready, failed(String) }

    let file: String
    let url: URL
    fileprivate(set) var stamp: Stamp
    fileprivate(set) var state: State = .waiting
    fileprivate(set) var excluded = false
    /// 보여 줄 순서의 쪽. 다시 바꾸는 동안에는 옛 쪽을 그대로 보여 준다.
    fileprivate(set) var pages: [BinderPage] = []
    /// 앞쪽에서 글이나 표가 이어지는 쪽 번호
    fileprivate(set) var continued: Set<Int> = []
    fileprivate(set) var places: [BinderConverter.Place] = []
    /// 바꾼 순서의 문서를 만드는 중 (BinderReorder.swift)
    var isReordering = false
    /// PDFPage는 자기 문서가 사라지면 못 쓴다
    fileprivate var pdf: PDFDocument?

    var title: String { url.deletingPathExtension().lastPathComponent }
    var isWaiting: Bool { if case .waiting = state { return true } else { return false } }
    var failure: String? { if case .failed(let reason) = state { return reason } else { return nil } }

    fileprivate init(url: URL, stamp: Stamp) {
        file = url.lastPathComponent
        self.url = url
        self.stamp = stamp
    }
}

final class BinderDocument: NSDocument {
    static let type = "public.folder"
    private static let extensions: Set<String> = ["hwp", "hwpx"]

    private(set) var items: [BinderItem] = []
    private var order = BinderOrder()
    private var history: [BinderOrder] = []
    private var working: Task<Void, Never>?
    private var watcher: DispatchSourceFileSystemObject?
    private var rescan: Task<Void, Never>?

    /// 화면이 다시 그릴 때
    var onChange: (() -> Void)?
    /// 사용자에게 한 줄로 알릴 일
    var onNotice: ((String) -> Void)?
    /// 이어진 글이 끊기는 옮기기를 어떻게 할지 묻는다. 고른 순서를 돌려주면 그대로 옮긴다(nil이면 그만둔다).
    var askBrokenMove: ((PageMove, @escaping ([Int]?) -> Void) -> Void)?
    /// 바꾼 순서로 만든 문서를 어디에 저장할지 묻는다 (BinderReorder.swift)
    var askSave: ((BinderReorder) async -> BinderReorder.Target?)?

    private var window: BinderWindowController? { windowControllers.first as? BinderWindowController }
    /// PDF·인쇄에 들어갈 문서
    var included: [BinderItem] { items.filter { !$0.excluded } }
    var includedPages: [(item: BinderItem, page: BinderPage)] { included.flatMap { i in i.pages.map { (i, $0) } } }
    var isPreparing: Bool { included.contains(where: \.isWaiting) }

    override class var autosavesInPlace: Bool { false }
    override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool { false }

    override func makeWindowControllers() {
        addWindowController(BinderWindowController(binder: self))
        convertWaiting()
        #if DEBUG
        if BinderTest.enabled { Task { await BinderTest.run(self) } }
        #endif
    }

    override func close() {
        working?.cancel()
        rescan?.cancel()
        watcher?.cancel()
        super.close()
    }

    // MARK: 폴더 읽기

    override func read(from url: URL, ofType typeName: String) throws {
        hasUndoManager = false // 순서는 바꾸는 즉시 적는다. 되돌리기는 undoOrder
        if let data = try? Data(contentsOf: url.appendingPathComponent(BinderOrder.fileName)),
           let saved = try? BinderOrder(data: data) { order = saved }
        try scan(url)
        watch(url)
    }

    private func scan(_ folder: URL) throws {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        let files = try FileManager.default
            .contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
            .filter { Self.extensions.contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.hasPrefix("~$") }
        var found: [String: BinderItem] = [:]
        let old = Dictionary(uniqueKeysWithValues: items.map { ($0.file, $0) })
        for url in files {
            var url = url
            url.removeAllCachedResourceValues()
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            let stamp = BinderItem.Stamp(modified: values.contentModificationDate, size: values.fileSize)
            let item = old[url.lastPathComponent] ?? BinderItem(url: url, stamp: stamp)
            if item.stamp != stamp {
                item.stamp = stamp
                item.state = .waiting
            }
            found[item.file] = item
        }
        order.adopt(files: Array(found.keys))
        arrange(found)
    }

    /// 순서표대로 문서와 쪽을 늘어놓는다
    private func arrange(_ found: [String: BinderItem]) {
        items = order.entries(in: Set(found.keys)).compactMap { entry in
            guard let item = found[entry.file] else { return nil }
            item.excluded = entry.excluded
            let byNumber = Dictionary(uniqueKeysWithValues: item.pages.map { ($0.number, $0) })
            item.pages = order.pageOrder(file: item.file, count: item.pages.count).compactMap { byNumber[$0] }
            return item
        }
    }

    private func watch(_ folder: URL) {
        watcher?.cancel()
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.refreshSoon() } }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        watcher = source
    }

    /// 폴더가 바뀌었거나 다른 창에서 문서를 고치고 돌아왔을 때 다시 훑는다(잦은 알림은 모아서 한 번)
    func refreshSoon() {
        rescan?.cancel()
        rescan = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    private func refresh() {
        guard let fileURL, (try? scan(fileURL)) != nil else { return }
        onChange?()
        convertWaiting()
    }

    // MARK: 쪽 그림 만들기

    private func convertWaiting() {
        guard working == nil, items.contains(where: \.isWaiting) else { return }
        working = Task { [weak self] in
            while !Task.isCancelled, let self, let item = self.items.first(where: \.isWaiting) { await self.convert(item) }
            self?.working = nil
        }
    }

    private func convert(_ item: BinderItem) async {
        let stamp = item.stamp, url = item.url
        do {
            let data = try await Task.detached { try Data(contentsOf: url) }.value
            guard DocType.sniff(data) != nil else { throw SaveIssue.notHwp }
            let converted = try await BinderConverter.convert(data, fileName: item.file)
            guard item.stamp == stamp else { return } // 바꾸는 사이 또 고쳤다: 다음 차례에 다시
            if order.dropStalePages(file: item.file, count: converted.pdf.pageCount) {
                saveOrder()
                onNotice?("‘\(item.title)’의 쪽 수가 바뀌어 쪽 순서를 원래대로 되돌렸어요.")
            }
            show(converted, in: item)
        } catch {
            guard item.stamp == stamp, !Task.isCancelled else { return }
            item.pages = []
            item.pdf = nil
            item.state = .failed(error.localizedDescription)
        }
        onChange?()
    }

    private func show(_ converted: BinderConverter.Converted, in item: BinderItem) {
        let pdf = converted.pdf
        let natural = (0..<pdf.pageCount).compactMap { i in pdf.page(at: i).map { BinderPage(number: i + 1, pdf: $0) } }
        item.pdf = pdf
        item.continued = converted.continued
        item.places = converted.places
        item.pages = order.pageOrder(file: item.file, count: natural.count).map { natural[$0 - 1] }
        item.state = .ready
    }

    /// 지금 파일의 수정 표시
    static func stamp(of url: URL) -> BinderItem.Stamp? {
        var url = url
        url.removeAllCachedResourceValues()
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]))
            .map { BinderItem.Stamp(modified: $0.contentModificationDate, size: $0.fileSize) }
    }

    /// 바꾼 순서를 원본에 적은 뒤: 이제 그 순서가 문서의 원래 순서다. 되돌리기 기록의 옛 쪽 번호도 뜻을 잃는다.
    func didOverwrite(_ item: BinderItem, with converted: BinderConverter.Converted) {
        order.resetPages(file: item.file)
        history = history.map { var old = $0; old.resetPages(file: item.file); return old }
        if let stamp = Self.stamp(of: item.url) { item.stamp = stamp }
        show(converted, in: item)
        saveOrder()
        onChange?()
    }

    /// 묶음 폴더 안에 저장한 사본은 빼 둔다(같은 내용이 두 번 인쇄되지 않게)
    /// 이미 있던 문서를 갈아 끼웠으면 그 자리를 그대로 두고 false.
    func excludeCopy(_ file: String) -> Bool {
        guard !items.contains(where: { $0.file == file }) else {
            refresh()
            return false
        }
        order.adopt(files: [file])
        order.setExcluded(true, file: file)
        saveOrder()
        refresh()
        return true
    }

    // MARK: 순서 바꾸기

    private func change(_ edit: (inout BinderOrder) -> Void) {
        var next = order
        edit(&next)
        guard next != order else { return }
        history.append(order)
        order = next
        applyOrder()
    }

    var canUndoOrder: Bool { !history.isEmpty }

    func undoOrder() {
        guard let previous = history.popLast() else { return }
        order = previous
        order.adopt(files: items.map(\.file)) // 그사이 더한 문서를 잃지 않게
        applyOrder()
    }

    private func applyOrder() {
        arrange(Dictionary(uniqueKeysWithValues: items.map { ($0.file, $0) }))
        saveOrder()
        onChange?()
    }

    private func saveOrder() {
        guard let fileURL else { return }
        do {
            try order.encoded().write(to: fileURL.appendingPathComponent(BinderOrder.fileName), options: .atomic)
        } catch {
            onNotice?("순서를 폴더에 적지 못했어요. 창을 닫으면 이 순서는 사라져요.")
        }
    }

    /// `index`는 지금 보이는 자리(0부터). 그 자리 앞으로 옮긴다.
    func moveDocuments(_ moving: [BinderItem], to index: Int) {
        let anchor = items.indices.contains(index) ? items[index].file : nil
        change { $0.move(files: Set(moving.map(\.file)), before: anchor) }
    }

    func movePages(of item: BinderItem, _ moving: [BinderPage], to index: Int) {
        let positions = IndexSet(moving.compactMap { page in item.pages.firstIndex { $0 === page } })
        let move = PageMove(order: item.pages.map(\.number), from: positions, to: index, continued: item.continued)
        guard !move.broken.isEmpty, let askBrokenMove else { return apply(move.after, move, to: item) }
        askBrokenMove(move) { [weak self] pages in pages.map { self?.apply($0, move, to: item) } }
    }

    private func apply(_ pages: [Int], _ move: PageMove, to item: BinderItem) {
        guard item.pages.map(\.number) == move.before else { // 묻는 사이 문서가 바뀌었다
            onNotice?("그사이 ‘\(item.title)’ 문서가 바뀌어 옮기지 않았어요. 다시 옮겨 주세요.")
            return
        }
        change { $0.setPages(file: item.file, pages) }
    }

    func resetPages(of item: BinderItem) { change { $0.resetPages(file: item.file) } }
    func setExcluded(_ excluded: Bool, _ item: BinderItem) { change { $0.setExcluded(excluded, file: item.file) } }

    func hasCustomPages(_ item: BinderItem) -> Bool {
        item.pages.map(\.number) != item.pages.map(\.number).sorted()
    }

    // MARK: 문서 더하기·고치기

    /// 문서를 폴더로 복사해 넣는다(원본은 그 자리에 남는다).
    func add(_ urls: [URL], at index: Int? = nil) {
        guard let fileURL else { return }
        let fm = FileManager.default
        let anchor = index.flatMap { items.indices.contains($0) ? items[$0].file : nil }
        var added: Set<String> = []
        var failed: [String] = []
        for url in urls where Self.accepts(url) {
            if url.deletingLastPathComponent().standardizedFileURL == fileURL.standardizedFileURL { continue }
            let target = Self.freeName(for: url, in: fileURL)
            do {
                try fm.copyItem(at: url, to: target)
                added.insert(target.lastPathComponent)
            } catch { failed.append(url.lastPathComponent) }
        }
        if !added.isEmpty {
            order.adopt(files: Array(added))
            order.move(files: added, before: anchor)
            saveOrder()
            refresh()
        }
        if !failed.isEmpty { onNotice?("넣지 못한 문서가 있어요: \(failed.joined(separator: ", "))") }
    }

    static func accepts(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    private static func freeName(for url: URL, in folder: URL) -> URL {
        let base = url.deletingPathExtension().lastPathComponent
        var candidate = folder.appendingPathComponent(url.lastPathComponent)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) \(n)").appendingPathExtension(url.pathExtension)
            n += 1
        }
        return candidate
    }

    func edit(_ item: BinderItem) { HwpFileDocument.openForEditing(item.url) }

    // MARK: PDF·인쇄

    /// 뽑을 순서대로 엮은 PDF 한 권
    func combinedPDF() -> PDFDocument {
        let output = PDFDocument()
        for (_, page) in includedPages {
            if let copy = page.pdf.copy() as? PDFPage { output.insert(copy, at: output.pageCount) }
        }
        return output
    }

    @objc func exportPDF(_ sender: Any?) {
        Task {
            guard await confirmFailures() else { return }
            await PDFOutput.savePDF(combinedPDF(), name: displayName, window: windowForSheet, owner: self)
        }
    }

    override func printDocument(_ sender: Any?) {
        Task {
            guard await confirmFailures() else { return }
            await PDFOutput.printPDF(combinedPDF(), title: displayName, window: windowForSheet, owner: self)
        }
    }

    /// 열지 못한 문서가 있으면 빠진 채로 뽑아도 되는지 묻는다(조용히 빠뜨리지 않게).
    private func confirmFailures() async -> Bool {
        let failed = included.filter { $0.failure != nil }
        guard !failed.isEmpty, let window = windowForSheet else { return true }
        let alert = NSAlert()
        alert.messageText = "문서 \(failed.count)개가 빠져요"
        alert.informativeText = "열지 못한 문서는 넣을 수 없어요: \(failed.map(\.title).joined(separator: ", "))"
        alert.addButton(withTitle: "빼고 계속")
        alert.addButton(withTitle: "취소")
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(exportPDF(_:)), #selector(printDocument(_:)): return !isPreparing && !includedPages.isEmpty
        // 폴더는 저장할 문서가 아니다. 순서는 바꿀 때마다 적는다
        case #selector(save(_:)), #selector(saveAs(_:)), #selector(revertToSaved(_:)),
             #selector(duplicate(_:)), #selector(rename(_:)), #selector(move(_:)): return false
        default: return super.validateUserInterfaceItem(item)
        }
    }

    // MARK: 열기

    /// 파일 > 문서 묶음 열기…: 있는 폴더를 고르거나, 창 안의 "새로운 폴더"로 만들어 고른다.
    static func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "문서 묶음 열기"
        panel.message = "한글 문서가 든 폴더를 고르세요. 새 폴더를 만들어 빈 묶음으로 시작해도 돼요."
        panel.prompt = "묶음으로 열기"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSApplication.shared.presentError(error) }
        }
    }
}
