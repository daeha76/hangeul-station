// 꾸민 화면. WKWebView에 HTML만 보이고, 문서 안의 스크립트·HTML은 실행하지 않으며 외부로 접속하지 않는다.
import AppKit
import MarkdownKit
import UniformTypeIdentifiers
import WebKit

@MainActor
final class MarkdownPreview: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    private var loaded = false
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []
    private var latest = 0

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.loadHTMLString(Self.page, baseURL: nil)
    }

    func show(_ source: String, folder: URL?) async {
        latest += 1
        let turn = latest
        let html = await Task.detached(priority: .userInitiated) {
            MarkdownHTML.render(source) { LocalPicture.dataURL($0, in: folder) }
        }.value
        if !loaded { await withCheckedContinuation { loadWaiters.append($0) } }
        guard turn == latest else { return }
        // 통째로 다시 열지 않고 본문만 바꿔 보던 자리를 지킨다
        _ = try? await webView.callAsyncJavaScript("document.querySelector('main').innerHTML = html",
                                                   arguments: ["html": html], in: nil, contentWorld: .defaultClient)
    }

    func scroll(to ratio: Double) {
        guard loaded else { return }
        webView.callAsyncJavaScript(
            "const e = document.scrollingElement; e.scrollTop = r * (e.scrollHeight - innerHeight)",
            arguments: ["r": ratio], in: nil, in: .defaultClient)
    }

    // MARK: 인쇄·PDF

    func print(title: String, window: NSWindow) {
        let operation = operation(NSPrintInfo.shared)
        operation.jobTitle = title
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// 인쇄와 같은 쪽 나눔으로 PDF를 만든다. 앱 임시 폴더에 만든 뒤 고른 자리로 옮긴다
    func exportPDF(to url: URL) async throws {
        guard let window = webView.window else { throw PDFOutput.OutputError.encodingFailed }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = temporary
        let operation = operation(info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        let finish = PrintFinish()
        // 웹 화면 인쇄는 창에 붙여 돌려야 끝난다(run()은 빈 쪽이 나온다)
        let done = await withCheckedContinuation { continuation in
            finish.continuation = continuation
            operation.runModal(for: window, delegate: finish,
                               didRun: #selector(PrintFinish.printed(_:success:context:)), contextInfo: nil)
        }
        guard done, let data = try? Data(contentsOf: temporary), data.starts(with: Data("%PDF".utf8)) else {
            throw PDFOutput.OutputError.encodingFailed
        }
        try data.write(to: url, options: .atomic)
    }

    private func operation(_ base: NSPrintInfo) -> NSPrintOperation {
        let info = base.copy() as? NSPrintInfo ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        (info.topMargin, info.bottomMargin, info.leftMargin, info.rightMargin) = (56, 56, 56, 56)
        let operation = webView.printOperation(with: info)
        operation.view?.frame = NSRect(origin: .zero, size: info.paperSize)
        return operation
    }

    // MARK: 탐색 제한 — 링크는 눌렀을 때만 기본 브라우저로

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        loadWaiters.forEach { $0.resume() }
        loadWaiters.removeAll()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loaded = false
        webView.loadHTMLString(Self.page, baseURL: nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if url.scheme == "about" { return .allow } // 처음 열기와 문서 안 자리(#제목)
        if action.navigationType == .linkActivated, ["http", "https", "mailto"].contains(url.scheme ?? "") {
            NSWorkspace.shared.open(url)
        }
        return .cancel
    }

    private static let page = """
    <!DOCTYPE html><html lang="ko"><head><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:">
    <style>
    :root { color-scheme: light dark; --line: #d8dbe0; --soft: #f4f5f7; --dim: #667; --link: #0a60c2; }
    @media screen and (prefers-color-scheme: dark) { :root { --line: #44474d; --soft: #2a2c30; --dim: #a0a4ab; --link: #6cb2ff; } }
    body { margin: 0; font: 16px/1.7 -apple-system, "Apple SD Gothic Neo", sans-serif; word-break: keep-all; overflow-wrap: anywhere; }
    main { max-width: 760px; margin: 0 auto; padding: 32px 36px 64px; }
    h1, h2, h3, h4, h5, h6 { line-height: 1.35; margin: 1.6em 0 .6em; break-after: avoid; }
    h1 { font-size: 1.9em; } h2 { font-size: 1.45em; } h3 { font-size: 1.2em; } h4, h5, h6 { font-size: 1em; }
    h1, h2 { padding-bottom: .25em; border-bottom: 1px solid var(--line); }
    main > :first-child { margin-top: 0; }
    p, ul, ol, table, pre, blockquote { margin: 0 0 1em; }
    ul, ol { padding-left: 1.7em; } li > p { margin: .2em 0; } li > ul, li > ol { margin: 0; }
    li:has(> p > input) { list-style: none; } li > p > input { margin: 0 .3em 0 -1.4em; }
    a { color: var(--link); }
    code, pre { font: .88em/1.55 ui-monospace, "SF Mono", Menlo, monospace; }
    code { background: var(--soft); border-radius: 4px; padding: .15em .35em; }
    pre { background: var(--soft); border-radius: 8px; padding: 14px 16px; white-space: pre-wrap; }
    pre code { background: none; padding: 0; font-size: 1em; }
    blockquote { border-left: 3px solid var(--line); padding-left: 1em; color: var(--dim); }
    table { border-collapse: collapse; } th, td { border: 1px solid var(--line); padding: 6px 12px; text-align: left; }
    th { background: var(--soft); } .center { text-align: center; } .right { text-align: right; } tr, img { break-inside: avoid; }
    hr { border: 0; border-top: 1px solid var(--line); margin: 2em 0; } img { max-width: 100%; }
    .picture { display: inline-block; padding: .3em .8em; border: 1px dashed var(--line); border-radius: 6px; color: var(--dim); }
    @media print { :root { color-scheme: light; } main { max-width: none; padding: 0; } body { font-size: 11pt; } }
    </style></head><body><main></main></body></html>
    """
}

private final class PrintFinish: NSObject {
    var continuation: CheckedContinuation<Bool, Never>?
    @objc func printed(_ operation: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
        continuation?.resume(returning: success)
        continuation = nil
    }
}

/// 문서와 같은 폴더 아래의 그림만 읽는다. 지금은 앱이 연 파일만 읽을 수 있어(샌드박스) 대부분 자리표시로 보이고,
/// 탐색기에서 폴더를 허락받으면 그대로 보이게 된다.
enum LocalPicture {
    private static let sizeLimit = 10_000_000

    static func dataURL(_ path: String, in folder: URL?) -> String? {
        guard let folder, let decoded = path.removingPercentEncoding, URL(string: path)?.scheme == nil else { return nil }
        let root = folder.resolvingSymlinksInPath().path + "/"
        let file = folder.appendingPathComponent(decoded).resolvingSymlinksInPath()
        guard file.path.hasPrefix(root), let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image),
              let mime = type.preferredMIMEType,
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= sizeLimit,
              let data = try? Data(contentsOf: file) else { return nil }
        return "data:\(mime);base64,\(data.base64EncodedString())"
    }
}
