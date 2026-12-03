import Foundation

/// 星图的力学布局：点之间相斥，有联系的相吸，同一组的靠拢。结果只取决于输入，同一个文献库每次打开都一样
public struct StarLayout: Sendable {
    public private(set) var positions: [SIMD2<Double>]
    private var velocity: [SIMD2<Double>]
    private let radii: [Double]
    private let links: [(a: Int, b: Int, length: Double, pull: Double)]
    private let group: [Int]
    private let groups: Int
    /// 还剩多少“热量”：1 = 刚开始，0 = 停下
    public private(set) var heat = 1.0

    /// clusters：每个点属于哪一组（文件夹、年份……），nil 表示不分组
    public init(_ g: PaperGraph, clusters: [String?], radii: [Double]) {
        self.radii = radii
        var ids: [String: Int] = [:]
        var group: [Int] = []
        for c in clusters {
            guard let c else { group.append(-1); continue }
            if ids[c] == nil { ids[c] = ids.count }
            group.append(ids[c]!)
        }
        let groups = ids.count
        self.group = group
        self.groups = groups
        links = g.edges.map { e in
            switch e.kind {
            case .cites: return (e.from, e.to, 74, 0.085)
            case .coauthor: return (e.from, e.to, 88, 0.05 * e.weight)
            case .similar: return (e.from, e.to, 104, 0.07 * e.weight)
            }
        }
        // 起点：各组先按编号散开在一圈上，组内按黄金角螺旋排
        var inGroup: [Int: Int] = [:]
        let spread = 46 * Double(max(1, g.nodes.count)).squareRoot()
        positions = g.nodes.indices.map { i in
            let k = inGroup[group[i], default: 0]
            inGroup[group[i]] = k + 1
            let around = groups > 1 && group[i] >= 0 ? Double(group[i]) / Double(groups) * 2 * .pi : 0
            let home = groups > 1 && group[i] >= 0 ? SIMD2(cos(around), sin(around)) * spread * 0.62 : .zero
            let a = Double(k) * 2.399963 + around, r = 24 * (Double(k) + 0.6).squareRoot()
            return home + SIMD2(cos(a), sin(a)) * r
        }
        velocity = Array(repeating: .zero, count: g.nodes.count)
    }

    public mutating func reheat(_ h: Double = 0.35) { heat = max(heat, h) }

    /// 把某个点固定在鼠标下面
    public mutating func place(_ i: Int, at p: SIMD2<Double>) {
        positions[i] = p
        velocity[i] = .zero
    }

    /// 走一步。held：正被拖着的点；cooling：每步剩下多少热量，越小停得越快
    public mutating func step(held: Int? = nil, cooling: Double = 0.988) {
        let n = positions.count
        guard n > 1, heat > 0.004 else { heat = 0; return }
        var force = [SIMD2<Double>](repeating: .zero, count: n)
        for i in 0..<n {
            let p = positions[i]
            for j in (i + 1)..<n {
                var d = p - positions[j]
                var q = d.x * d.x + d.y * d.y
                if q < 0.01 { d = SIMD2(0.1 * Double(i % 7 + 1), 0.1 * Double(j % 5 + 1)); q = d.x * d.x + d.y * d.y }
                guard q < 360_000 else { continue }
                // 不同组的推得更远，星座之间才留得出空白
                var f = (group[i] == group[j] ? 1500 : 2600) / (q + 60)
                let touch = radii[i] + radii[j] + 16
                if q < touch * touch { f += (touch - q.squareRoot()) * 0.5 / max(1, q.squareRoot()) * 10 }
                let v = d * (f / q.squareRoot())
                force[i] += v
                force[j] -= v
            }
        }
        for l in links {
            let d = positions[l.b] - positions[l.a], r = max(0.1, (d.x * d.x + d.y * d.y).squareRoot())
            let v = d * ((r - l.length) / r * l.pull)
            force[l.a] += v
            force[l.b] -= v
        }
        if groups > 1 {
            var center = [SIMD2<Double>](repeating: .zero, count: groups), count = [Double](repeating: 0, count: groups)
            for i in 0..<n where group[i] >= 0 { center[group[i]] += positions[i]; count[group[i]] += 1 }
            for i in 0..<n where group[i] >= 0 { force[i] += (center[group[i]] / count[group[i]] - positions[i]) * 0.030 }
        }
        for i in 0..<n {
            force[i] -= positions[i] * 0.011
            if i == held { continue }
            velocity[i] = (velocity[i] + force[i] * heat) * 0.62
            let s = (velocity[i].x * velocity[i].x + velocity[i].y * velocity[i].y).squareRoot()
            if s > 28 { velocity[i] *= 28 / s }
            positions[i] += velocity[i]
        }
        heat *= cooling
    }

    /// 一直算到停下，再把重心移到原点
    public mutating func settle(_ steps: Int = 420) {
        for _ in 0..<steps where heat > 0 { step() }
        let c = positions.reduce(.zero, +) / Double(max(1, positions.count))
        for i in positions.indices { positions[i] -= c }
        heat = 0
    }

    /// 离原点最远的点有多远
    public var extent: Double { zip(positions, radii).map { ($0.x * $0.x + $0.y * $0.y).squareRoot() + $1 }.max() ?? 1 }
}

/// 星座名（文件夹名）放在哪里：挨着自己的星，不压住星、星的名字和别的星座名。全部按屏幕上的大小算
public enum StarTitles {
    public struct Star: Sendable {
        public var at: CGPoint
        public var radius: Double
        /// 这颗星自己的名字有多大
        public var label: CGSize
        /// 越大越先挑放名字的地方
        public var rank: Double
        public var group: Int?
        public init(at: CGPoint, radius: Double, label: CGSize, rank: Double = 0, group: Int?) {
            self.at = at
            self.radius = radius
            self.label = label
            self.rank = rank
            self.group = group
        }
        fileprivate func touches(_ r: CGRect, _ margin: Double) -> Bool { gap(r) < radius + margin }
        fileprivate func gap(_ r: CGRect) -> Double { hypot(at.x - min(max(at.x, r.minX), r.maxX), at.y - min(max(at.y, r.minY), r.maxY)) }
    }

    /// 每颗星的名字大概会写在哪里：依次试下、右、左、上，都不行就不写
    static func labels(_ stars: [Star], in bounds: CGRect) -> [CGRect] {
        var placed: [CGRect] = []
        for i in stars.indices.sorted(by: { (stars[$0].rank, -$0) > (stars[$1].rank, -$1) }) where stars[i].label.width > 0 && placed.count < 70 {
            let s = stars[i], m = s.label, r = s.radius
            let spots = [CGPoint(x: s.at.x - m.width / 2, y: s.at.y + r + 4), CGPoint(x: s.at.x + r + 6, y: s.at.y - m.height / 2),
                         CGPoint(x: s.at.x - r - 6 - m.width, y: s.at.y - m.height / 2), CGPoint(x: s.at.x - m.width / 2, y: s.at.y - r - 4 - m.height)].map { CGRect(origin: $0, size: m) }
            func free(_ b: CGRect) -> Bool {
                !placed.contains { $0.insetBy(dx: -3, dy: -1).intersects(b) } && !stars.indices.contains { $0 != i && stars[$0].touches(b, 2) }
            }
            if let b = spots.first(where: { $0.minX > bounds.minX && $0.maxX < bounds.maxX && free($0) }) ?? spots.first(where: free) { placed.append(b) }
        }
        return placed
    }

    /// sizes：每一组的名字有多大。返回每一组名字的中心，没有星的组为 nil
    public static func places(_ stars: [Star], sizes: [CGSize], in bounds: CGRect, avoid: [CGRect] = []) -> [CGPoint?] {
        var out = [CGPoint?](repeating: nil, count: sizes.count), taken: [CGRect] = []
        let members = Dictionary(grouping: stars.indices.filter { stars[$0].group.map(sizes.indices.contains) ?? false }) { stars[$0].group! }
        let labels = labels(stars, in: bounds)
        // 星多的先挑地方
        for (g, m) in members.sorted(by: { ($0.value.count, -$0.key) > ($1.value.count, -$1.key) }) {
            let size = sizes[g], n = Double(m.count)
            let middle = CGPoint(x: m.reduce(0) { $0 + stars[$1].at.x } / n, y: m.reduce(0) { $0 + stars[$1].at.y } / n)
            var best: (at: CGPoint, cost: Double)?
            for i in stride(from: 0, to: m.count, by: max(1, m.count / 24)) {
                let s = stars[m[i]]
                for a in 0..<16 {
                    let t = Double(a) / 8 * .pi
                    for gap in [8.0, 18, 30, 44, 60] {
                        let at = CGPoint(x: s.at.x + cos(t) * (s.radius + gap + size.width / 2), y: s.at.y + sin(t) * (s.radius + gap + size.height / 2))
                        let box = CGRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height)
                        var cost = hypot(at.x - middle.x, at.y - middle.y) / 60 + gap / 50 + (at.y > middle.y ? 0.4 : 0)
                        if !bounds.contains(box) { cost += 60 }
                        for r in avoid where r.intersects(box) { cost += 60 }
                        for r in taken where r.insetBy(dx: -8, dy: -6).intersects(box) { cost += 40 }
                        for r in labels where r.insetBy(dx: -3, dy: -2).intersects(box) { cost += 12 }
                        var own = Double.infinity, other = Double.infinity
                        for q in stars {
                            if cost > best?.cost ?? .infinity { break }
                            let d = q.gap(box)
                            if d < q.radius + 4 { cost += 20 }
                            if q.group == g { own = min(own, d) } else { other = min(other, d) }
                        }
                        // 离别人的星更近，会被当成别人的名字
                        if other < own { cost += 3 + (own - other) / 20 }
                        if cost < best?.cost ?? .infinity { best = (at, cost) }
                    }
                }
            }
            guard let b = best else { continue }
            out[g] = b.at
            taken.append(CGRect(x: b.at.x - size.width / 2, y: b.at.y - size.height / 2, width: size.width, height: size.height))
        }
        return out
    }
}
