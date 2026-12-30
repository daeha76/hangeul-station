// 글 파일의 바이트 ↔ 문자열. 글자 방식(UTF-8, UTF-16, CP949), BOM, 줄바꿈을 기억했다가 저장할 때 그대로 되돌린다.
import Foundation

public enum TextFileError: LocalizedError, Equatable {
    case unreadable

    public var errorDescription: String? { "글자를 읽을 수 없는 파일이에요." }
    public var recoverySuggestion: String? { "글 파일이 아니거나, 지원하지 않는 글자 방식으로 저장된 파일이에요." }
}

public struct TextFile: Equatable, Sendable {
    public enum Encoding: String, Sendable {
        case utf8 = "UTF-8", utf8BOM = "UTF-8(BOM)", utf16LE = "UTF-16 LE", utf16BE = "UTF-16 BE", cp949 = "CP949"
    }

    /// 편집용 글. 파일 전체가 CRLF면 LF로 바꿔 두고 저장할 때 되돌린다
    public let text: String
    public let encoding: Encoding
    public let usesCRLF: Bool

    public init(text: String, encoding: Encoding = .utf8, usesCRLF: Bool = false) {
        self.text = text
        self.encoding = encoding
        self.usesCRLF = usesCRLF
    }

    public init(data: Data) throws {
        let (raw, encoding) = try Self.decode(data)
        // 줄바꿈이 섞여 있으면 손대지 않는다(고치지 않은 줄까지 바뀌지 않게)
        let crlf = raw.utf8Count(of: "\r\n")
        let uniform = crlf > 0 && crlf == raw.utf8.count(where: { $0 == 10 }) && crlf == raw.utf8.count(where: { $0 == 13 })
        self.init(text: uniform ? raw.replacingOccurrences(of: "\r\n", with: "\n") : raw, encoding: encoding, usesCRLF: uniform)
    }

    /// 같은 방식으로 다시 쓴다. CP949로 쓸 수 없는 글자(이모지 등)가 있으면 글자를 잃는 대신 UTF-8로 쓴다.
    public func encoded(_ newText: String) -> (data: Data, encoding: Encoding) {
        let out = usesCRLF
            ? newText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
            : newText
        switch encoding {
        case .utf8: return (Data(out.utf8), .utf8)
        case .utf8BOM: return (Data([0xEF, 0xBB, 0xBF]) + Data(out.utf8), .utf8BOM)
        case .utf16LE: return (Data([0xFF, 0xFE]) + (out.data(using: .utf16LittleEndian) ?? Data()), .utf16LE)
        case .utf16BE: return (Data([0xFE, 0xFF]) + (out.data(using: .utf16BigEndian) ?? Data()), .utf16BE)
        case .cp949:
            if let data = out.data(using: Self.cp949) { return (data, .cp949) }
            return (Data(out.utf8), .utf8)
        }
    }

    private static let cp949 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.dosKorean.rawValue)))

    private static func decode(_ data: Data) throws -> (String, Encoding) {
        func read(_ skip: Int, _ encoding: String.Encoding) throws -> String {
            guard let text = String(data: data.dropFirst(skip), encoding: encoding) else { throw TextFileError.unreadable }
            return text
        }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return (try read(3, .utf8), .utf8BOM) }
        if data.starts(with: [0xFF, 0xFE]) { return (try read(2, .utf16LittleEndian), .utf16LE) }
        if data.starts(with: [0xFE, 0xFF]) { return (try read(2, .utf16BigEndian), .utf16BE) }
        guard !data.contains(0) else { throw TextFileError.unreadable } // 글이 아닌 파일
        if let text = String(data: data, encoding: .utf8) { return (text, .utf8) }
        return (try read(0, cp949), .cp949)
    }
}

private extension String {
    func utf8Count(of needle: String) -> Int { components(separatedBy: needle).count - 1 }
}
