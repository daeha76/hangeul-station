// 문서 묶음의 순서표. 비유: 서류철(폴더) 맨 앞에 끼워 둔 차례표.
// 서류(HWP 파일)는 그대로 두고 차례표만 고친다. 차례표를 잃어버려도 서류는 온전하고 이름 순서로 보인다.
import Foundation

public struct BinderOrder: Codable, Equatable, Sendable {
    /// 묶음 폴더 안에 두는 순서 파일. 점으로 시작해 Finder에는 보이지 않는다.
    public static let fileName = ".hangeul-station-binder.json"

    public struct Entry: Codable, Equatable, Sendable {
        public var file: String
        /// 묶음에서 뺀 문서(파일은 폴더에 그대로 있다)
        public var excluded: Bool
        /// 바꾼 쪽 순서(1부터). nil이면 문서 그대로
        public var pages: [Int]?

        public init(file: String, excluded: Bool = false, pages: [Int]? = nil) {
            self.file = file
            self.excluded = excluded
            self.pages = pages
        }
    }

    public private(set) var version = 1
    /// 지금 폴더에 없는 파일의 항목도 남겨 둔다(iCloud가 늦게 내려오거나 잠깐 옮겼을 때 자리를 잃지 않게).
    public private(set) var documents: [Entry] = []

    public init() {}

    public init(data: Data) throws { self = try JSONDecoder().decode(Self.self, from: data) }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    // MARK: 문서

    /// 처음 보는 파일을 이름 순서(2 다음에 10)로 뒤에 붙인다.
    public mutating func adopt(files: [String]) {
        let known = Set(documents.map(\.file))
        documents += files.filter { !known.contains($0) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { Entry(file: $0) }
    }

    /// 폴더에 있는 파일만 순서대로
    public func entries(in files: Set<String>) -> [Entry] { documents.filter { files.contains($0.file) } }

    /// 고른 문서들을 `anchor` 앞으로(nil이면 맨 뒤로) 옮긴다. 고른 것끼리의 순서는 그대로다.
    public mutating func move(files: Set<String>, before anchor: String?) {
        // 고른 것 자신을 기준으로 삼으면 그 뒤의 고르지 않은 첫 문서가 기준이다
        var target: String?
        if let anchor, let start = documents.firstIndex(where: { $0.file == anchor }) {
            target = documents[start...].first { !files.contains($0.file) }?.file
        }
        let moving = documents.filter { files.contains($0.file) }
        documents.removeAll { files.contains($0.file) }
        let index = target.flatMap { t in documents.firstIndex { $0.file == t } } ?? documents.endIndex
        documents.insert(contentsOf: moving, at: index)
    }

    public mutating func setExcluded(_ excluded: Bool, file: String) {
        guard let i = documents.firstIndex(where: { $0.file == file }) else { return }
        documents[i].excluded = excluded
    }

    // MARK: 쪽

    /// 보여 줄 쪽 번호 순서. 저장된 순서가 지금 쪽 수와 맞지 않으면 문서 그대로.
    public func pageOrder(file: String, count: Int) -> [Int] {
        guard count > 0 else { return [] }
        let natural = Array(1...count)
        guard let pages = documents.first(where: { $0.file == file })?.pages, pages.sorted() == natural else { return natural }
        return pages
    }

    /// 문서를 고쳐 쪽 수가 바뀌면 옛 순서는 다른 쪽을 가리키게 된다 → 버리고 true를 돌려준다.
    public mutating func dropStalePages(file: String, count: Int) -> Bool {
        guard let i = documents.firstIndex(where: { $0.file == file }), let pages = documents[i].pages,
              pages.count != count || pages.sorted() != Array(1...max(count, 1)) else { return false }
        documents[i].pages = nil
        return true
    }

    /// `positions`(보이는 순서의 자리, 0부터)의 쪽들을 `target` 자리 앞으로 옮긴다.
    public mutating func movePages(file: String, count: Int, from positions: IndexSet, to target: Int) {
        guard let i = documents.firstIndex(where: { $0.file == file }) else { return }
        let order = pageOrder(file: file, count: count)
        let valid = positions.filteredIndexSet { order.indices.contains($0) }
        let target = min(max(target, 0), order.count)
        let moving = valid.map { order[$0] }
        var rest = order.indices.filter { !valid.contains($0) }.map { order[$0] }
        rest.insert(contentsOf: moving, at: target - valid.count(in: 0..<target))
        documents[i].pages = rest == rest.sorted() ? nil : rest
    }

    public mutating func resetPages(file: String) {
        guard let i = documents.firstIndex(where: { $0.file == file }) else { return }
        documents[i].pages = nil
    }
}
