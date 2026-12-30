// 앱이 다루는 파일 형식 목록. 형식 하나 = 항목 하나.
// 새 형식을 붙일 때: ① NSDocument 하위 클래스를 만들고 ② 여기 한 항목 ③ Info.plist 문서 유형에 한 항목.
// 형식끼리는 서로 모른다. 메뉴와 (앞으로 합칠) 파일 탐색기는 이 목록만 보고 무엇으로 열지 정한다.
import AppKit

struct FileFormat {
    /// 앱 안에서 할 수 있는 일
    enum Access { case edit, preview }

    let name: String
    let access: Access
    /// Info.plist의 LSItemContentTypes와 같아야 한다(개발용 빌드가 켜질 때 확인)
    let types: [String]
    let documentClass: NSDocument.Type
    /// 파일 메뉴의 "새 …" 이름. nil이면 새로 만들 수 없는 형식
    var newTitle: String?

    static let all: [FileFormat] = [
        FileFormat(name: "한글 문서", access: .edit, types: [DocType.hwpx, DocType.hwp],
                   documentClass: HwpFileDocument.self, newTitle: "새 문서"),
        FileFormat(name: "마크다운", access: .edit, types: [MarkdownDocument.type],
                   documentClass: MarkdownDocument.self, newTitle: "새 마크다운 문서"),
        // 엑셀은 미리보기만 한다. 고치기는 엑셀 같은 다른 앱에서 (대하 결정 2026-12-31)
        FileFormat(name: "엑셀 문서", access: .preview,
                   types: ["org.openxmlformats.spreadsheetml.sheet", "org.openxmlformats.spreadsheetml.sheet.macroenabled",
                           "com.microsoft.excel.xls"],
                   documentClass: PreviewDocument.self),
    ]

    static func of(type: String) -> FileFormat? { all.first { $0.types.contains(type) } }
}

/// 형식 목록을 따라 문서를 여는 컨트롤러. 앱에서 가장 먼저 만들어야 shared가 된다.
final class DocumentController: NSDocumentController {
    override func documentClass(forType typeName: String) -> AnyClass? {
        FileFormat.of(type: typeName)?.documentClass ?? super.documentClass(forType: typeName)
    }

    /// 파일 메뉴의 "새 마크다운 문서"처럼 형식을 정해 새로 만들기 (항목의 representedObject = 형식 식별자)
    @objc func newDocumentOfType(_ sender: NSMenuItem) {
        guard let type = sender.representedObject as? String else { return }
        do {
            let document = try makeUntitledDocument(ofType: type)
            addDocument(document)
            document.makeWindowControllers()
            document.showWindows()
        } catch {
            presentError(error)
        }
    }

    #if DEBUG
    /// Info.plist와 형식 목록이 어긋나면 개발용 빌드에서 바로 알 수 있게 한다
    static func checkFormats() {
        let declared = (Bundle.main.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]] ?? [])
            .flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        assert(Set(declared) == Set(FileFormat.all.flatMap(\.types)), "Info.plist 문서 유형과 FileFormat.all이 달라요")
    }
    #endif
}
