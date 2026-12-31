import Foundation
import Testing
@testable import BinderKit

private func move(_ order: [Int], _ positions: [Int], to target: Int, _ continued: Set<Int>) -> PageMove {
    PageMove(order: order, from: IndexSet(positions), to: target, continued: continued)
}

@Test func 이어진_쪽이_없으면_묻지_않는다() {
    let m = move([1, 2, 3, 4], [3], to: 0, [])
    #expect(m.after == [4, 1, 2, 3] && m.broken.isEmpty)
}

@Test func 이어진_쪽만_옮기면_알리고_함께_옮길_순서를_준다() {
    let m = move([1, 2, 3, 4], [2], to: 0, [3]) // 2쪽 글이 3쪽으로 이어짐
    #expect(m.after == [3, 1, 2, 4] && m.broken == [3])
    #expect(m.together == [2, 3, 1, 4])
}

@Test func 앞쪽을_떼어_옮겨도_알린다() {
    let m = move([1, 2, 3, 4], [1], to: 4, [3])
    #expect(m.broken == [3] && m.together == [1, 4, 2, 3])
}

@Test func 이어진_쪽을_모두_고르면_묻지_않는다() {
    let m = move([1, 2, 3, 4], [1, 2], to: 0, [3])
    #expect(m.after == [2, 3, 1, 4] && m.broken.isEmpty)
}

@Test func 이어진_두_쪽_사이에_놓으면_가까운_끝으로_비킨다() {
    let m = move([1, 2, 3, 4, 5], [4], to: 2, [3])
    #expect(m.after == [1, 2, 5, 3, 4] && m.broken == [3])
    #expect(m.together == [1, 2, 3, 5, 4])
}

@Test func 문서_전체가_이어졌으면_함께_옮길_수_없다() {
    let m = move([1, 2, 3], [2], to: 0, [2, 3])
    #expect(m.broken == [3] && m.together == nil)
}

@Test func 이미_떨어진_쪽은_다시_묻지_않는다() {
    let m = move([3, 1, 2, 4], [0], to: 4, [3])
    #expect(m.after == [1, 2, 4, 3] && m.broken.isEmpty)
}

@Test func 제자리에_놓으면_그대로다() {
    let m = move([1, 2, 3], [1], to: 2, [2, 3])
    #expect(m.after == [1, 2, 3] && m.broken.isEmpty)
}
