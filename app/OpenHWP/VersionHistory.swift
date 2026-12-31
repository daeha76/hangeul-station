// 이전 버전: 저장으로 덮어쓰기 직전의 내용을 맥 버전 기록에 남기고, 파일 > 이전 버전에서 골라 열거나 되돌린다.
// 비유: 새 원고로 갈아 끼우기 전에 옛 원고를 날짜 적힌 서랍에 넣어 두는 일. 서랍(보관·정리)은 macOS가 맡는다.
// 저장을 직접 하느라(HwpFileDocument.writeVerified) NSDocument가 해 주던 이 단계가 빠져 있었다.
import AppKit

struct VersionHistory {
    /// 자동 저장은 글자를 칠 때마다 온다. 자동 저장끼리는 이 간격으로만 남긴다.
    static let autosaveInterval: TimeInterval = 10 * 60

    /// 지금 디스크 내용이 꼭 남겨야 할 것인지(처음 연 상태, 또는 사용자가 직접 저장한 상태)
    private var isMilestone = true
    private var lastKept = Date.distantPast

    /// 덮어쓰기 직전에 부른다. 남기지 못해도 저장은 막지 않는다(버전 기록이 없는 외장·네트워크 디스크가 있다).
    mutating func keep(_ url: URL, for operation: NSDocument.SaveOperationType) {
        if isMilestone || Date().timeIntervalSince(lastKept) >= Self.autosaveInterval {
            do {
                try Self.add(url)
                lastKept = Date()
            } catch { NSLog("OpenHWP: 이전 버전을 남기지 못함: %@", String(describing: error)) }
        }
        isMilestone = operation == .saveOperation
    }

    static func add(_ url: URL) throws { _ = try NSFileVersion.addOfItem(at: url, withContentsOf: url) }

    /// 최근 것부터
    static func versions(of url: URL) -> [NSFileVersion] {
        (NSFileVersion.otherVersionsOfItem(at: url) ?? []).filter(\.hasLocalContents)
            .sorted { ($0.modificationDate ?? .distantPast) > ($1.modificationDate ?? .distantPast) }
    }

    static func title(_ version: NSFileVersion) -> String {
        guard let date = version.modificationDate else { return "날짜 모름" }
        let format = DateFormatter()
        format.locale = Locale(identifier: "ko_KR")
        format.dateFormat = "yyyy년 M월 d일 (E) a h시 m분 s초"
        return format.string(from: date)
    }
}

/// 파일 > 이전 버전 ▸ 날짜 목록. 펼칠 때마다 앞 창의 문서에서 읽는다.
@MainActor
final class VersionMenu: NSObject, NSMenuDelegate {
    private static let shared = VersionMenu()
    private static let limit = 30

    static func make() -> NSMenu {
        let menu = NSMenu(title: "이전 버전")
        menu.delegate = shared
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let document = NSDocumentController.shared.currentDocument as? HwpFileDocument
        let versions = document?.fileURL.map(VersionHistory.versions) ?? []
        for version in versions.prefix(Self.limit) {
            let item = menu.addItem(withTitle: VersionHistory.title(version), action: #selector(HwpFileDocument.chooseVersion(_:)), keyEquivalent: "")
            item.target = document
            item.representedObject = version
        }
        if versions.isEmpty { menu.addItem(withTitle: "아직 없어요", action: nil, keyEquivalent: "") }
    }
}

extension HwpFileDocument {
    /// 고른 버전을 사본으로 열어 볼지, 이 문서를 그 버전으로 되돌릴지 묻는다.
    @objc func chooseVersion(_ sender: NSMenuItem) {
        guard let version = sender.representedObject as? NSFileVersion, let window = windowForSheet else { return }
        let alert = NSAlert()
        alert.messageText = "\(VersionHistory.title(version)) 버전"
        alert.informativeText = "사본으로 열면 지금 문서는 그대로예요. 되돌리면 지금 내용도 이전 버전으로 남아서 다시 돌아올 수 있어요."
        alert.addButton(withTitle: "사본으로 열기")
        alert.addButton(withTitle: "이 버전으로 되돌리기")
        alert.addButton(withTitle: "취소")
        Task {
            do {
                switch await alert.beginSheetModal(for: window) {
                case .alertFirstButtonReturn: try openCopy(of: version)
                case .alertSecondButtonReturn: try await restore(version)
                default: break
                }
            } catch { presentError(error) }
        }
    }

    func openCopy(of version: NSFileVersion) throws {
        let name = "\(fileURL?.deletingPathExtension().lastPathComponent ?? displayName ?? "문서") (\(VersionHistory.title(version)))"
        try NSDocumentController.shared.duplicateDocument(withContentsOf: version.url, copying: true, displayName: name)
    }

    func restore(_ version: NSFileVersion) async throws {
        guard let url = fileURL, let type = fileType else { return }
        let old = try Data(contentsOf: version.url)
        // 저장하지 않은 내용까지 이전 버전에 남긴 뒤에 되돌린다
        if isDocumentEdited {
            let error: Error? = await withCheckedContinuation { c in save(to: url, ofType: type, for: .saveOperation) { c.resume(returning: $0) } }
            if let error { throw error }
        }
        await withCheckedContinuation { c in whenIdle { c.resume() } }
        try VersionHistory.add(url)
        try Self.replace(url, with: old)
        try revert(toContentsOf: url, ofType: DocType.sniff(old) ?? type)
        history = VersionHistory()
    }
}
