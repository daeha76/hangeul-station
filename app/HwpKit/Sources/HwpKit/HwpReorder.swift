// 쪽 순서를 바꾼 문서 만들기. 용지·머리말·쪽 번호 설정까지 쪽과 함께 옮긴다(core/src/reorder.rs).
import CHwpCore
import Foundation

public struct HwpPageStart: Equatable, Sendable {
    /// 쪽이 시작하는 구역과 문단(0부터)
    public let section: Int
    public let para: Int
    public init(section: Int, para: Int) {
        self.section = section
        self.para = para
    }
}

/// 만들지 못한 사유. 원본 바이트는 어떤 경우에도 그대로다.
public enum ReorderFailure: Int32, Error, Sendable {
    case argument = 1      // 쪽 시작이나 순서가 문서와 맞지 않음
    case serialize = 2
    case reopen = 3
    case mismatch = 4
    case internalError = 5
    case joined = 6        // 떼려는 자리에서 글·표·필드가 이어짐
    case unsupported = 7   // 바탕쪽처럼 아직 옮길 수 없는 설정이 있음
}

public enum HwpReorder {
    /// `order`는 새 순서대로 늘어놓은 원래 쪽 번호(1부터). 원래 형식(HWP·HWPX)의 바이트를 돌려준다.
    public static func make(_ data: Data, starts: [HwpPageStart], order: [Int]) throws -> Data {
        let sections = starts.compactMap { UInt32(exactly: $0.section) }
        let paras = starts.compactMap { UInt32(exactly: $0.para) }
        let pages = order.compactMap { UInt32(exactly: $0 - 1) }
        guard !data.isEmpty, !order.isEmpty, [sections.count, paras.count, pages.count, order.count].allSatisfy({ $0 == starts.count })
        else { throw ReorderFailure.argument }
        var length = 0
        var code: Int32 = 0
        let made = data.withUnsafeBytes { raw in
            hwp_reorder_pages(raw.bindMemory(to: UInt8.self).baseAddress, raw.count, sections, paras, pages, pages.count, &length, &code)
        }
        guard let made else { throw ReorderFailure(rawValue: code) ?? .internalError }
        defer { hwp_bytes_free(made, length) }
        return Data(bytes: made, count: length)
    }
}
