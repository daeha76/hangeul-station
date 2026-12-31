// 이전 버전 점검 (개발용 빌드 전용): 숨긴 앱에서 고치기 → 저장 → 이전 버전 남음 → 되돌리기까지 돌린다.
//   app/tools/version-check.sh <개발용 HangeulStation.app> <문서>
#if DEBUG
import AppKit

@MainActor
enum VersionTest {
    static var enabled: Bool { ProcessInfo.processInfo.environment["OPENHWP_VERSIONTEST"] == "1" }
    private static var started = false

    static func run(doc: HwpFileDocument, editor: EditorWindowController) async {
        guard !started, let window = editor.window, let url = doc.fileURL, let type = doc.fileType else { return }
        started = true // 되돌리기·사본 열기도 불러오기를 거친다
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if !ok { failures += 1 }
            print("[version] \(ok ? "PASS" : "FAIL") \(name) \(detail)"); fflush(stdout)
        }
        func bytes(_ url: URL) -> Data { (try? Data(contentsOf: url)) ?? Data() }
        func versions() -> [NSFileVersion] { VersionHistory.versions(of: url) }
        func press(_ text: String) async {
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                 windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                                 isARepeat: false, keyCode: 0).map(window.sendEvent)
            }
            try? await Task.sleep(for: .milliseconds(600))
        }
        func save(_ op: NSDocument.SaveOperationType) async -> Data {
            let error: Error? = await withCheckedContinuation { c in doc.save(to: url, ofType: doc.fileType ?? type, for: op) { c.resume(returning: $0) } }
            if let error { check("저장", false, "\(error)") }
            return bytes(url)
        }
        window.makeFirstResponder(editor.webView)
        try? await Task.sleep(for: .seconds(1))
        let original = bytes(url)

        await press("a")
        check("글자가 들어감", doc.isDocumentEdited)
        let first = await save(.autosaveInPlaceOperation)
        check("첫 자동 저장이 연 상태를 남김", versions().map { bytes($0.url) } == [original] && first != original, "\(versions().count)개")
        await press("b")
        _ = await save(.autosaveInPlaceOperation)
        check("이어지는 자동 저장은 쌓이지 않음", versions().count == 1, "\(versions().count)개")
        await press("c")
        let saved = await save(.saveOperation)
        await press("d")
        _ = await save(.autosaveInPlaceOperation)
        check("직접 저장한 상태를 남김", versions().count == 2 && versions().contains { bytes($0.url) == saved }, "\(versions().count)개")

        // 저장하지 않은 글자가 있는 채로 처음 상태로 되돌리기
        await press("e")
        guard let oldest = versions().first(where: { bytes($0.url) == original }) else { exit(1) }
        do { try await doc.restore(oldest) } catch { check("되돌리기", false, "\(error)") }
        try? await Task.sleep(for: .seconds(2))
        check("되돌리면 처음 내용", bytes(url) == original && !doc.isDocumentEdited)
        // 되돌리기 직전에 저장하지 않았던 "e"까지 든 버전이 가장 최근 것으로 하나 늘어야 한다
        let newest = versions().first.map { bytes($0.url) }
        check("되돌리기 전 내용도 남음", versions().count == 3 && newest != original && newest != saved, versions().map(VersionHistory.title).joined(separator: " / "))
        await press("f")
        let again = await save(.saveOperation)
        check("되돌린 뒤에도 고치고 저장됨", again != original && doc.fileURL == url, "\(versions().count)개")

        do {
            try doc.openCopy(of: oldest)
            try? await Task.sleep(for: .seconds(2))
            let copy = NSDocumentController.shared.documents.first { $0 !== doc }
            check("사본으로 열기", copy != nil && copy?.fileURL != url && bytes(url) == again, copy?.displayName ?? "없음")
        } catch { check("사본으로 열기", false, "\(error)") }
        print("[version] \(failures == 0 ? "모두 통과" : "실패 \(failures)")"); fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }
}
#endif
