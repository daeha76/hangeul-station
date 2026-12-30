// 마크다운·엑셀 미리보기 점검 (개발용 빌드 전용): 숨긴 앱에서 문서 복사본을 열어 보기·고치기·저장·PDF를 돌린다.
//   app/tools/format-check.sh <개발용 HangeulStation.app> <문서.md|문서.xlsx> [스크린샷 폴더]
#if DEBUG
import AppKit
import MarkdownKit
import PDFKit
import WebKit

@MainActor
enum FormatTest {
    static var enabled: Bool { ProcessInfo.processInfo.environment["OPENHWP_FORMATTEST"] == "1" }
    private static var failures = 0

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if !ok { failures += 1 }
        print("[format] \(ok ? "PASS" : "FAIL") \(name) \(detail)"); fflush(stdout)
    }

    private static func finish() -> Never {
        print("[format] \(failures == 0 ? "모두 통과" : "실패 \(failures)")"); fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }

    /// 되돌리기 묶음과 "고침" 표시는 이벤트 하나가 끝날 때 정해진다. 실제로 키를 친 것처럼 이벤트를 하나 흘려보낸다
    private static func endOfKey() async {
        if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                          windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(event, atStart: false)
        }
        await pause(0.2)
    }

    private static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    // MARK: 마크다운

    static func run(markdown doc: MarkdownDocument, controller: MarkdownWindowController) async {
        guard let window = controller.window, let url = doc.fileURL else { return }
        let editor = controller.editor
        func shown() async -> String { await webText("return document.querySelector('main').innerText") }
        func webText(_ script: String) async -> String {
            let text = try? await controller.preview.webView.callAsyncJavaScript(
                script, arguments: [:], in: nil, contentWorld: .defaultClient)
            return text as? String ?? "응답 없음"
        }
        func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags) {
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, characters: text,
                                            charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) {
                _ = window.performKeyEquivalent(with: event)
            }
        }
        await pause(2)
        let before = editor.string
        let original = try? Data(contentsOf: url)
        check("열면 보기 화면", controller.mode == .read && editor.enclosingScrollView?.isHidden == true)
        let first = await shown()
        check("꾸민 글이 보임", !first.isEmpty && !first.contains("# "), "\(first.count)자")
        await snapshot("read", window)

        doc.toggleReader(nil)
        check("수정하기로 나란히", controller.mode == .split)
        let end = (editor.string as NSString).length
        editor.setSelectedRange(NSRange(location: end, length: 0))
        editor.insertText("\n\n- 점검 하나", replacementRange: editor.selectedRange())
        await endOfKey()
        editor.insertNewline(nil)
        await endOfKey()
        editor.insertText("점검 둘", replacementRange: editor.selectedRange())
        await endOfKey()
        await pause(1)
        check("Enter로 목록이 이어짐", editor.string.hasSuffix("- 점검 하나\n- 점검 둘"))
        check("미리보기에 바로 보임", await shown().contains("점검 둘"))
        check("고침 표시", doc.isDocumentEdited)
        await snapshot("split", window)
        if let image = try? await controller.preview.webView.takeSnapshot(configuration: nil) { emit("split-web", image) }

        let edited = editor.string
        editor.setSelectedRange(NSRange(location: (edited as NSString).length - 1, length: 1))
        key(11, "b", .command)
        check("⌘B 굵게", editor.string.hasSuffix("점검 **둘**"))
        await endOfKey()
        key(6, "z", .command)
        check("⌘Z 되돌리기", editor.string == edited)
        await endOfKey()
        await pause(0.5)
        check("되돌린 글이 미리보기에도 보임", await !webText("return document.querySelector('main').innerHTML").contains("<strong>둘</strong>"))

        let saved: Error? = await withCheckedContinuation { c in
            doc.save(to: url, ofType: MarkdownDocument.type, for: .saveOperation) { c.resume(returning: $0) }
        }
        let bytes = (try? Data(contentsOf: url)) ?? Data()
        let head = original.map { bytes.starts(with: $0) } ?? false
        check("저장", saved == nil && !doc.isDocumentEdited, saved.map { "\($0)" } ?? "")
        check("고치지 않은 앞부분은 바이트까지 그대로", head)
        check("다시 읽으면 같은 글", (try? TextFile(data: bytes))?.text == editor.string)

        let pdf = FileManager.default.temporaryDirectory.appendingPathComponent("format-check.pdf")
        do {
            try await controller.exportPDF(to: pdf)
            let document = PDFDocument(url: pdf)
            let words = document?.string ?? ""
            check("PDF", words.contains("점검"), "\(document?.pageCount ?? 0)쪽")
            if let page = document?.page(at: 0) { emit("pdf", page.thumbnail(of: NSSize(width: 900, height: 1270), for: .mediaBox)) }
        } catch { check("PDF", false, "\(error)") }
        try? FileManager.default.removeItem(at: pdf)

        editor.insertText("\n끄기 직전", replacementRange: NSRange(location: (editor.string as NSString).length, length: 0))
        await endOfKey()
        check("끄기 전 고침", doc.isDocumentEdited && editor.string != before)
        print("[format] \(failures == 0 ? "끄기 전까지 통과" : "실패 \(failures)")"); fflush(stdout)
        NSApp.terminate(nil) // 저장하지 않은 글이 끌 때 자동 저장되는지는 스크립트가 파일로 확인한다
    }

    // MARK: 미리보기

    static func run(preview doc: PreviewDocument, controller: PreviewWindowController) async {
        guard let window = controller.window, let url = doc.fileURL else { return }
        await pause(4)
        // 엑셀 훑어보기는 웹 화면으로 그려진다. 그 안의 글자가 실제로 나왔는지 본다
        func web(in view: NSView?) -> WKWebView? {
            guard let view else { return nil }
            return view as? WKWebView ?? view.subviews.lazy.compactMap { web(in: $0) }.first
        }
        let page = web(in: controller.preview)
        let words = try? await page?.evaluateJavaScript(
            "[document, ...Array.from(document.querySelectorAll('iframe'), f => f.contentDocument)].map(d => d?.body?.innerText || '').join(' ')") as? String
        check("훑어보기 화면에 내용이 보임", !(words ?? "").isEmpty, (words ?? "없음").replacingOccurrences(of: "\n", with: " ").prefix(80).description)
        if let image = try? await page?.takeSnapshot(configuration: nil) { emit("preview-web", image) }
        let save = NSMenuItem(title: "", action: #selector(NSDocument.save(_:)), keyEquivalent: "")
        check("저장 메뉴 꺼짐", !doc.validateUserInterfaceItem(save) && !doc.isDocumentEdited)
        let apps = ExternalApps.list(for: url).map { $0.deletingPathExtension().lastPathComponent }
        check("다른 앱 목록에 이 앱은 없음", !apps.contains("HangeulStation"), apps.joined(separator: ", "))
        await snapshot("preview", window)
        finish()
    }

    // MARK: 화면 찍기 (샌드박스라 표준 출력으로 내보낸다)

    private static func snapshot(_ name: String, _ window: NSWindow) async {
        // 다른 프로세스가 그리는 웹·훑어보기 화면까지 담으려면 창 그림이 필요하다. 숨긴 창이라 내 창만 찍힌다
        await pause(0.5)
        guard let view = window.contentView?.superview, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        emit(name, image)
    }

    private static func emit(_ name: String, _ image: NSImage) {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return }
        print("[format-shot] \(name) \(png.base64EncodedString())"); fflush(stdout)
    }
}
#endif
