// 묶음 속 한글 문서를 한 개씩 PDF로 바꾼다. 문서마다 화면에 띄우지 않는 새 편집기를 쓴다.
// 비유: 뒷방의 복사기. 앞 서류의 자국이 남지 않게 매번 유리를 닦고 넣는다. 편집기를 돌려 쓰면 앞 문서가
// 불러온 글꼴이 남아, 뒤 문서의 글꼴이 따로 열었을 때와 다르게 그려진다.
// 편집기의 인쇄 경로(print.pages → PagePDFRenderer)를 그대로 쓰므로 묶음에서 본 모양 = 따로 인쇄한 모양이다.
import AppKit
import HwpKit
import PDFKit

@MainActor
enum BinderConverter {
    /// 문서 하나에 쓰는 시간의 한도
    private static let timeout: Duration = .seconds(180)

    struct Converted {
        let pdf: PDFDocument
        /// 앞쪽에서 글이나 표가 이어지는 쪽 번호(1부터)
        let continued: Set<Int>
        /// 쪽 순서를 바꿔 저장할 때 쓴다. 못 알아냈으면 빈 배열(저장만 못 한다)
        let places: [Place]
    }

    struct Place {
        let start: HwpPageStart
        /// 머리말·꼬리말을 뺀 본문 자리. 쪽 크기에 대한 비율, 왼쪽 위 기준
        let body: CGRect

        init?(_ raw: [String: Any]) {
            guard let section = raw["section"] as? Int, let para = raw["para"] as? Int,
                  let body = (raw["body"] as? [NSNumber])?.map(\.doubleValue), body.count == 4 else { return nil }
            start = HwpPageStart(section: section, para: para)
            self.body = CGRect(x: body[0], y: body[1], width: body[2], height: body[3])
        }
    }

    static func convert(_ data: Data, fileName: String) async throws -> Converted {
        try await withDeadline(timeout) { try await run(data, fileName: fileName) }
    }

    private static func run(_ data: Data, fileName: String) async throws -> Converted {
        let editor = EditorWindowController(temporaryStore: true)
        await editor.bridge.waitUntilReady()
        // 암호 창을 닫으면 편집기는 처음의 빈 문서를 그대로 들고 있다. 문서가 정말 바뀌었는지 확인하지 않으면
        // 빈 쪽이 이 문서 이름으로 나온다.
        let before = try await editor.bridge.request("state")["documentEpoch"] as? Int
        try await editor.bridge.loadDocument(data, fileName: fileName)
        let after = try await editor.bridge.request("state")["documentEpoch"] as? Int
        guard let after, after != before else { throw ConvertError.notOpened }
        try Task.checkCancellation()
        let pages = try PrintPages(try await editor.bridge.request("print.pages"))
        // 이어진 쪽을 못 알아내도 묶음은 볼 수 있다(옮길 때 묻지 않을 뿐)
        let links = try? await editor.bridge.request("pages.continued")
        let places = (links?["places"] as? [[String: Any]] ?? []).compactMap(Place.init)
        return Converted(pdf: try await PagePDFRenderer().render(pages), continued: Set(links?["pages"] as? [Int] ?? []), places: places)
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
