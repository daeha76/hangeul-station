// 넘겨보기 점검 (개발용 빌드 전용): 숨긴 앱에서 실제 문서 열기 → 키보드로 쪽 넘기기 → 보기 메뉴로 수정 화면 전환을 돌린다.
//   app/tools/reader-check.sh <개발용 HangeulStation.app> <문서> [스크린샷.png]
#if DEBUG
import AppKit
import WebKit

@MainActor
enum ReaderTest {
    static var enabled: Bool { ProcessInfo.processInfo.environment["OPENHWP_READERTEST"] == "1" }

    static func run(doc: HwpFileDocument, editor: EditorWindowController) async {
        guard let window = editor.window else { return }
        let web = editor.webView
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String) {
            if !ok { failures += 1 }
            print("[reader] \(ok ? "PASS" : "FAIL") \(name) \(detail)"); fflush(stdout)
        }
        func state() async -> String {
            let script = """
            (() => { const r = document.getElementById('reader');
              const n = r && r.querySelector('footer input').value;
              return (document.documentElement.dataset.reader || 'edit') + ' ' + (n || '-') + ' '
                + !!(n && r.querySelector('.reader-page[data-page="' + (n - 1) + '"] svg')); })()
            """
            return (try? await web.evaluateJavaScript(script) as? String) ?? "응답 없음"
        }
        func key(_ code: UInt16, _ character: Int) async {
            let text = String(UnicodeScalar(character)!)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .function,
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, characters: text, charactersIgnoringModifiers: text,
                                                isARepeat: false, keyCode: code) { window.sendEvent(event) }
            }
            try? await Task.sleep(for: .milliseconds(900))
        }
        func menuTitle() -> String {
            let item = NSMenuItem(title: "", action: #selector(HwpFileDocument.toggleReader(_:)), keyEquivalent: "")
            return doc.validateUserInterfaceItem(item) ? item.title : "꺼짐"
        }
        window.makeFirstResponder(web)
        try? await Task.sleep(for: .seconds(1))
        var now = await state()
        check("파일을 열면 넘겨보기", now == "open 1 true" && menuTitle() == "수정하기", "\(now) 메뉴=\(menuTitle())")
        await key(121, NSPageDownFunctionKey); now = await state()
        check("Page Down", now == "open 2 true", now)
        await snapshot(web)
        await key(116, NSPageUpFunctionKey); now = await state()
        check("Page Up", now == "open 1 true", now)
        await key(119, NSEndFunctionKey); now = await state()
        check("End", now.hasPrefix("open ") && now.hasSuffix("true") && now != "open 1 true", now)
        await key(0, 97); now = await state()
        check("글자를 쳐도 문서는 그대로", !doc.isDocumentEdited, now)
        doc.toggleReader(nil); try? await Task.sleep(for: .seconds(1)); now = await state()
        check("보기 메뉴로 수정 화면", now.hasPrefix("edit") && menuTitle() == "넘겨보기", "\(now) 메뉴=\(menuTitle())")
        await key(0, 97)
        check("수정 화면에서는 글자가 들어감", doc.isDocumentEdited, "")
        doc.toggleReader(nil); try? await Task.sleep(for: .seconds(2)); now = await state()
        check("다시 넘겨보기", now.hasPrefix("open ") && now.hasSuffix("true"), now)
        print("[reader] \(failures == 0 ? "모두 통과" : "실패 \(failures)")"); fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }

    /// 샌드박스라 바깥 폴더에 못 쓴다: 표준 출력에 base64로 내보내고 스크립트가 되살린다
    private static func snapshot(_ web: WKWebView) async {
        guard let image = try? await web.takeSnapshot(configuration: nil),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return }
        print("[reader-shot] " + png.base64EncodedString()); fflush(stdout)
    }
}
#endif
