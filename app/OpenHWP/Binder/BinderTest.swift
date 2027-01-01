// 문서 묶음 점검 (개발용 빌드 전용): 숨긴 앱에서 폴더 열기 → 이어 넘기기 → 순서 바꾸기 → PDF·인쇄 작업까지 돌린다.
//   app/tools/binder-check.sh <개발용 HangeulStation.app> [스크린샷.png]
#if DEBUG
import AppKit
import BinderKit
import PDFKit

@MainActor
enum BinderTest {
    static var enabled: Bool { ProcessInfo.processInfo.environment["OPENHWP_BINDERTEST"] == "1" }

    static func run(_ binder: BinderDocument) async {
        guard let controller = binder.windowControllers.first as? BinderWindowController, let window = controller.window,
              let folder = binder.fileURL else { return }
        window.setContentSize(NSSize(width: 1180, height: 820))
        let start = Date()
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { failures += 1 }
            print(String(format: "[binder %.1fs] ", Date().timeIntervalSince(start)) + "\(ok ? "PASS" : "FAIL") \(name) \(detail)"); fflush(stdout)
        }
        func wait(_ seconds: Double, until done: () -> Bool) async {
            let limit = Date().addingTimeInterval(seconds)
            while !done(), Date() < limit { try? await Task.sleep(for: .milliseconds(100)) }
        }
        func names() -> String { binder.items.map(\.title).joined(separator: ",") }
        func key(_ code: UInt16, _ character: Int, _ flags: NSEvent.ModifierFlags = .function) {
            let text = String(UnicodeScalar(character)!)
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                             context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
                .map(window.sendEvent)
        }

        await wait(60) { !binder.items.contains(where: \.isWaiting) }
        check("폴더의 한글 문서만 이름 순서로", names() == "1 신청서,2 서약서,10 계획표,깨진 문서", names())
        check("읽지 못한 문서는 표시만 하고 나머지는 연다", binder.items.last?.failure != nil && !binder.isPreparing,
              binder.items.last?.failure ?? "")
        guard binder.items.count == 4, binder.items.prefix(3).allSatisfy({ !$0.pages.isEmpty }) else { exit(1) }
        let apply = binder.items[0], pledge = binder.items[1], plan = binder.items[2]
        let counts = binder.items.map(\.pages.count)
        check("쪽 수", controller.shown.count == counts.reduce(0, +), "\(counts)")
        check("다른 문서의 쪽이 섞이지 않음", Set([apply, pledge, plan].map { $0.pages[0].pdf.string ?? "" }).count == 3)

        // 넘기기: 첫 문서 끝에서 Page Down이면 다음 문서 첫 쪽
        controller.select(counts[0] - 1)
        key(121, NSPageDownFunctionKey)
        check("Page Down이 다음 문서로 이어짐", controller.currentIndex == counts[0]
              && window.subtitle.hasPrefix("2 서약서 1/"), window.subtitle)
        key(116, NSPageUpFunctionKey)
        check("Page Up", controller.currentIndex == counts[0] - 1, window.subtitle)
        key(119, NSEndFunctionKey)
        check("End", controller.currentIndex == controller.shown.count - 1, window.subtitle)

        // 끌어 놓기와 같은 길로 순서 바꾸기
        let sidebar = controller.sidebar
        controller.select(0)
        sidebar.drop([plan], files: [], on: apply, at: -1).map(sidebar.perform)
        check("문서를 맨 앞으로", names() == "10 계획표,1 신청서,2 서약서,깨진 문서", names())
        check("보던 쪽을 따라감", window.subtitle.hasPrefix("1 신청서 1/"), window.subtitle)
        let long = [apply, pledge, plan].max { $0.pages.count < $1.pages.count }!
        let last = long.pages.last!, natural = long.pages.map(\.number)
        sidebar.outline.expandItem(long)
        // 신청서는 9쪽 표가 10쪽으로 이어진다 → 물어보고, 고른 대로 옮긴다
        check("이어진 쪽을 앎", apply.continued == [2, 4, 6, 8, 10] && pledge.continued == [3] && plan.continued.isEmpty,
              "\(apply.continued.sorted()) \(pledge.continued.sorted()) \(plan.continued.sorted())")
        sidebar.move([last], toPlace: 1)
        check("끊기는 옮기기는 묻기 전에 옮기지 않음", window.attachedSheet != nil && long.pages.map(\.number) == natural)
        window.attachedSheet.map { window.endSheet($0, returnCode: .alertThirdButtonReturn) }
        await wait(5) { window.attachedSheet == nil }
        check("취소하면 그대로", long.pages.map(\.number) == natural)
        sidebar.move([last], toPlace: 1)
        window.attachedSheet.map { window.endSheet($0, returnCode: .alertFirstButtonReturn) }
        await wait(5) { long.pages.first?.number != 1 }
        check("붙여 둔 채로 옮기기", long.pages.map(\.number) == [9, 10] + Array(1...8), "\(long.pages.map(\.number))")
        key(6, 122, .command)
        binder.askBrokenMove = { move, answer in answer(move.after) } // 아래부터는 끊고 옮긴다
        sidebar.move([last], toPlace: 1)
        check("마지막 쪽을 1쪽으로", long.pages.first === last && long.pages.count == natural.count, "\(long.pages.map(\.number))")
        check("쪽은 다른 문서로 못 옮김", sidebar.drop([last], files: [], on: long === apply ? pledge : apply, at: 0) == nil)
        check("목록이 순서를 따라감", (0..<sidebar.outline.numberOfRows).compactMap { sidebar.outline.item(atRow: $0) as? BinderItem }
            .map(\.title) == binder.items.map(\.title) && sidebar.outline.child(0, ofItem: long) as? BinderPage === last)
        await snapshot(window)
        let saved = (try? Data(contentsOf: folder.appendingPathComponent(BinderOrder.fileName))).flatMap { try? BinderOrder(data: $0) }
        check("순서가 폴더에 적힘", saved?.documents.first?.file == plan.file && saved?.pageOrder(file: long.file, count: natural.count) == long.pages.map(\.number))
        key(6, 122, .command)
        check("⌘Z로 되돌리기", long.pages.map(\.number) == natural)
        sidebar.move([last], toPlace: 1)

        // 뽑기
        binder.setExcluded(true, pledge)
        let expected = plan.pages.count + apply.pages.count
        let output = folder.appendingPathComponent("묶음.pdf")
        try? PDFOutput.write(binder.combinedPDF(), to: output)
        let pdf = PDFDocument(url: output)
        check("뺀 문서 없이 PDF 한 권", pdf?.pageCount == expected && pdf?.page(at: 0)?.string == plan.pages[0].pdf.string,
              "\(pdf?.pageCount ?? -1)/\(expected)쪽")
        check("인쇄 작업", pdf.flatMap { PDFOutput.printOperation(for: $0, title: "점검") } != nil)
        binder.setExcluded(false, pledge)

        // 더하기: 같은 이름이면 번호를 붙여 복사하고 원본은 그대로
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(apply.file)
        try? FileManager.default.removeItem(at: source)
        try? FileManager.default.copyItem(at: apply.url, to: source)
        binder.add([source], at: 0)
        check("문서 추가", binder.items.first?.title == "1 신청서 2" && FileManager.default.fileExists(atPath: source.path), names())

        // 다른 창에서 고친 것처럼 파일을 바꾸면 다시 그린다
        let before = pledge.pages.first
        try? FileManager.default.removeItem(at: pledge.url)
        try? FileManager.default.copyItem(at: source, to: pledge.url)
        await wait(20) { pledge.isWaiting }
        await wait(40) { !binder.items.contains(where: \.isWaiting) }
        check("고친 문서를 다시 그림", pledge.pages.first !== before && pledge.pages.count == apply.pages.count, "\(pledge.pages.count)쪽")
        check("고친 표시가 남지 않음", !binder.isDocumentEdited)

        // 수정하기: 넘겨보기를 거치지 않고 수정 화면
        binder.edit(apply)
        var opened: HwpFileDocument? { NSDocumentController.shared.documents.compactMap { $0 as? HwpFileDocument }.first }
        await wait(20) { opened?.windowControllers.isEmpty == false }
        let web = (opened?.windowControllers.first as? EditorWindowController)
        await web?.bridge.waitUntilReady()
        let reader = try? await web?.webView.evaluateJavaScript("document.documentElement.dataset.reader || 'edit'") as? String
        check("수정하기는 바로 수정 화면", reader == "edit", reader ?? "창 없음")

        print("[binder] \(failures == 0 ? "모두 통과" : "실패 \(failures)")"); fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }

    private static func snapshot(_ window: NSWindow) async {
        try? await Task.sleep(for: .seconds(1))
        guard let view = window.contentView?.superview, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        print("[binder-shot] " + png.base64EncodedString()); fflush(stdout)
    }
}
#endif
