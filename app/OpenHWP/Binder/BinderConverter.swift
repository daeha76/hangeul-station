// 묶음 속 한글 문서를 한 개씩 PDF로 바꾼다. 화면에 띄우지 않는 편집기 하나를 돌려 쓴다.
// 비유: 뒷방의 복사기 한 대. 서류를 차례로 넣으면 인쇄할 때와 똑같은 사본이 나온다.
// 편집기의 인쇄 경로(print.pages → PagePDFRenderer)를 그대로 쓰므로 묶음에서 본 모양 = 따로 인쇄한 모양이다.
import AppKit
import PDFKit

@MainActor
final class BinderConverter {
    private var editor: EditorWindowController?
    /// 문서 하나에 쓰는 시간의 한도. 넘으면 편집기를 버리고 다음 문서는 새 편집기로 한다.
    private let timeout: Duration = .seconds(180)

    struct Converted {
        let pdf: PDFDocument
        /// 앞쪽에서 글이나 표가 이어지는 쪽 번호(1부터)
        let continued: Set<Int>
    }

    func convert(_ data: Data, fileName: String) async throws -> Converted {
        do {
            return try await Self.withDeadline(timeout) { try await self.run(data, fileName: fileName) }
        } catch {
            editor = nil // 실패한 문서의 창이나 잠금이 남아 다음 문서를 막지 않게
            throw error
        }
    }

    private func run(_ data: Data, fileName: String) async throws -> Converted {
        let editor = self.editor ?? EditorWindowController(temporaryStore: true)
        self.editor = editor
        await editor.bridge.waitUntilReady()
        // 암호 창을 닫으면 편집기는 앞 문서를 그대로 들고 있다. 문서가 정말 바뀌었는지 확인하지 않으면
        // 앞 문서의 쪽이 이 문서 이름으로 섞여 나온다.
        let before = try await editor.bridge.request("state")["documentEpoch"] as? Int
        try await editor.bridge.loadDocument(data, fileName: fileName)
        let after = try await editor.bridge.request("state")["documentEpoch"] as? Int
        guard let after, after != before else { throw ConvertError.notOpened }
        try Task.checkCancellation()
        let pages = try PrintPages(try await editor.bridge.request("print.pages"))
        // 이어진 쪽을 못 알아내도 묶음은 볼 수 있다(옮길 때 묻지 않을 뿐)
        let continued = try? await editor.bridge.request("pages.continued")["pages"] as? [Int]
        return Converted(pdf: try await PagePDFRenderer().render(pages), continued: Set(continued ?? []))
    }

    enum ConvertError: LocalizedError {
        case notOpened, timedOut
        var errorDescription: String? {
            switch self {
            case .notOpened: return "문서를 열지 못했어요. 암호가 걸린 문서일 수 있어요."
            case .timedOut: return "문서를 바꾸는 데 시간이 너무 걸려 멈췄어요."
            }
        }
    }

    /// 편집기가 답하지 않아도(웹 프로세스 종료 등) 반드시 끝나게 한다.
    private static func withDeadline<T>(_ limit: Duration, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            var pending: CheckedContinuation<T, Error>? = continuation
            func finish(_ result: Result<T, Error>) {
                pending?.resume(with: result)
                pending = nil
            }
            let job = Task { @MainActor in
                do { finish(.success(try await work())) } catch { finish(.failure(error)) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: limit)
                guard pending != nil else { return }
                job.cancel()
                finish(.failure(ConvertError.timedOut))
            }
        }
    }
}
