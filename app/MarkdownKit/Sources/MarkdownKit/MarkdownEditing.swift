// 글을 쓸 때 돕는 순수 계산: Enter로 목록 잇기, 굵게·기울임 켜고 끄기, 줄머리 붙이기. 화면은 결과만 반영한다.
import Foundation

public struct TextEdit: Equatable, Sendable {
    /// 바꿀 범위(UTF-16)
    public let range: NSRange
    public let replacement: String
    /// 바꾼 뒤 고를 범위
    public let selection: NSRange
}

public enum MarkdownEditing {
    private static let marker = try! NSRegularExpression(
        pattern: #"^([ \t]*)(?:([-*+])|(\d{1,9})([.)]))[ \t]+(\[[ xX]\][ \t]+)?"#)
    private static let quote = try! NSRegularExpression(pattern: #"^[ \t]*(?:>[ \t]?)+"#)

    /// Enter: 목록·인용 줄이면 다음 줄에도 표시를 잇고, 표시만 있는 빈 줄이면 표시를 지운다. nil이면 평범한 줄바꿈
    public static func newline(in text: NSString, selection: NSRange) -> TextEdit? {
        guard selection.length == 0 else { return nil }
        var start = 0, contentsEnd = 0
        text.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: selection)
        let line = text.substring(with: NSRange(location: start, length: contentsEnd - start)) as NSString
        let whole = NSRange(location: 0, length: line.length)

        let prefix: String, length: Int
        if let match = marker.firstMatch(in: line as String, range: whole) {
            func part(_ index: Int) -> String? {
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : line.substring(with: range)
            }
            let head = part(2) ?? "\((Int(part(3) ?? "") ?? 0) + 1)\(part(4) ?? ".")"
            prefix = (part(1) ?? "") + head + " " + (part(5) == nil ? "" : "[ ] ")
            length = match.range.length
        } else if let match = quote.firstMatch(in: line as String, range: whole) {
            prefix = line.substring(with: match.range)
            length = match.range.length
        } else {
            return nil
        }
        guard selection.location >= start + length else { return nil }
        if line.substring(from: length).allSatisfy(\.isWhitespace) {
            return TextEdit(range: NSRange(location: start, length: contentsEnd - start), replacement: "",
                            selection: NSRange(location: start, length: 0))
        }
        let inserted = "\n" + prefix
        return TextEdit(range: selection, replacement: inserted,
                        selection: NSRange(location: selection.location + (inserted as NSString).length, length: 0))
    }

    /// 고른 글을 mark(**, *, `)로 감싸거나, 이미 감싸져 있으면 벗긴다
    public static func toggleWrap(_ mark: String, in text: NSString, selection: NSRange) -> TextEdit {
        let size = (mark as NSString).length
        let selected = text.substring(with: selection)
        let before = NSRange(location: selection.location - size, length: size)
        let after = NSRange(location: NSMaxRange(selection), length: size)
        if before.location >= 0, NSMaxRange(after) <= text.length,
           text.substring(with: before) == mark, text.substring(with: after) == mark,
           !isPartOfLongerMark(mark, in: text, before: before, after: after) {
            return TextEdit(range: NSRange(location: before.location, length: selection.length + size * 2),
                            replacement: selected,
                            selection: NSRange(location: before.location, length: selection.length))
        }
        return TextEdit(range: selection, replacement: mark + selected + mark,
                        selection: NSRange(location: selection.location + size, length: selection.length))
    }

    /// *기울임*을 끄려는데 실제로는 **굵게**의 안쪽 별표인 경우. ***둘 다***면 벗겨도 된다
    private static func isPartOfLongerMark(_ mark: String, in text: NSString, before: NSRange, after: NSRange) -> Bool {
        guard mark == "*" else { return false }
        var left = 0, right = 0
        while before.location - left >= 0, text.character(at: before.location - left) == 42 { left += 1 }
        while after.location + right < text.length, text.character(at: after.location + right) == 42 { right += 1 }
        return min(left, right) == 2
    }

    /// 고른 줄마다 줄머리(#, -, 1., - [ ], >)를 붙이거나, 모두 붙어 있으면 뗀다
    public static func toggleLinePrefix(_ prefix: String, in text: NSString, selection: NSRange) -> TextEdit {
        var start = 0, contentsEnd = 0
        text.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: selection)
        let range = NSRange(location: start, length: contentsEnd - start)
        let lines = text.substring(with: range).components(separatedBy: "\n")
        let targets = lines.count == 1 ? lines : lines.filter { !$0.isEmpty }
        let remove = targets.allSatisfy { $0.hasPrefix(prefix) }
        let changed = lines.map { line -> String in
            if lines.count > 1, line.isEmpty { return line }
            return remove ? String(line.dropFirst(prefix.count)) : prefix + line
        }.joined(separator: "\n")
        let length = (changed as NSString).length
        let selected = selection.length == 0
            ? NSRange(location: max(start, selection.location + length - range.length), length: 0)
            : NSRange(location: start, length: length)
        return TextEdit(range: range, replacement: changed, selection: selected)
    }
}
