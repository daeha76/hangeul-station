// 편집 화면에서 색과 굵기를 줄 범위 찾기. 정확한 해석은 미리보기가 하고, 여기서는 줄 단위로 가볍게 본다.
import Foundation

public enum MarkdownSyntax {
    public enum Kind: Sendable, Equatable { case heading, strong, emphasis, code, marker, quote, link }
    public struct Span: Sendable, Equatable { public let range: NSRange; public let kind: Kind }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }
    private static let heading = regex(#"^ {0,3}#{1,6}[ \t].*"#)
    private static let quote = regex(#"^ {0,3}>.*"#)
    private static let list = regex(#"^[ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t])?"#)
    private static let fence = regex(#"^ {0,3}(`{3,}|~{3,})"#)
    private static let inline: [(NSRegularExpression, Kind)] = [
        (regex(#"\*\*[^*\n]+\*\*"#), .strong),
        (regex(#"(?<![*\w])\*[^*\s][^*\n]*\*(?!\*)"#), .emphasis),
        (regex(#"!?\[[^\]\n]*\]\([^)\n]*\)"#), .link),
        (regex(#"`[^`\n]+`"#), .code),
    ]

    public static func spans(in text: String) -> [Span] {
        let source = text as NSString
        var spans: [Span] = []
        var openFence: String?
        var location = 0
        while location < source.length {
            var end = 0, contentsEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let line = NSRange(location: location, length: contentsEnd - location)
            location = end
            let mark = fence.firstMatch(in: text, range: line).map { source.substring(with: $0.range(at: 1)) }
            if let open = openFence {
                spans.append(Span(range: line, kind: .code))
                if let mark, mark.first == open.first, mark.count >= open.count { openFence = nil }
                continue
            }
            if let mark {
                openFence = mark
                spans.append(Span(range: line, kind: .code))
                continue
            }
            if heading.firstMatch(in: text, range: line) != nil {
                spans.append(Span(range: line, kind: .heading))
                continue
            }
            if quote.firstMatch(in: text, range: line) != nil { spans.append(Span(range: line, kind: .quote)) }
            if let match = list.firstMatch(in: text, range: line) { spans.append(Span(range: match.range, kind: .marker)) }
            for (pattern, kind) in inline {
                for match in pattern.matches(in: text, range: line) { spans.append(Span(range: match.range, kind: kind)) }
            }
        }
        return spans
    }
}
