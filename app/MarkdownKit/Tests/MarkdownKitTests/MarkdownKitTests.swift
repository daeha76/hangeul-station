import Foundation
import Testing
@testable import MarkdownKit

struct TextFileTests {
    static let cp949 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.dosKorean.rawValue)))

    @Test func 고치지_않으면_바이트가_그대로() throws {
        let text = "# 제목\n\n똠방각하 글\n"
        let crlf = text.replacingOccurrences(of: "\n", with: "\r\n")
        let samples: [Data] = [
            Data(text.utf8), Data(crlf.utf8), Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8),
            Data([0xFF, 0xFE]) + text.data(using: .utf16LittleEndian)!, Data([0xFE, 0xFF]) + crlf.data(using: .utf16BigEndian)!,
            text.data(using: Self.cp949)!, crlf.data(using: Self.cp949)!, Data(), Data("끝줄 없음".utf8),
            Data("섞인\r\n줄\n바꿈\r".utf8),
        ]
        for data in samples {
            let file = try TextFile(data: data)
            #expect(file.encoded(file.text).data == data)
        }
        #expect(try TextFile(data: samples[5]).encoding == .cp949)
        #expect(try TextFile(data: samples[1]).text == text)
    }

    @Test func 새로_친_줄도_파일의_줄바꿈을_따름() throws {
        let file = try TextFile(data: Data("가\r\n나".utf8))
        #expect(file.encoded("가\n나\n다").data == Data("가\r\n나\r\n다".utf8))
    }

    @Test func CP949에_없는_글자는_UTF8로() throws {
        let file = try TextFile(data: "한글".data(using: Self.cp949)!)
        let result = file.encoded("한글 🙂")
        #expect(result.encoding == .utf8)
        #expect(result.data == Data("한글 🙂".utf8))
    }

    @Test func 글이_아닌_파일은_거절() {
        #expect(throws: TextFileError.unreadable) { try TextFile(data: Data([0x50, 0x4B, 3, 4, 0, 0])) }
        #expect(throws: TextFileError.unreadable) { try TextFile(data: Data([0xFF, 0x20, 0x81])) }
    }
}

struct MarkdownHTMLTests {
    @Test func 기본_문법() {
        let html = MarkdownHTML.render("# 제목 *가*\n\n**굵게** ~~지움~~ `a<b`\n둘째  \n셋째\n\n> 인용\n\n---\n\n```swift\nlet a = 1 < 2\n```\n")
        #expect(html.contains("<h1 id=\"제목-가\">제목 <em>가</em></h1>"))
        #expect(html.contains("<strong>굵게</strong> <del>지움</del> <code>a&lt;b</code>\n둘째<br>\n셋째"))
        #expect(html.contains("<blockquote><p>인용</p>\n</blockquote>"))
        #expect(html.contains("<hr>"))
        #expect(html.contains("<pre><code>let a = 1 &lt; 2\n</code></pre>"))
    }

    @Test func 목록과_할_일() {
        let html = MarkdownHTML.render("- [ ] 할 일\n- [x] 끝\n  - 안쪽\n\n글\n\n3. 셋\n4. 넷\n")
        #expect(html.contains("<li><p><input type=\"checkbox\" disabled> 할 일</p>"))
        #expect(html.contains("disabled checked> 끝</p>\n<ul><li><p>안쪽</p>\n</li>\n</ul>\n</li>\n</ul>"))
        #expect(html.contains("<ol start=\"3\"><li><p>셋</p>\n</li>\n<li><p>넷</p>"))
    }

    @Test func 표는_빈_칸을_채움() {
        let html = MarkdownHTML.render("| 가 | 나 | 다 |\n|:-:|--:|---|\n|  | 2 |  |\n| 1 |  |  |\n")
        #expect(html.contains("<tr><th class=\"center\">가</th><th class=\"right\">나</th><th>다</th></tr>"))
        #expect(html.contains("<tr><td class=\"center\"></td><td class=\"right\">2</td><td></td></tr>"))
        #expect(html.contains("<tr><td class=\"center\">1</td><td class=\"right\"></td><td></td></tr>"))
    }

    @Test func HTML과_위험한_링크는_실행되지_않음() {
        let html = MarkdownHTML.render("<script>alert(1)</script>\n\n글 <img src=x onerror=a> [나쁨](javascript:alert(1)) [파일](file:///etc/passwd) [좋음](https://a.com/?a=1&b=2) [위로](#제목)\n\n가<br>나")
        #expect(!html.contains("<script"))
        #expect(!html.contains("<img"))
        #expect(!html.contains("javascript:"))
        #expect(!html.contains("file:"))
        #expect(html.contains("<a href=\"https://a.com/?a=1&amp;b=2\">좋음</a>"))
        #expect(html.contains("<a href=\"#제목\">위로</a>"))
        #expect(html.contains("가<br>나"))
    }

    @Test func 그림() {
        let source = "![설명](a/b.png) ![](없음.png)"
        let html = MarkdownHTML.render(source) { $0 == "a/b.png" ? "data:image/png;base64,AA==" : nil }
        #expect(html.contains("<img src=\"data:image/png;base64,AA==\" alt=\"설명\">"))
        #expect(html.contains("<span class=\"picture\">그림: 없음.png</span>"))
    }

    @Test func 머리말과_같은_제목() {
        let html = MarkdownHTML.render("---\ntitle: 가\n---\n# 나\n# 나\n")
        #expect(html.contains("<pre><code>title: 가\n</code></pre>"))
        #expect(html.contains("id=\"나\"") && html.contains("id=\"나-1\""))
    }

    @Test func 너무_큰_글은_원문() {
        #expect(MarkdownHTML.render(String(repeating: "# 가\n", count: 500_000)).hasPrefix("<pre># 가"))
    }
}

struct MarkdownEditingTests {
    private func press(_ text: String) -> String? {
        let source = text as NSString
        return MarkdownEditing.newline(in: source, selection: NSRange(location: source.length, length: 0))
            .map { source.replacingCharacters(in: $0.range, with: $0.replacement) }
    }

    @Test func 엔터로_목록_잇기() {
        #expect(press("- 가") == "- 가\n- ")
        #expect(press("  9. 가") == "  9. 가\n  10. ")
        #expect(press("- [x] 끝") == "- [x] 끝\n- [ ] ")
        #expect(press("> 인용") == "> 인용\n> ")
        #expect(press("앞\n- ") == "앞\n")
        #expect(press("평범") == nil)
        #expect(press("**굵게**") == nil)
    }

    @Test func 굵게_켜고_끄기() {
        let on = MarkdownEditing.toggleWrap("**", in: "가 나", selection: NSRange(location: 2, length: 1))
        #expect(on.replacement == "**나**" && on.selection == NSRange(location: 4, length: 1))
        let off = MarkdownEditing.toggleWrap("**", in: "가 **나**", selection: NSRange(location: 4, length: 1))
        #expect(off.range == NSRange(location: 2, length: 5) && off.replacement == "나")
        let italicInBold = MarkdownEditing.toggleWrap("*", in: "**나**", selection: NSRange(location: 2, length: 1))
        #expect(italicInBold.replacement == "*나*")
        let italicOff = MarkdownEditing.toggleWrap("*", in: "***나***", selection: NSRange(location: 3, length: 1))
        #expect(italicOff.replacement == "나")
    }

    @Test func 줄머리_켜고_끄기() {
        let on = MarkdownEditing.toggleLinePrefix("- ", in: "가\n\n나", selection: NSRange(location: 0, length: 4))
        #expect(on.replacement == "- 가\n\n- 나")
        let off = MarkdownEditing.toggleLinePrefix("- ", in: "- 가\n- 나", selection: NSRange(location: 0, length: 7))
        #expect(off.replacement == "가\n나")
        let empty = MarkdownEditing.toggleLinePrefix("# ", in: "", selection: NSRange(location: 0, length: 0))
        #expect(empty.replacement == "# " && empty.selection.location == 2)
    }

    @Test func 편집_화면_색() {
        let spans = MarkdownSyntax.spans(in: "# 가\n```\n# 코드\n```\n- **나** `다`\n")
        #expect(spans.map(\.kind) == [.heading, .code, .code, .code, .marker, .strong, .code])
    }
}
