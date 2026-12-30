// 마크다운 문서. 파일 읽기·쓰기와 저장은 NSDocument가 하고, 글자 방식 보존은 MarkdownKit.TextFile이 한다.
import AppKit
import MarkdownKit

final class MarkdownDocument: NSDocument {
    static let type = "net.daringfireball.markdown"

    private(set) var file = TextFile(text: "")
    private var controller: MarkdownWindowController? { windowControllers.first as? MarkdownWindowController }

    override class var autosavesInPlace: Bool { true }

    override func makeWindowControllers() {
        // 있는 파일은 보기로, 새 문서는 쓰면서 볼 수 있게 나란히 연다
        let controller = MarkdownWindowController(mode: fileURL == nil ? .split : .read)
        addWindowController(controller)
        controller.show(file)
        #if DEBUG
        if FormatTest.enabled { Task { await FormatTest.run(markdown: self, controller: controller) } }
        #endif
    }

    override func read(from data: Data, ofType typeName: String) throws {
        file = try TextFile(data: data)
        MainActor.assumeIsolated { controller?.show(file) } // "저장된 상태로 복귀" (동시 읽기를 켜지 않아 늘 메인 스레드)
    }

    override func data(ofType typeName: String) throws -> Data {
        let (data, encoding) = file.encoded(controller?.text ?? file.text)
        if encoding != file.encoding { // CP949에 없는 글자를 써서 UTF-8로 바뀐 경우
            file = TextFile(text: file.text, encoding: encoding, usesCRLF: file.usesCRLF)
            controller?.showEncoding(encoding)
        }
        return data
    }

    // MARK: 메뉴 (HWP 문서와 같은 메뉴 항목을 쓴다)

    @objc func toggleReader(_ sender: Any?) { controller?.toggleReading() }

    @objc func exportPDF(_ sender: Any?) {
        guard let controller, let window = windowForSheet else { return }
        let panel = NSSavePanel()
        panel.title = "PDF로 내보내기"
        panel.message = "PDF를 저장할 위치를 고르세요."
        panel.nameFieldStringValue = PDFOutput.baseName(fileURL?.lastPathComponent ?? displayName) + ".pdf"
        panel.allowedContentTypes = [.pdf]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do { try await controller.exportPDF(to: url) } catch { self?.presentError(error) }
            }
        }
    }

    override func printDocument(_ sender: Any?) {
        guard let controller, let window = windowForSheet else { return }
        Task { await controller.print(title: displayName, window: window) }
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(toggleReader(_:)) {
            (item as? NSMenuItem)?.title = controller?.mode == .read ? "수정하기" : "넘겨보기"
        }
        return super.validateUserInterfaceItem(item)
    }
}
