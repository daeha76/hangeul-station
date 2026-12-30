// 미리보기만 하는 형식(엑셀). 화면은 macOS 훑어보기(Quick Look)가 그리고, 고치기는 엑셀 같은 다른 앱으로 넘긴다.
// 파일을 쓰는 길이 없다: 저장 메뉴는 꺼지고 원본은 바뀌지 않는다.
import AppKit
import Quartz

final class PreviewDocument: NSDocument {
    override class var autosavesInPlace: Bool { false }
    override var isDocumentEdited: Bool { false }

    /// 내용은 훑어보기가 파일에서 직접 읽는다. 여기서는 읽을 수 있는지만 본다
    override func read(from url: URL, ofType typeName: String) throws {
        _ = try FileHandle(forReadingFrom: url).close()
        MainActor.assumeIsolated { (windowControllers.first as? PreviewWindowController)?.show(url) }
    }

    override func makeWindowControllers() {
        let controller = PreviewWindowController()
        addWindowController(controller)
        if let fileURL { controller.show(fileURL) }
        #if DEBUG
        if FormatTest.enabled { Task { await FormatTest.run(preview: self, controller: controller) } }
        #endif
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        let blocked = [#selector(save(_:)), #selector(saveAs(_:)), #selector(revertToSaved(_:)), #selector(printDocument(_:))]
        if let action = item.action, blocked.contains(action) { return false }
        return super.validateUserInterfaceItem(item)
    }
}

@MainActor
final class PreviewWindowController: NSWindowController, NSWindowDelegate {
    private(set) var preview: QLPreviewView?
    private let openButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private var url: URL?

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 480, height: 320)
        super.init(window: window)
        shouldCascadeWindows = true
        layOut(window)
        window.delegate = self
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("코드로만 생성") }

    private func layOut(_ window: NSWindow) {
        guard let content = window.contentView, let preview = QLPreviewView(frame: .zero, style: .normal) else { return }
        preview.shouldCloseWithWindow = false // 창이 닫힐 때 직접 닫는다
        self.preview = preview
        let note = NSTextField(labelWithString: "미리보기예요. 고치려면 다른 앱에서 여세요.")
        note.textColor = .secondaryLabelColor
        let bar = NSStackView(views: [note, NSView(), openButton])
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        for view in [bar, preview] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            preview.topAnchor.constraint(equalTo: bar.bottomAnchor),
            preview.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            preview.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
    }

    func show(_ url: URL) {
        self.url = url
        preview?.previewItem = url as NSURL
        preview?.refreshPreviewItem()
        fillOpenMenu(url)
    }

    // MARK: 다른 앱에서 열기

    /// 첫 항목은 단추 이름, 다음은 기본 앱(이 앱이면 건너뜀), 나머지 순서
    private func fillOpenMenu(_ url: URL) {
        let apps = ExternalApps.list(for: url)
        openButton.removeAllItems()
        openButton.addItem(withTitle: "다른 앱에서 열기")
        for app in apps {
            let item = NSMenuItem(title: FileManager.default.displayName(atPath: app.path), action: #selector(openIn(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = app
            item.image = NSWorkspace.shared.icon(forFile: app.path)
            item.image?.size = NSSize(width: 16, height: 16)
            openButton.menu?.addItem(item)
        }
        openButton.isEnabled = !apps.isEmpty
        if apps.isEmpty { openButton.toolTip = "이 파일을 열 수 있는 다른 앱이 없어요" }
    }

    @objc private func openIn(_ sender: NSMenuItem) {
        guard let url, let app = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in _ = self?.presentError(error) }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        preview?.refreshPreviewItem() // 엑셀에서 고치고 돌아오면 새 내용으로
    }

    func windowWillClose(_ notification: Notification) {
        preview?.close()
        preview = nil
    }
}

/// 파일을 열 수 있는 다른 앱. 기본 앱이 맨 앞
enum ExternalApps {
    static func list(for url: URL) -> [URL] {
        let own = Bundle.main.bundleIdentifier
        let preferred = NSWorkspace.shared.urlForApplication(toOpen: url)
        let all = [preferred].compactMap { $0 } + NSWorkspace.shared.urlsForApplications(toOpen: url)
        var seen = Set<String>()
        return all.filter { app in
            let id = Bundle(url: app)?.bundleIdentifier ?? app.path
            return id != own && seen.insert(id).inserted // 같은 앱의 다른 사본은 하나만
        }
    }
}
