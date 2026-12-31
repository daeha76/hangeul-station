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

        await checkSaving(binder, window, linked: apply, plain: plan, wait: wait, check: check)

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

    /// 바꾼 순서로 한글 문서 저장: 사본, 원본에 덮어쓰기, 거절
    private static func checkSaving(_ binder: BinderDocument, _ window: NSWindow, linked: BinderItem, plain: BinderItem,
                                    wait: (Double, () -> Bool) async -> Void, check: (String, Bool, String) -> Void) async {
        var notices: [String] = []
        var asked: BinderReorder?
        let askInWindow = binder.askSave
        binder.onNotice = { notices.append($0) }
        // 자동 번호(1. 가. 나.)는 새 순서로 다시 매겨지므로 빼고 본다
        func texts(_ pages: [PDFPage?]) -> [String] {
            pages.map { ($0?.string ?? "").replacing(/[가-하]\./, with: "").filter(\.isLetter) }
        }
        guard let folder = binder.fileURL else { return }

        // 신청서(HWPX)는 [10, 1…9]로 끊어 두었다 → 9·10쪽을 붙여 저장한다
        let original = try? Data(contentsOf: linked.url), copy = folder.appendingPathComponent("순서 바꾼 신청서.hwpx")
        binder.askSave = { asked = $0; return .copy(copy) }
        await binder.saveReordered(linked)
        let expected = [9, 10] + Array(1...8)
        check("이어진 쪽을 붙여 사본으로 저장", asked?.rejoined == true && asked?.order == expected && asked?.pageCountChanged == false,
              "\(asked?.order ?? []) \(notices)")
        check("본문이 그대로", asked?.bodyChanged == [], asked?.summary.replacingOccurrences(of: "\n\n", with: " / ") ?? "")
        check("원본은 그대로", original != nil && (try? Data(contentsOf: linked.url)) == original, "")
        await wait(60) { binder.items.contains { $0.file == copy.lastPathComponent && !$0.isWaiting } }
        let made = binder.items.first { $0.file == copy.lastPathComponent }
        let old = Dictionary(uniqueKeysWithValues: linked.pages.map { ($0.number, $0.pdf) })
        check("사본의 쪽이 새 순서대로", texts(made?.pages.map(\.pdf) ?? []) == texts(expected.map { old[$0] }), "\(made?.pages.count ?? -1)쪽")
        check("묶음 폴더에 저장한 사본은 빼 둠", made?.excluded == true && notices.count == 1, "\(notices)")

        // 계획표(HWP)는 마지막 쪽을 맨 앞으로 옮겨 원본에 덮어쓴다
        let last = plain.pages.count, before = plain.pages.map(\.pdf)
        binder.movePages(of: plain, [plain.pages[last - 1]], to: 0)
        binder.askSave = askInWindow // 실제 창으로 묻고 취소를 누른다
        let untouched = try? Data(contentsOf: plain.url)
        let saving = Task { await binder.saveReordered(plain) }
        await wait(60) { window.attachedSheet != nil }
        let buttons = window.attachedSheet.map(Self.buttonTitles) ?? []
        check("저장할 곳을 물음", Set(buttons) == ["사본으로 저장…", "원본에 덮어쓰기", "취소"], "\(buttons)")
        if let sheet = window.attachedSheet {
            window.endSheet(sheet, returnCode: .alertThirdButtonReturn)
        }
        await saving.value
        check("취소하면 저장하지 않음", (try? Data(contentsOf: plain.url)) == untouched && binder.hasCustomPages(plain), "")
        binder.askSave = { asked = $0; return .original }
        await binder.saveReordered(plain)
        // 6쪽(사업추진 내용)이 앞으로 오면 번호가 이어지던 쪽만 달라지고, 표지와 목차는 그대로여야 한다
        check("본문이 달라진 쪽만 알림", asked.map { !$0.bodyChanged.contains(2) && !$0.bodyChanged.contains(3) } == true, "\(asked?.bodyChanged ?? [])")
        check("원본에 덮어쓰기", (try? Data(contentsOf: plain.url)) == asked?.bytes && !binder.hasCustomPages(plain),
              asked?.summary.replacingOccurrences(of: "\n\n", with: " / ") ?? "\(notices)")
        check("덮어쓴 쪽이 새 순서대로", texts(plain.pages.map(\.pdf)) == texts([before[last - 1]] + before.dropLast()), "")
        let kept = NSFileVersion.otherVersionsOfItem(at: plain.url) ?? []
        check("덮어쓰기 전 내용이 이전 버전으로 남음", kept.contains { (try? Data(contentsOf: $0.url)) == untouched }, "\(kept.count)개")
        binder.undoOrder()
        check("덮어쓴 뒤 되돌리기가 쪽을 섞지 않음", !binder.hasCustomPages(plain), "\(plain.pages.map(\.number))")

        // 저장하는 사이 다른 앱이 고친 문서는 덮어쓰지 않는다
        binder.movePages(of: plain, [plain.pages[last - 1]], to: 0)
        let foreign = original ?? Data()
        binder.askSave = { made in
            try? foreign.write(to: made.item.url)
            return .original
        }
        await binder.saveReordered(plain)
        check("그사이 바뀐 문서는 덮어쓰지 않음", (try? Data(contentsOf: plain.url)) == foreign && notices.count == 2, notices.last ?? "")
        await wait(60) { !binder.items.contains(where: \.isWaiting) }
    }

    private static func buttonTitles(_ window: NSWindow) -> [String] {
        func buttons(_ view: NSView) -> [NSButton] { ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons) }
        return window.contentView.map(buttons)?.map(\.title).filter { !$0.isEmpty } ?? []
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
