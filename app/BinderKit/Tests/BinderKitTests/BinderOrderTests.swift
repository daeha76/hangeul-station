import Foundation
import Testing
@testable import BinderKit

private func order(_ files: String...) -> BinderOrder {
    var o = BinderOrder()
    o.adopt(files: files)
    return o
}

@Test func 새_파일은_이름_순서로_뒤에_붙는다() {
    var o = order("10.hwp", "2.hwp")
    #expect(o.documents.map(\.file) == ["2.hwp", "10.hwp"])
    o.move(files: ["10.hwp"], before: "2.hwp")
    o.adopt(files: ["1.hwp", "2.hwp", "10.hwp"])
    #expect(o.documents.map(\.file) == ["10.hwp", "2.hwp", "1.hwp"])
}

@Test func 사라졌다_돌아온_파일은_제자리를_지킨다() {
    let o = order("a", "b", "c")
    #expect(o.entries(in: ["a", "c"]).map(\.file) == ["a", "c"])
    #expect(o.entries(in: ["a", "b", "c"]).map(\.file) == ["a", "b", "c"])
}

@Test func 자모가_풀린_파일_이름도_같은_파일로_본다() {
    var o = order("신청서.hwp".precomposedStringWithCanonicalMapping)
    o.adopt(files: ["신청서.hwp".decomposedStringWithCanonicalMapping])
    #expect(o.documents.count == 1)
}

@Test(arguments: [
    (["c"], "a", "cabd"), (["a"], nil, "bcda"), (["a", "c"], "d", "bacd"),
    (["b"], "b", "abcd"), (["b", "c"], "c", "abcd"), (["a", "b", "c", "d"], "a", "abcd"),
] as [(Set<String>, String?, String)])
func 문서_옮기기(files: Set<String>, anchor: String?, expected: String) {
    var o = order("a", "b", "c", "d")
    o.move(files: files, before: anchor)
    #expect(o.documents.map(\.file).joined() == expected)
}

@Test func 쪽_옮기기와_되돌아오기() {
    var o = order("a")
    o.movePages(file: "a", count: 5, from: [4], to: 1)
    #expect(o.pageOrder(file: "a", count: 5) == [1, 5, 2, 3, 4])
    o.movePages(file: "a", count: 5, from: [0, 2], to: 5)
    #expect(o.pageOrder(file: "a", count: 5) == [5, 3, 4, 1, 2])
    o.resetPages(file: "a")
    #expect(o.pageOrder(file: "a", count: 5) == [1, 2, 3, 4, 5])
    o.movePages(file: "a", count: 3, from: [0], to: 1) // 제자리
    #expect(o.documents[0].pages == nil)
    o.movePages(file: "a", count: 3, from: [9], to: 99) // 없는 쪽
    #expect(o.documents[0].pages == nil)
}

@Test func 쪽_수가_바뀌면_옛_쪽_순서를_버린다() {
    var o = order("a")
    o.movePages(file: "a", count: 3, from: [2], to: 0)
    #expect(o.pageOrder(file: "a", count: 4) == [1, 2, 3, 4])
    #expect(o.dropStalePages(file: "a", count: 3) == false)
    #expect(o.dropStalePages(file: "a", count: 4) == true)
    #expect(o.documents[0].pages == nil)
}

@Test func 저장했다_읽으면_같다() throws {
    var o = order("a", "b")
    o.setExcluded(true, file: "b")
    o.movePages(file: "a", count: 2, from: [1], to: 0)
    #expect(try BinderOrder(data: o.encoded()) == o)
    #expect(throws: (any Error).self) { try BinderOrder(data: Data("{".utf8)) }
}

private extension BinderOrder {
    /// 앱이 하듯 순서를 계산해(PageMove) 적는다(setPages)
    mutating func movePages(file: String, count: Int, from positions: IndexSet, to target: Int) {
        setPages(file: file, PageMove(order: pageOrder(file: file, count: count), from: positions, to: target, continued: []).after)
    }
}
