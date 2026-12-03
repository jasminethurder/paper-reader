import Foundation

/// 文件夹树里的一行（按显示顺序展开）
public struct FolderRow: Identifiable, Hashable, Sendable {
    public var folder: PaperCollection
    public var depth: Int
    public var hasChildren: Bool
    public var id: String { folder.id }
}

/// 文件夹（PaperCollection）组成的树。上级不存在或互相包含时，一律当作顶层，保证每个文件夹都看得到。
public extension LibraryIndex {
    /// 有效的上级文件夹
    func folderParent(_ id: String) -> String? {
        let byId = Dictionary(collections.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard let parent = byId[id]?.parentId, byId[parent] != nil else { return nil }
        // 沿上级往上走，如果绕回自己就是循环
        var seen: Set<String> = [id]
        var cur: String? = parent
        while let c = cur, byId[c] != nil {
            if !seen.insert(c).inserted { return nil }
            cur = byId[c]?.parentId
        }
        return parent
    }

    func folderChildren(of parent: String?) -> [PaperCollection] {
        collections.filter { folderParent($0.id) == parent }.sorted { ($0.order, $0.name) < ($1.order, $1.name) }
    }

    /// 按显示顺序展开整棵树；collapsed 里的文件夹不展开下级
    func folderTree(collapsed: Set<String> = []) -> [FolderRow] {
        var kids: [String?: [PaperCollection]] = [:]
        for c in collections { kids[folderParent(c.id), default: []].append(c) }
        var out: [FolderRow] = []
        func walk(_ parent: String?, _ depth: Int) {
            for c in (kids[parent] ?? []).sorted(by: { ($0.order, $0.name) < ($1.order, $1.name) }) {
                out.append(FolderRow(folder: c, depth: depth, hasChildren: kids[c.id] != nil))
                if !collapsed.contains(c.id) { walk(c.id, depth + 1) }
            }
        }
        walk(nil, 0)
        return out
    }

    /// 自己和所有上级
    func folderAncestors(_ id: String) -> [String] {
        var out: [String] = []
        var cur: String? = collections.contains { $0.id == id } ? id : nil
        while let c = cur { out.append(c); cur = folderParent(c) }
        return out
    }

    /// 自己和所有下级
    func folderScope(_ id: String) -> Set<String> {
        Set(collections.map(\.id).filter { folderAncestors($0).contains(id) })
    }

    /// “具身智能 / VLA”
    func folderPath(_ id: String) -> String {
        folderAncestors(id).reversed().compactMap { a in collections.first { $0.id == a }?.name }.joined(separator: " / ")
    }

    /// 不能移进自己或自己的下级
    func canMoveFolder(_ id: String, into parent: String?) -> Bool {
        guard let parent else { return true }
        return collections.contains { $0.id == parent } && !folderScope(id).contains(parent)
    }

    /// 移到 parent 下面；before 是排在哪个同级文件夹前面（nil = 最后）
    mutating func moveFolder(_ id: String, into parent: String?, before: String? = nil) {
        guard canMoveFolder(id, into: parent), before != id, let i = collections.firstIndex(where: { $0.id == id }) else { return }
        var siblings = folderChildren(of: parent).map(\.id).filter { $0 != id }
        siblings.insert(id, at: before.flatMap { siblings.firstIndex(of: $0) } ?? siblings.count)
        collections[i].parentId = parent
        for (k, s) in siblings.enumerated() {
            if let j = collections.firstIndex(where: { $0.id == s }) { collections[j].order = k }
        }
    }

    /// 删除文件夹：下级文件夹移到它的上级，排在原来的位置。返回上级（里面的论文也应移过去）
    @discardableResult
    mutating func removeFolder(_ id: String) -> String? {
        let parent = folderParent(id)
        for child in folderChildren(of: id) { moveFolder(child.id, into: parent, before: id) }
        collections.removeAll { $0.id == id }
        return parent
    }
}

// MARK: - 列表分组

public enum PaperGrouping: String, CaseIterable, Identifiable, Sendable {
    case none, folder, venue, year, status, category
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .none: return "不分组"
        case .folder: return "文件夹"
        case .venue: return "会议 / 期刊"
        case .year: return "年份"
        case .status: return "阅读状态"
        case .category: return "arXiv 分类"
        }
    }
}

public struct PaperGroup: Identifiable, Sendable {
    public var id: String
    public var title: String
    public var icon: String
    public var colorHex: String?
    /// 按文件夹分组时对应的文件夹（未归类为 nil）
    public var folderId: String?
    public var papers: [Paper]
}

public extension PaperGrouping {
    /// 把（已排好序的）论文分组，组内保持原来的顺序。
    /// 每篇论文只出现一次：同时在几个文件夹里时，归到文件夹树中靠前的那个。
    /// scope：正在看某个文件夹时，只按它和它的下级分组。
    func groups(_ papers: [Paper], index: LibraryIndex, scope: String? = nil) -> [PaperGroup] {
        func collect(_ key: (Paper) -> String) -> [String: [Paper]] { Dictionary(grouping: papers, by: key) }
        switch self {
        case .none:
            return papers.isEmpty ? [] : [PaperGroup(id: "all", title: "", icon: "", papers: papers)]
        case .folder:
            let allowed = scope.map { index.folderScope($0) }
            let tree = index.folderTree().map(\.folder).filter { allowed?.contains($0.id) ?? true }
            let rank = Dictionary(tree.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
            let by = collect { p in p.collections.filter { rank[$0] != nil }.min { rank[$0]! < rank[$1]! } ?? "" }
            var out = tree.compactMap { c in
                by[c.id].map { PaperGroup(id: "folder:" + c.id, title: index.folderPath(c.id), icon: c.icon, colorHex: c.colorHex, folderId: c.id, papers: $0) }
            }
            if let rest = by[""] { out.append(PaperGroup(id: "unfiled", title: "未归类", icon: "tray", papers: rest)) }
            return out
        case .venue:
            // 论文多的在前，预印本放最后
            return collect { $0.venue?.short ?? "" }
                .sorted { ($0.key.isEmpty ? 1 : 0, -$0.value.count, $0.key) < ($1.key.isEmpty ? 1 : 0, -$1.value.count, $1.key) }
                .map { PaperGroup(id: "venue:" + $0.key, title: $0.key.isEmpty ? "预印本 / 未知" : $0.key, icon: $0.key.isEmpty ? "doc" : "seal", papers: $0.value) }
        case .year:
            return collect { $0.year.map(String.init) ?? "" }.sorted { $0.key > $1.key }
                .map { PaperGroup(id: "year:" + $0.key, title: $0.key.isEmpty ? "年份未知" : $0.key, icon: "calendar", papers: $0.value) }
        case .status:
            let by = Dictionary(grouping: papers, by: \.status)
            return ReadingStatus.allCases.compactMap { s in
                by[s].map { PaperGroup(id: "status:" + s.rawValue, title: s.label, icon: s.symbol, papers: $0) }
            }
        case .category:
            return collect { $0.primaryCategory ?? "" }
                .sorted { ($0.key.isEmpty ? 1 : 0, -$0.value.count, $0.key) < ($1.key.isEmpty ? 1 : 0, -$1.value.count, $1.key) }
                .map { PaperGroup(id: "cat:" + $0.key, title: $0.key.isEmpty ? "其他（网页、本地文件）" : $0.key, icon: "tag", papers: $0.value) }
        }
    }
}
