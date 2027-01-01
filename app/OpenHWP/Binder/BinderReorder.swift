// 바꾼 쪽 순서를 한글 문서로 저장한다: 새 문서 만들기 → 다시 그려 원래 쪽과 견주기 → 사본 또는 덮어쓰기.
// 비유: 제본소. 순서를 바꿔 새로 묶은 책을 원래 책과 한 장씩 대 본 다음에 건네준다.
import AppKit
import BinderKit
import HwpKit
import PDFKit
import UniformTypeIdentifiers

@MainActor
struct BinderReorder {
    enum Target { case copy(URL), original }

    let item: BinderItem
    let bytes: Data
    /// 새 문서를 다시 그린 것
    let converted: BinderConverter.Converted
    /// 새 순서(원래 쪽 번호)
    let order: [Int]
    /// 이어진 쪽을 붙이느라 화면의 순서와 달라졌는지
    let rejoined: Bool
    /// 새 문서에서의 쪽 번호: 본문이 달라진 쪽 / 머리말·꼬리말·쪽 번호만 달라진 쪽
    let bodyChanged: [Int]
    let edgeChanged: [Int]

    var pageCountChanged: Bool { converted.pdf.pageCount != order.count }

    var summary: String {
        var lines: [String] = []
        if rejoined {
            lines.append("글이나 표가 이어진 쪽은 한글 문서에서 끊을 수 없어 붙여서 옮겼어요. 새 순서: \(Self.list(order, separator: " → "))쪽")
        }
        if pageCountChanged {
            lines.append("쪽 수가 \(order.count)쪽에서 \(converted.pdf.pageCount)쪽으로 달라졌어요. 사본으로 저장해 확인해 주세요.")
        } else if bodyChanged.isEmpty {
            lines.append("모든 쪽의 본문이 원래와 같아요.")
        } else {
            lines.append("본문이 달라진 쪽: \(Self.list(bodyChanged))쪽(새 순서 기준). 자동으로 매겨지는 번호가 바뀌었거나 글 자리가 옮겨졌을 수 있어요.")
        }
        if !edgeChanged.isEmpty { lines.append("쪽 번호나 머리말이 달라진 쪽: \(Self.list(edgeChanged))쪽") }
        return lines.joined(separator: "\n\n")
    }

    private static func list(_ pages: [Int], separator: String = ", ") -> String {
        let limit = 20
        return pages.prefix(limit).map(String.init).joined(separator: separator) + (pages.count > limit ? " 등 \(pages.count)" : "")
    }

    // MARK: 만들기

    static func make(_ item: BinderItem) async throws -> BinderReorder {
        let shown = item.pages.map(\.number), stamp = item.stamp, url = item.url
        let old = Dictionary(uniqueKeysWithValues: item.pages.map { ($0.number, $0.pdf) })
        let starts = item.places.map(\.start), bodies = item.places.map(\.body)
        guard starts.count == shown.count else { throw Issue.unknownPlaces }
        let order = PageJoin.joined(shown, continued: item.continued)
        guard order != order.sorted() else { throw Issue.nothingLeft }

        let bytes: Data
        do {
            bytes = try await Task.detached(priority: .userInitiated) {
                try HwpReorder.make(Data(contentsOf: url), starts: starts, order: order)
            }.value
        } catch let failure as ReorderFailure { throw Issue.failed(failure) }
        guard BinderDocument.stamp(of: url) == stamp else { throw Issue.changed }

        let converted = try await BinderConverter.convert(bytes, fileName: item.file)
        var body: [Int] = [], edge: [Int] = []
        if converted.pdf.pageCount == order.count {
            for (index, number) in order.enumerated() {
                guard let before = old[number], let after = converted.pdf.page(at: index) else { continue }
                switch PageLook.compare(before, after, body: bodies[number - 1]) {
                case .same: break
                case .edge: edge.append(index + 1)
                case .body: body.append(index + 1)
                }
                await Task.yield() // 쪽이 많아도 화면이 멈추지 않게
            }
        }
        return BinderReorder(item: item, bytes: bytes, converted: converted, order: order, rejoined: order != shown,
                             bodyChanged: body, edgeChanged: edge)
    }

    enum Issue: LocalizedError {
        case unknownPlaces, nothingLeft, changed, isOpen, noVersion, failed(ReorderFailure)
        var errorDescription: String? {
            switch self {
            case .unknownPlaces: return "쪽이 어디서 시작하는지 알아내지 못해 만들지 못했어요."
            case .nothingLeft: return "이어진 쪽을 붙이면 원래 순서와 같아요. 글이나 표가 이어진 쪽은 한글 문서에서 끊을 수 없어요."
            case .changed: return "그사이 문서가 바뀌어 저장하지 않았어요. 다시 해 주세요."
            case .isOpen: return "이 문서가 편집 창에 열려 있어 덮어쓰지 않았어요. 편집 창을 닫고 다시 해 주세요."
            case .noVersion: return "이전 버전을 남길 수 없는 위치라 덮어쓰지 않았어요. 사본으로 저장해 주세요."
            case .failed(.joined): return "여러 쪽에 걸친 내용이 있어 이 순서로는 한글 문서를 만들 수 없어요. PDF로는 내보낼 수 있어요."
            case .failed(.unsupported): return "바탕쪽처럼 아직 옮길 수 없는 설정이 있어 한글 문서를 만들지 못했어요. PDF로는 내보낼 수 있어요."
            case .failed: return "바꾼 순서로 만든 문서가 검사를 통과하지 못해 저장하지 않았어요. 원본은 그대로예요."
            }
        }
    }

    // MARK: 묻기

    func ask(in window: NSWindow) async -> Target? {
        let alert = NSAlert()
        alert.messageText = "‘\(item.title)’을 바꾼 순서로 저장할까요?"
        alert.informativeText = summary + (pageCountChanged ? "" : "\n\n덮어쓰면 지금 문서는 이전 버전으로 남겨 둬요.")
        alert.addButton(withTitle: "사본으로 저장…")
        if !pageCountChanged { alert.addButton(withTitle: "원본에 덮어쓰기") }
        alert.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
        switch await alert.beginSheetModal(for: window) {
        case .alertFirstButtonReturn: return await chooseCopy(in: window)
        case .alertSecondButtonReturn where !pageCountChanged: return .original
        default: return nil
        }
    }

    private func chooseCopy(in window: NSWindow) async -> Target? {
        let panel = NSSavePanel()
        panel.directoryURL = item.url.deletingLastPathComponent()
        panel.nameFieldStringValue = "\(item.title) (순서 바꿈)"
        panel.allowedContentTypes = [DocType.sniff(bytes) ?? DocType.hwpx].compactMap { UTType($0) }
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return nil }
        return Self.isSame(url, item.url) ? .original : .copy(url)
    }

    // MARK: 쓰기

    func write(to url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return try bytes.write(to: url) }
        let isOpen = NSDocumentController.shared.documents.contains { $0.fileURL.map { Self.isSame($0, url) } == true }
        guard !isOpen else { throw Issue.isOpen }
        try OrigBackup.ensure(for: url)
        do { _ = try NSFileVersion.addOfItem(at: url, withContentsOf: url) } catch { throw Issue.noVersion }
        try HwpFileDocument.replace(url, with: bytes)
    }

    static func isSame(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().standardizedFileURL == b.resolvingSymlinksInPath().standardizedFileURL
    }
}

extension BinderDocument {
    func canSaveReordered(_ item: BinderItem) -> Bool {
        hasCustomPages(item) && !item.isWaiting && !item.isReordering && item.failure == nil
    }

    func saveReordered(_ item: BinderItem) async {
        guard canSaveReordered(item), let askSave else { return }
        item.isReordering = true
        onChange?()
        let made: BinderReorder
        do {
            defer {
                item.isReordering = false
                onChange?()
            }
            made = try await BinderReorder.make(item)
        } catch {
            onNotice?(error.localizedDescription)
            return
        }
        guard let target = await askSave(made) else { return }
        do {
            switch target {
            case .copy(let url):
                try made.write(to: url)
                if let folder = fileURL, BinderReorder.isSame(url.deletingLastPathComponent(), folder), excludeCopy(url.lastPathComponent) {
                    onNotice?("‘\(url.lastPathComponent)’로 저장했어요. 같은 내용이 두 번 나오지 않게 묶음에서는 빼 두었어요.")
                }
            case .original:
                guard BinderDocument.stamp(of: item.url) == item.stamp else { throw BinderReorder.Issue.changed }
                try made.write(to: item.url)
                didOverwrite(item, with: made.converted)
            }
        } catch {
            onNotice?(error.localizedDescription)
        }
    }
}

/// 두 쪽의 생김새 견주기. 같은 크기로 그려 눈에 띄게 다른 점이 있는지 본다.
enum PageLook {
    case same, edge, body

    @MainActor
    static func compare(_ a: PDFPage, _ b: PDFPage, body: CGRect) -> PageLook {
        let size = a.bounds(for: .mediaBox).size, other = b.bounds(for: .mediaBox).size
        guard abs(size.width - other.width) < 1, abs(size.height - other.height) < 1,
              let left = pixels(a, size), let right = pixels(b, size) else { return .body }
        let width = Int(size.width.rounded(.up)), height = left.count / max(width, 1)
        // 한 점은 가장자리 어림값일 수 있다. 글자 하나는 진하게 다른 점이 여러 개다
        var edge = 0, inside = 0
        let frame = CGRect(x: body.minX * size.width, y: body.minY * size.height,
                           width: body.width * size.width, height: body.height * size.height)
        for y in 0..<height {
            for x in 0..<width where abs(Int(left[y * width + x]) - Int(right[y * width + x])) > 80 {
                if frame.contains(CGPoint(x: x, y: y)) { inside += 1 } else { edge += 1 }
            }
        }
        return inside > 3 ? .body : edge > 3 ? .edge : .same
    }

    /// 회색 그림(왼쪽 위부터)
    @MainActor
    private static func pixels(_ page: PDFPage, _ size: CGSize) -> [UInt8]? {
        let width = Int(size.width.rounded(.up)), height = Int(size.height.rounded(.up))
        guard width > 0, height > 0 else { return nil }
        var data = [UInt8](repeating: 255, count: width * height)
        let drawn = data.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            page.draw(with: .mediaBox, to: context)
            return true
        }
        return drawn ? data : nil
    }
}
