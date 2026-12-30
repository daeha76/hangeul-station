// 마크다운 → 화면용 HTML. 해석은 macOS에 들어 있는 Foundation 해석기(GitHub 문법의 표·취소선 포함)가 하고,
// 여기서는 그 결과를 태그로 옮긴다. 문서 안의 HTML은 실행하지 않고 글자 그대로 보인다.
import Foundation

public enum MarkdownHTML {
    /// 이보다 큰 글은 꾸미지 않고 원문으로 보인다
    public static let sizeLimit = 2_000_000

    /// - Parameter image: 문서에 적힌 그림 위치를 화면에 넣을 주소(data:)로 바꾼다. nil이면 자리표시로 보인다
    public static func render(_ source: String, image: @escaping (String) -> String? = { _ in nil }) -> String {
        guard source.utf8.count <= sizeLimit,
              let parsed = try? AttributedString(
                markdown: fencingFrontMatter(source),
                options: .init(allowsExtendedAttributes: false, interpretedSyntax: .full,
                               failurePolicy: .returnPartiallyParsedIfPossible))
        else { return "<pre>\(escape(source))</pre>" }
        var writer = Writer(image: image)
        for run in parsed.runs { writer.add(String(parsed[run.range].characters), run) }
        return writer.finish()
    }

    /// 맨 위의 --- 머리말은 제목으로 잘못 읽히므로 코드처럼 보인다
    static func fencingFrontMatter(_ source: String) -> String {
        var lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---"), end > 1 else { return source }
        lines[0] = "~~~~"
        lines[end] = "~~~~\n"
        return lines.joined(separator: "\n")
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// 누를 수 있는 링크: 웹·메일·문서 안 자리만
    static func linkTarget(_ url: URL) -> String? {
        if let scheme = url.scheme?.lowercased() {
            return ["http", "https", "mailto"].contains(scheme) ? url.absoluteString : nil
        }
        guard url.absoluteString.hasPrefix("#") else { return nil }
        return "#" + (url.fragment(percentEncoded: false) ?? "")
    }

    /// 제목의 자리 이름(GitHub 방식): 소문자, 빈칸은 -, 문장 부호는 뺀다
    static func anchor(_ title: String) -> String {
        String(title.lowercased().compactMap { c in
            if c == " " { return "-" }
            return c.isLetter || c.isNumber || c == "-" || c == "_" ? c : nil
        })
    }
}

private struct Writer {
    typealias Block = PresentationIntent.IntentType
    private struct Open { let block: Block; let close: String; var cells = 0 }

    let image: (String) -> String?
    private var html = ""
    private var open: [Open] = []
    /// 목록 항목을 막 열었는지([ ] 할 일 표시는 항목 맨 앞에서만 알아본다)
    private var atItemStart = false
    /// 제목은 다 읽은 뒤에야 자리 이름을 알 수 있어 잠시 모아 둔다
    private var heading: (start: Int, text: String)?
    private var anchors: [String: Int] = [:]

    init(image: @escaping (String) -> String?) { self.image = image }

    mutating func add(_ text: String, _ run: AttributedString.Runs.Run) {
        let path = Array((run.presentationIntent?.components ?? []).reversed())
        var common = 0
        while common < open.count, common < path.count, open[common].block.identity == path[common].identity { common += 1 }
        while open.count > common { closeLast() }
        for index in common..<path.count { openBlock(path[index], next: index + 1 < path.count ? path[index + 1] : nil) }

        if case .thematicBreak = path.last?.kind { return }
        heading?.text += text
        html += inline(text, run)
        atItemStart = false
    }

    mutating func finish() -> String {
        while !open.isEmpty { closeLast() }
        return html
    }

    // MARK: 블록

    private mutating func openBlock(_ block: Block, next: Block?) {
        var start = "", close = ""
        switch block.kind {
        case .paragraph: (start, close) = ("<p>", "</p>\n")
        case .header(let level): close = "</h\(min(level, 6))>\n"
        case .unorderedList: (start, close) = ("<ul>", "</ul>\n")
        case .orderedList:
            var first = 1
            if case .listItem(let ordinal) = next?.kind { first = ordinal }
            (start, close) = (first == 1 ? "<ol>" : "<ol start=\"\(first)\">", "</ol>\n")
        case .listItem: (start, close) = ("<li>", "</li>\n"); atItemStart = true
        case .blockQuote: (start, close) = ("<blockquote>", "</blockquote>\n")
        case .codeBlock: (start, close) = ("<pre><code>", "</code></pre>\n")
        case .thematicBreak: start = "<hr>\n"
        case .table: (start, close) = ("<table>", "</table>\n")
        case .tableHeaderRow, .tableRow: (start, close) = ("<tr>", "</tr>\n")
        case .tableCell(let column):
            fillCells(upTo: column)
            (start, close) = cellTags(column)
            if !open.isEmpty { open[open.count - 1].cells = column + 1 }
        @unknown default: break
        }
        html += start
        if case .header = block.kind { heading = (html.utf8.count, "") }
        open.append(Open(block: block, close: close))
    }

    private mutating func closeLast() {
        guard let last = open.last else { return }
        switch last.block.kind {
        case .tableHeaderRow, .tableRow: fillCells(upTo: columns.count)
        case .header(let level):
            if let heading {
                var id = MarkdownHTML.anchor(heading.text)
                let seen = anchors[id, default: 0]
                anchors[id] = seen + 1
                if seen > 0 { id += "-\(seen)" }
                html.insert(contentsOf: "<h\(min(level, 6)) id=\"\(MarkdownHTML.escape(id))\">", at: html.utf8.index(html.startIndex, offsetBy: heading.start))
            }
            heading = nil
        default: break
        }
        html += last.close
        open.removeLast()
    }

    // MARK: 표 (빈 칸은 해석기가 알려 주지 않아서 직접 채운다)

    private var columns: [PresentationIntent.TableColumn] {
        for item in open.reversed() { if case .table(let columns) = item.block.kind { return columns } }
        return []
    }

    private mutating func fillCells(upTo column: Int) {
        guard let row = open.last else { return }
        for index in row.cells..<max(row.cells, column) {
            let tags = cellTags(index)
            html += tags.0 + tags.1
        }
        open[open.count - 1].cells = max(row.cells, column)
    }

    private func cellTags(_ column: Int) -> (String, String) {
        var tag = "td"
        for item in open { if case .tableHeaderRow = item.block.kind { tag = "th" } }
        let columns = columns
        let side = switch columns.indices.contains(column) ? columns[column].alignment : .left {
        case .center: " class=\"center\""
        case .right: " class=\"right\""
        default: ""
        }
        return ("<\(tag)\(side)>", "</\(tag)>")
    }

    // MARK: 글자

    private func inline(_ text: String, _ run: AttributedString.Runs.Run) -> String {
        let style = run.inlinePresentationIntent ?? []
        if let url = run.imageURL { return picture(url, alt: text) }
        if style.contains(.lineBreak) { return "<br>\n" }
        if style.contains(.softBreak) { return "\n" }
        if style.contains(.blockHTML) { return "<pre class=\"html\">\(MarkdownHTML.escape(text))</pre>\n" }
        if style.contains(.inlineHTML) {
            let bare = text.lowercased().filter { $0 != " " && $0 != "/" }
            return bare == "<br>" ? "<br>" : MarkdownHTML.escape(text)
        }
        var body = text, box = ""
        if atItemStart, style.isEmpty {
            for (mark, checked) in [("[ ] ", ""), ("[x] ", " checked"), ("[X] ", " checked")] where body.hasPrefix(mark) {
                body.removeFirst(mark.count)
                box = "<input type=\"checkbox\" disabled\(checked)> "
            }
        }
        var out = MarkdownHTML.escape(body)
        if style.contains(.code) { out = "<code>\(out)</code>" }
        if style.contains(.strikethrough) { out = "<del>\(out)</del>" }
        if style.contains(.emphasized) { out = "<em>\(out)</em>" }
        if style.contains(.stronglyEmphasized) { out = "<strong>\(out)</strong>" }
        if let link = run.link, let target = MarkdownHTML.linkTarget(link) {
            out = "<a href=\"\(MarkdownHTML.escape(target))\">\(out)</a>"
        }
        return box + out
    }

    private func picture(_ url: URL, alt: String) -> String {
        let path = url.absoluteString
        let alt = alt == "\u{FFFC}" ? "" : alt // 설명이 없으면 해석기가 자리표시 글자를 준다
        if let source = image(path) {
            return "<img src=\"\(MarkdownHTML.escape(source))\" alt=\"\(MarkdownHTML.escape(alt))\">"
        }
        let name = alt.isEmpty ? (path.removingPercentEncoding ?? path) : alt
        return "<span class=\"picture\">그림: \(MarkdownHTML.escape(name))</span>"
    }
}
