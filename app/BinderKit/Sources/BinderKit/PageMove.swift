// 쪽 옮기기 계산. 비유: 스테이플러로 묶인 장(글이 이어진 쪽)을 떼어 낼지, 묶인 채로 옮길지 미리 보는 일.
import Foundation

public struct PageMove: Equatable, Sendable {
    /// 옮기기 전 순서(원래 쪽 번호)
    public let before: [Int]
    /// 고른 쪽만 옮긴 순서
    public let after: [Int]
    /// 이 옮기기로 앞쪽과 떨어지는 쪽. 예: 3이면 2쪽 끝에서 이어지던 글이 끊긴다.
    public let broken: [Int]
    /// 이어진 쪽을 떼지 않고 옮긴 순서. 그렇게는 옮길 수 없으면(문서 전체가 한 덩어리 등) nil
    public let together: [Int]?

    /// - Parameters:
    ///   - positions: 옮길 쪽들의 자리(0부터)
    ///   - target: 이 자리 앞으로(0부터, 지금 순서 기준)
    ///   - continued: 앞쪽에서 글이나 표가 이어지는 쪽 번호
    public init(order: [Int], from positions: IndexSet, to target: Int, continued: Set<Int>) {
        let target = min(max(target, 0), order.count)
        let positions = positions.filteredIndexSet { order.indices.contains($0) }
        before = order
        after = Self.moved(order, positions, target)
        broken = Self.links(order, continued).subtracting(Self.links(after, continued)).sorted()

        // 이미 떨어져 있는 쪽은 다시 붙이지 않는다. 지금 붙어 있는 것만 한 덩어리로 본다.
        var groups: [Range<Int>] = []
        for i in order.indices {
            if i > 0, Self.isLinked(order, i, continued) { groups[groups.count - 1] = groups[groups.count - 1].lowerBound..<(i + 1) }
            else { groups.append(i..<(i + 1)) }
        }
        var whole = IndexSet()
        for group in groups where positions.intersects(integersIn: group) { whole.insert(integersIn: group) }
        // 덩어리 한가운데에 놓으면 가까운 끝으로 비킨다
        var place = target
        if let group = groups.first(where: { $0.lowerBound < target && target < $0.upperBound }) {
            place = target - group.lowerBound < group.upperBound - target ? group.lowerBound : group.upperBound
        }
        let result = Self.moved(order, whole, place)
        together = result == order ? nil : result
    }

    private static func moved(_ order: [Int], _ positions: IndexSet, _ target: Int) -> [Int] {
        var rest = order.indices.filter { !positions.contains($0) }.map { order[$0] }
        rest.insert(contentsOf: positions.map { order[$0] }, at: target - positions.count(in: 0..<target))
        return rest
    }

    private static func isLinked(_ order: [Int], _ i: Int, _ continued: Set<Int>) -> Bool {
        continued.contains(order[i]) && order[i - 1] == order[i] - 1
    }

    private static func links(_ order: [Int], _ continued: Set<Int>) -> Set<Int> {
        Set(order.indices.dropFirst().filter { isLinked(order, $0, continued) }.map { order[$0] })
    }
}

/// 떨어진 이어진 쪽을 다시 붙인 순서. HWP 문단이나 표는 쪽 사이에서 끊을 수 없어, 문서로 저장할 때는 붙여야 한다.
public enum PageJoin {
    public static func joined(_ order: [Int], continued: Set<Int>) -> [Int] {
        var chains: [[Int]] = []
        for page in order.sorted() {
            if continued.contains(page), !chains.isEmpty { chains[chains.count - 1].append(page) } else { chains.append([page]) }
        }
        let place = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        func arranged(_ pick: ([Int]) -> Int?) -> [Int] {
            chains.sorted { (pick($0.compactMap { place[$0] }) ?? 0) < (pick($1.compactMap { place[$0] }) ?? 0) }.flatMap { $0 }
        }
        // 한 덩어리 가운데 앞에 놓인 쪽을 따라간다. 그러면 옮긴 것이 없던 일이 될 때는 뒤에 놓인 쪽을 따라간다.
        let front = arranged { $0.min() }
        return front == order.sorted() ? arranged { $0.max() } : front
    }
}
