import SwiftUI
import PaperCore

/// 星图上点的颜色表示什么
enum StarColor: String, CaseIterable, Identifiable {
    case folder, year, status
    var id: String { rawValue }
    var label: String { ["folder": "文件夹", "year": "年份", "status": "阅读状态"][rawValue]! }
}

/// 镜头：看到图上的哪里、放大多少。SwiftUI 的动画可以直接作用在它上面
struct StarCamera: Equatable {
    var zoom: CGFloat = 1
    /// 画面中心在图上的位置
    var center = CGPoint.zero

    func screen(_ p: CGPoint, _ v: CGSize) -> CGPoint { CGPoint(x: (p.x - center.x) * zoom + v.width / 2, y: (p.y - center.y) * zoom + v.height / 2) }
    func world(_ p: CGPoint, _ v: CGSize) -> CGPoint { CGPoint(x: (p.x - v.width / 2) / zoom + center.x, y: (p.y - v.height / 2) / zoom + center.y) }
    /// 缩小时点不跟着等比例变小，否则看不清
    var drawScale: CGFloat { min(1.6, max(0.72, pow(zoom, 0.45))) }
}

/// 星图的数据、布局和镜头
@Observable
@MainActor
final class StarMap {
    struct Star {
        var paper: Paper
        var short: String
        /// 名字大约有多宽，以字号为单位（找空位时先估算，有空位才真正排字）
        var units: Double
        var radius: Double
        var cluster: String?
        var clusterName: String
        var color: Color
    }

    private(set) var stars: [Star] = []
    private(set) var graph = PaperGraph()
    /// 平时画出来的连线（graph.edges 的下标）。太多时只画主要的，强调一颗星时画它的全部
    private(set) var principal: Set<Int> = []
    private(set) var ready = false
    private(set) var color = StarColor.folder
    var hover: Int? { didSet { if hover != oldValue { refocus() } } }
    private(set) var picked: Int? { didSet { if picked != oldValue { refocus() } } }
    private(set) var camera = StarCamera()
    /// 图例里关掉的联系
    var hidden: Set<PaperGraph.Kind> = [] { didSet { if hidden != oldValue { refocus() } } }
    /// 画面在动：入场、重排、拖动、明暗变化
    private(set) var moving = false
    /// 不动时要重画一次
    private(set) var tick = 0

    @ObservationIgnored private(set) var layout = StarLayout(PaperGraph(), clusters: [], radii: [])
    @ObservationIgnored private var start: [SIMD2<Double>?] = []
    /// 星座名离这组星的中心有多远（图上的距离）。重排时从原来的地方移过去
    @ObservationIgnored private(set) var titles: [String: (name: String, from: CGSize, to: CGSize)] = [:]
    @ObservationIgnored private var began = Date.distantPast
    @ObservationIgnored private var length = 0.0
    @ObservationIgnored private var entrance = false
    @ObservationIgnored private(set) var extent = 200.0
    @ObservationIgnored var viewport = CGSize(width: 800, height: 600)
    @ObservationIgnored private var held: Int?
    @ObservationIgnored private var fitted = false
    /// 上一次“显示全部”时的镜头。还停在那里就说明没有自己移动过
    @ObservationIgnored private var whole: StarCamera?
    @ObservationIgnored private var work: Task<Void, Never>?
    /// 选中之前的镜头，和为了露出选中的星而移到的镜头
    @ObservationIgnored private var before: StarCamera?
    @ObservationIgnored private var moved: StarCamera?

    /// 和焦点有联系的星（包括它自己）
    @ObservationIgnored private(set) var near: Set<Int> = []
    /// 此刻的明暗：每颗星有多亮、是不是焦点，每条线有没有被强调，整体退后多少。都在 0 和 1 之间慢慢变
    @ObservationIgnored private(set) var lit: [Double] = []
    @ObservationIgnored private(set) var warm: [Double] = []
    @ObservationIgnored private(set) var bright: [Double] = []
    @ObservationIgnored private(set) var hush = 0.0
    @ObservationIgnored private var last = Date.distantPast

    var focus: Int? { hover ?? picked }

    private func refocus() {
        near = []
        if let f = focus {
            near = [f]
            for e in graph.edges where !hidden.contains(e.kind) {
                if e.from == f { near.insert(e.to) } else if e.to == f { near.insert(e.from) }
            }
        }
        wake()
    }

    /// 数据变了：在后台排好位置，再动过去
    /// color 为空时自动选：分了文件夹就按文件夹，否则按年份
    func load(_ papers: [Paper], references: [String: Set<String>], model: AppModel, color picked: StarColor?) {
        let order = Dictionary(model.index.folderTree().enumerated().map { ($1.folder.id, $0) }, uniquingKeysWith: { a, _ in a })
        func folder(_ p: Paper) -> String? { p.collections.filter { order[$0] != nil }.min { order[$0]! < order[$1]! } }
        let years = papers.compactMap(\.year), lo = years.min() ?? 0, hi = years.max() ?? 1
        let color = picked ?? (Set(papers.compactMap(folder)).count > 1 ? .folder : .year)
        self.color = color
        let folders = Dictionary(model.index.collections.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let previous = Dictionary(zip(stars.map(\.paper.id), layout.positions), uniquingKeysWith: { a, _ in a })
        // 篇数多了点画小一些，免得挤成一团
        let dense = min(1, (150 / Double(max(1, papers.count))).squareRoot())
        work?.cancel()
        work = Task {
            let (g, main) = await Task.detached(priority: .userInitiated) { () -> (PaperGraph, Set<Int>) in
                let g = PaperGraph(papers, references: references)
                return (g, g.principal(900))
            }.value
            guard !Task.isCancelled else { return }
            let made = papers.enumerated().map { i, p -> Star in
                let f = folder(p), c: Color
                switch color {
                case .folder: c = f.flatMap { folders[$0]?.colorHex }.map { Color(hex: $0) } ?? Color(light: "#6F7F95", dark: "#9AA9C2")
                case .year:
                    let t = p.year.map { hi > lo ? Double($0 - lo) / Double(hi - lo) : 1 } ?? 0
                    c = Color(light: "#B9AE9A", dark: "#5C6A85").mixed(with: Color(light: "#A83A2A", dark: "#FFC97A"), t)
                case .status: c = p.status == .finished ? Color(light: "#3F8A5B", dark: "#7FD6A0") : p.status == .reading ? Palette.accent : Color(light: "#A79F90", dark: "#8B93A5")
                }
                let cited = Double(g.citedBy[i]), outside = Double(p.publication?.citations ?? 0)
                let r = max(3.4, min(15, 4.2 + 2.0 * cited.squareRoot() + (outside > 9 ? (log10(outside) - 1) * 1.1 : 0)) * dense)
                let short = Self.shortName(p)
                return Star(paper: p, short: short, units: Self.units(short), radius: r, cluster: f, clusterName: f.flatMap { folders[$0]?.name } ?? "", color: c)
            }
            var l = StarLayout(g, clusters: made.map(\.cluster), radii: made.map(\.radius))
            l = await Task.detached(priority: .userInitiated) { [l] in var l = l; l.settle(papers.count > 400 ? 220 : 420); return l }.value
            guard !Task.isCancelled else { return }
            let first = !ready
            // 第一次从中心散开；以后从原来的位置移过去
            let old = stars
            start = made.map { previous[$0.paper.id] }
            entrance = first
            stars = made
            graph = g
            principal = main
            layout = l
            extent = max(112, l.extent)
            lit = Array(repeating: 1, count: made.count)
            warm = Array(repeating: 0, count: made.count)
            bright = Array(repeating: 0, count: g.edges.count)
            // 选中的那篇可能换了编号
            let chosen = self.picked.flatMap { old.indices.contains($0) ? old[$0].paper.id : nil }
            hover = nil
            held = nil
            let again = chosen.flatMap { id in made.firstIndex { $0.paper.id == id } }
            if self.picked != nil, again == nil {
                // 选中的那篇被筛掉了：镜头回到选中之前
                if let b = before, moved == camera { camera = b }
                before = nil
            }
            self.picked = again
            refocus()
            ready = true
            placeTitles()
            if first || !fitted { fit(animated: false) } else if camera == whole, again == nil { fit() }
            began = Date()
            length = Motion.level == .off ? 0 : Motion.isFull ? (first ? 1.7 : 0.8) : 0.2
            wake()
        }
    }

    static func titleSize(_ zoom: CGFloat) -> CGFloat { min(24, max(12, 16 * pow(zoom, 0.6))) }
    static func labelSize(_ zoom: CGFloat) -> CGFloat { min(13, max(10, 11 * pow(zoom, 0.25))) }
    private static func units(_ s: String) -> Double { s.unicodeScalars.reduce(0.0) { $0 + ($1.value >= 0x2E80 ? 1.0 : 0.56) } }

    static func titleBox(_ name: String, _ zoom: CGFloat) -> CGSize {
        let s = titleSize(zoom)
        return CGSize(width: units(name) * s + 3 * Double(name.count), height: s * 1.3)
    }

    /// 按“显示全部”时的样子，给每个文件夹名找个空地方
    private func placeTitles() {
        let old = titles
        var names: [(id: String, name: String)] = [], at: [String: Int] = [:]
        for s in stars { if let c = s.cluster, at[c] == nil { at[c] = names.count; names.append((c, s.clusterName)) } }
        titles = [:]
        guard names.count > 1 else { return }
        let cam = whole ?? camera, f = Self.labelSize(cam.zoom)
        let spots = stars.indices.map { i in
            StarTitles.Star(at: cam.screen(CGPoint(x: layout.positions[i].x, y: layout.positions[i].y), viewport), radius: stars[i].radius * cam.drawScale,
                            label: CGSize(width: stars[i].units * f, height: f * 1.3), rank: Double(graph.citedBy[i]) * 100 + stars[i].radius,
                            group: stars[i].cluster.flatMap { at[$0] })
        }
        // 左上角是标题，右下角是图例
        let corners = [CGRect(x: 0, y: 0, width: 170, height: 72), CGRect(x: viewport.width - 400, y: viewport.height - 54, width: 400, height: 54)]
        let found = StarTitles.places(spots, sizes: names.map { Self.titleBox($0.name, cam.zoom) }, in: CGRect(origin: .zero, size: viewport).insetBy(dx: 8, dy: 8), avoid: corners)
        for (k, n) in names.enumerated() {
            let mine = spots.filter { $0.group == k }, c = Double(mine.count)
            guard let p = found[k], c > 0 else { continue }
            let to = CGSize(width: (p.x - mine.reduce(0) { $0 + $1.at.x } / c) / cam.zoom, height: (p.y - mine.reduce(0) { $0 + $1.at.y } / c) / cam.zoom)
            titles[n.id] = (n.name, old[n.id]?.to ?? to, to)
        }
    }

    func titleOffset(_ c: String, _ now: Date) -> CGSize? {
        guard let t = titles[c] else { return nil }
        let k = length > 0 ? min(1, max(0, now.timeIntervalSince(began) / length)) : 1, s = k * k * (3 - 2 * k)
        return CGSize(width: t.from.width + (t.to.width - t.from.width) * s, height: t.from.height + (t.to.height - t.from.height) * s)
    }

    static func shortName(_ p: Paper) -> String {
        var s = CoverFace.titleParts(p).main
        let cjk = s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        let cap = cjk ? 13 : 24
        if s.count > cap { s = s.prefix(cap - 1).trimmingCharacters(in: .whitespaces) + "…" }
        return s
    }

    // MARK: 位置

    private static func ease(_ t: Double) -> Double { let u = 1 - min(1, max(0, t)); return 1 - u * u * u * u }

    /// 第 i 颗此刻的位置和显现程度
    func place(_ i: Int, _ now: Date) -> (p: CGPoint, show: Double) {
        let target = layout.positions[i], t = now.timeIntervalSince(began)
        guard t < length, length > 0 else { return (CGPoint(x: target.x, y: target.y), 1) }
        if entrance {
            guard Motion.isFull else { return (CGPoint(x: target.x, y: target.y), t / length) }
            // 远的晚一点，沿弧线转出去
            let d = (target.x * target.x + target.y * target.y).squareRoot(), wait = 0.10 + 0.45 * d / max(1, extent)
            let k = Self.ease((t - wait) / 1.0), a = (1 - k) * 0.9, r = 0.12 + 0.88 * k
            return (CGPoint(x: (target.x * cos(a) - target.y * sin(a)) * r, y: (target.x * sin(a) + target.y * cos(a)) * r), min(1, max(0, (t - wait) / 0.4)))
        }
        let k = t / length, s = k * k * (3 - 2 * k)
        guard let from = start[i] else { return (CGPoint(x: target.x, y: target.y), s) }
        let p = from + (target - from) * s
        return (CGPoint(x: p.x, y: p.y), 1)
    }

    /// 连线的显现程度
    func reveal(_ now: Date) -> Double {
        guard entrance, length > 0.5 else { return 1 }
        return min(1, max(0, (now.timeIntervalSince(began) - 0.75) / 0.8))
    }

    func screen(_ p: CGPoint) -> CGPoint { camera.screen(p, viewport) }

    /// 论文现在是第几颗。筛选、搜索之后编号会变，卡片一律按论文找，不记编号
    func index(of id: String) -> Int? { stars.firstIndex { $0.paper.id == id } }

    func hit(_ p: CGPoint) -> Int? {
        let now = Date()
        var best: (Int, CGFloat)?
        for i in stars.indices {
            let q = screen(place(i, now).p), d = hypot(q.x - p.x, q.y - p.y), r = max(11, stars[i].radius * camera.drawScale + 6)
            if d < r, d < best?.1 ?? .infinity { best = (i, d) }
        }
        return best?.0
    }

    // MARK: 镜头

    func fit(animated: Bool = true) {
        guard viewport.width > 50 else { return }
        fitted = true
        before = nil
        let z = min(2.9, max(0.18, min(viewport.width, viewport.height) / 2 / (extent * 1.20)))
        whole = StarCamera(zoom: z)
        if ready { placeTitles() }
        withAnimation(animated ? Motion.grand : nil) { camera = StarCamera(zoom: z) }
    }

    func zoom(by f: CGFloat, at p: CGPoint) {
        let w = camera.world(p, viewport), z = min(5, max(0.15, camera.zoom * f))
        camera = StarCamera(zoom: z, center: CGPoint(x: w.x - (p.x - viewport.width / 2) / z, y: w.y - (p.y - viewport.height / 2) / z))
    }

    func pan(_ d: CGSize) {
        camera.center.x -= d.width / camera.zoom
        camera.center.y -= d.height / camera.zoom
    }

    /// 选中一颗。左下角的卡片挡住它或它的邻居时，镜头让开一点；取消选中后回到原处
    func pick(_ i: Int?) {
        let i = i == picked ? nil : i
        if let i {
            guard stars.indices.contains(i) else { return }
            if picked == nil { before = camera }
            withAnimation(Motion.appear) { picked = i }
            if let c = clear(of: StarCard.width + 18, i) {
                moved = c
                withAnimation(Motion.grand) { camera = c }
            }
        } else {
            withAnimation(Motion.appear) { picked = nil }
            if let b = before, moved == camera { withAnimation(Motion.grand) { camera = b } }
            before = nil
        }
    }

    private func clear(of card: CGFloat, _ i: Int) -> StarCamera? {
        // 两边留出名字的宽度
        let free = CGRect(x: card + 62, y: 64, width: viewport.width - card - 62 - 78, height: viewport.height - 136)
        guard free.width > 150, free.height > 150 else { return nil }
        let all = [i] + graph.neighbors(i).filter { !hidden.contains($0.edge.kind) }.map(\.node)
        let xs = all.map { layout.positions[$0].x }, ys = all.map { layout.positions[$0].y }
        let box = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        let o = screen(box.origin), now = CGRect(x: o.x, y: o.y, width: box.width * camera.zoom, height: box.height * camera.zoom)
        guard !free.contains(now) else { return nil }
        let z = min(camera.zoom, free.width / max(1, box.width), free.height / max(1, box.height))
        return StarCamera(zoom: z, center: CGPoint(x: box.midX - (free.midX - viewport.width / 2) / z, y: box.midY - (free.midY - viewport.height / 2) / z))
    }

    // MARK: 拖动

    func grab(_ i: Int?) {
        held = i
        if i != nil { wake() }
    }

    func drag(to p: CGPoint) {
        guard let i = held, stars.indices.contains(i) else { return }
        let w = camera.world(p, viewport)
        layout.place(i, at: SIMD2(w.x, w.y))
        layout.reheat(0.28)
        wake()
    }

    func wake() {
        if !moving { moving = true }
    }

    /// 每一帧：继续没算完的布局和明暗；都停了就让画面停下来
    func frame(_ now: Date) {
        // 松手后停得快一些。按过去的时间算，画得慢时也不会停得晚
        let gap = now.timeIntervalSince(last), frames = gap > 0 && gap < 0.4 ? max(1, gap * 60) : 1
        if layout.heat > 0 { layout.step(held: held, cooling: pow(held == nil ? 0.965 : 0.988, frames)) }
        let dt = min(0.05, max(0, gap)), k = Motion.isFull ? 1 - exp(-dt / 0.07) : 1, on = focus != nil
        last = now
        var settled = true
        func ease(_ v: inout Double, _ to: Double) {
            v += (to - v) * k
            if abs(to - v) < 0.012 { v = to } else { settled = false }
        }
        ease(&hush, on ? 1 : 0)
        for i in lit.indices {
            ease(&lit[i], !on || near.contains(i) ? 1 : 0)
            ease(&warm[i], focus == i ? 1 : 0)
        }
        for (i, e) in graph.edges.enumerated() where i < bright.count { ease(&bright[i], on && (focus == e.from || focus == e.to) ? 1 : 0) }
        let busy = layout.heat > 0 || now.timeIntervalSince(began) < length || !settled
        if !busy, moving { DispatchQueue.main.async { self.moving = false; self.tick += 1 } }
    }
}

extension Color {
    /// 两种颜色按比例混合（跟随明暗外观）
    func mixed(with other: Color, _ t: Double) -> Color {
        let a = NSColor(self), b = NSColor(other)
        return Color(nsColor: NSColor(name: nil) { ap in
            var out = NSColor.gray
            ap.performAsCurrentDrawingAppearance { out = a.usingColorSpace(.sRGB)?.blended(withFraction: min(1, max(0, t)), of: b.usingColorSpace(.sRGB) ?? b) ?? a }
            return out
        })
    }
}

// MARK: - 界面

struct StarMapView: View {
    @Environment(AppModel.self) private var model
    @State private var map = StarMap()
    @AppStorage("stars.color") private var colorRaw = ""
    @AppStorage("stars.hidden") private var hiddenRaw = ""

    private var color: StarColor? { StarColor(rawValue: colorRaw) }
    private func shows(_ k: PaperGraph.Kind) -> Bool { !hiddenRaw.contains(String(k.rawValue)) }

    private struct Key: Hashable { var papers: Int; var refs: Bool; var color: StarColor?; var dark: Bool }
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let papers = model.visiblePapers.sorted { $0.id < $1.id }
        GeometryReader { geo in
            ZStack {
                if map.ready {
                    StarStage(map: map, camera: map.camera, open: { open($0) })
                        .contextMenu { if let i = map.hover, map.stars.indices.contains(i) { PaperContextMenu(ids: [map.stars[i].paper.id]) } }
                }
            }
            .onChange(of: geo.size, initial: true) { old, new in
                let first = map.viewport == CGSize(width: 800, height: 600)
                map.viewport = new
                if first || old == .zero { map.fit(animated: false) }
            }
        }
        .overlay(alignment: .topLeading) { heading(papers.count).padding(22) }
        .overlay {
            ZStack { if let i = map.hover, i != map.picked, map.stars.indices.contains(i) { StarTip(map: map, id: map.stars[i].paper.id).id(map.stars[i].paper.id) } }
                .allowsHitTesting(false)
                .animation(Motion.quick, value: map.hover)
        }
        .overlay(alignment: .bottomLeading) {
            if let i = map.picked, map.stars.indices.contains(i) {
                StarCard(map: map, id: map.stars[i].paper.id, open: { model.activateTab($0) }).padding(18)
                    .id(map.stars[i].paper.id)
                    .transition(.offset(y: Motion.isFull ? 16 : 0).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottomTrailing) { legend.padding(16) }
        .overlay { if model.libraryLoaded, papers.isEmpty { ContentUnavailableView("还没有论文", systemImage: "sparkles", description: Text("添加几篇论文后，这里会画出它们之间的引用和联系")) } }
        .onAppear { model.links.refresh(model) }
        .onChange(of: hiddenRaw, initial: true) { map.hidden = Set([PaperGraph.Kind.cites, .coauthor, .similar].filter { !shows($0) }) }
        .onChange(of: model.papers.count) { model.links.refresh(model) }
        .onChange(of: model.libraryLoaded) { model.links.refresh(model) }
        .task(id: key(papers)) {
            // 等参考文献读完再画，免得刚排好又重排；读得久就先画其他联系
            let waited = Date()
            while !model.links.ready, Date().timeIntervalSince(waited) < 1.2 {
                try? await Task.sleep(nanoseconds: 60_000_000)
                if Task.isCancelled { return }
            }
            map.load(papers, references: model.links.references, model: model, color: color)
        }
    }

    private func key(_ papers: [Paper]) -> Key {
        var h = Hasher()
        for p in papers { h.combine(p.id); h.combine(p.collections); h.combine(p.status); h.combine(p.publication?.citations); h.combine(p.titleZh) }
        return Key(papers: h.finalize(), refs: model.links.ready, color: color, dark: scheme == .dark)
    }

    private func open(_ i: Int) {
        guard map.stars.indices.contains(i) else { return }
        model.activateTab(map.stars[i].paper.id)
    }

    private func heading(_ count: Int) -> some View {
        let cites = map.graph.edges.filter { $0.kind == .cites }.count
        return VStack(alignment: .leading, spacing: 4) {
            Text("星图").font(.title(22, .bold))
            if let p = model.links.progress {
                Text("正在读参考文献 \(p.done) / \(p.total)").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(.secondary)
            } else if map.ready, count > 0 {
                Text("\(count) 篇，库内引用 \(cites) 处").font(.system(size: 11.5)).foregroundStyle(.secondary)
                if map.principal.count < map.graph.edges.count {
                    Text("先画主要连线，停在星上看全部").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var legend: some View {
        HStack(spacing: 12) {
            ForEach([PaperGraph.Kind.cites, .coauthor, .similar], id: \.rawValue) { k in
                Button { toggle(k) } label: {
                    HStack(spacing: 5) {
                        LineSample(kind: k).frame(width: 18, height: 8)
                        Text(k.label)
                    }
                    .opacity(shows(k) ? 1 : 0.38)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(shows(k) ? "点一下隐藏这种联系" : "点一下显示这种联系")
            }
            Divider().frame(height: 12)
            Menu {
                Picker("颜色", selection: $colorRaw) {
                    Text("自动").tag("")
                    ForEach(StarColor.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
            } label: { Text("颜色：" + map.color.label) }
                .menuStyle(.borderlessButton).fixedSize()
            Button { map.fit() } label: { Image(systemName: "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left") }
                .buttonStyle(.plain).help("显示全部")
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 13).padding(.vertical, 7)
        .background(Palette.slip, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator.opacity(0.5), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
    }

    private func toggle(_ k: PaperGraph.Kind) {
        let s = String(k.rawValue)
        hiddenRaw = hiddenRaw.contains(s) ? hiddenRaw.replacingOccurrences(of: s, with: "") : hiddenRaw + s
    }
}

/// 图例里的线型
private struct LineSample: View {
    let kind: PaperGraph.Kind
    var body: some View {
        Canvas { g, s in
            var p = Path()
            p.move(to: CGPoint(x: 0, y: s.height / 2))
            p.addLine(to: CGPoint(x: s.width, y: s.height / 2))
            g.stroke(p, with: .color(StarCanvas.lineColor(kind)), style: StarCanvas.lineStyle(kind, 1.4))
        }
    }
}

/// 悬停时的全名
private struct StarTip: View {
    let map: StarMap
    let id: String

    var body: some View {
        // 淡出的途中论文可能已经被筛掉了
        if let i = map.index(of: id) { card(map.stars[i], map.screen(map.place(i, Date()).p)) }
    }

    private func card(_ s: StarMap.Star, _ p: CGPoint) -> some View {
        let right = p.x < map.viewport.width * 0.62
        return VStack(alignment: .leading, spacing: 3) {
            Text(title: s.paper.shownTitle).font(.title(12.5)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                if let v = s.paper.venue { VenueChip(venue: v, showNote: false).fixedSize() }
                Text(CoverFace.byline(s.paper)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(10)
        .frame(width: 250, alignment: .leading)
        .background(Palette.slip, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.separator.opacity(0.5), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        .position(x: right ? p.x + 125 + 20 : p.x - 125 - 20, y: min(max(p.y, 50), map.viewport.height - 60))
        .transition(.opacity)
    }
}

/// 选中一颗后的卡片：它和谁有联系
private struct StarCard: View {
    static let width: CGFloat = 300
    let map: StarMap
    let id: String
    var open: (String) -> Void

    var body: some View {
        if let i = map.index(of: id) { card(i) }
    }

    private func card(_ index: Int) -> some View {
        let s = map.stars[index], links = map.graph.neighbors(index)
        let cites = links.filter { $0.edge.kind == .cites && $0.edge.from == index }, cited = links.filter { $0.edge.kind == .cites && $0.edge.to == index }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                CoverThumb(paper: s.paper, width: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title: s.paper.shownTitle).font(.title(13.5)).lineLimit(3)
                    Text(CoverFace.byline(s.paper)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    if let v = s.paper.venue { VenueChip(venue: v) }
                }
                Spacer(minLength: 0)
                Button { map.pick(nil) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("关闭")
            }
            if !links.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        group("引用了", cites)
                        group("被引用", cited)
                        group("共同作者", links.filter { $0.edge.kind == .coauthor })
                        group("内容相近", links.filter { $0.edge.kind == .similar })
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 210)
                .fixedSize(horizontal: false, vertical: true)
                .scrollBounceBehavior(.basedOnSize)
            } else {
                Text("和库里其他论文还没有联系").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Button { open(id) } label: { Text("打开").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
        .padding(14)
        .frame(width: Self.width)
        .background(Palette.slip, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(.separator.opacity(0.5), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.16), radius: 16, y: 6)
    }

    /// 一行要显示的内容先取好：行会单独刷新，那时编号可能已经变了
    private struct Row: Identifiable {
        let id: String, title: String, help: String, color: Color
    }

    @ViewBuilder
    private func group(_ title: String, _ list: [(node: Int, edge: PaperGraph.Edge)]) -> some View {
        let rows = list.map { l -> Row in
            let s = map.stars[l.node]
            return Row(id: s.paper.id, title: s.paper.shownTitle, help: s.paper.displayTitle + (l.edge.names.isEmpty ? "" : "\n共同作者：" + l.edge.names.prefix(6).joined(separator: "、")), color: s.color)
        }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(title) \(rows.count)").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                ForEach(rows) { r in
                    Button { if let i = map.index(of: r.id) { map.pick(i) } } label: {
                        HStack(spacing: 6) {
                            Circle().fill(r.color).frame(width: 6, height: 6)
                            Text(r.title).font(.system(size: 11.5)).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 2.5).padding(.horizontal, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(HoverRowStyle())
                    .help(r.help)
                }
            }
        }
    }
}

// MARK: - 画

/// 底图、星和连线、鼠标。镜头移动时 SwiftUI 会一帧一帧地给出中间值
private struct StarStage: View, Animatable {
    let map: StarMap
    var camera: StarCamera
    var open: (Int) -> Void

    nonisolated var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(camera.zoom, AnimatablePair(camera.center.x, camera.center.y)) }
        set { camera = StarCamera(zoom: newValue.first, center: CGPoint(x: newValue.second.first, y: newValue.second.second)) }
    }

    var body: some View {
        ZStack {
            StarChart(map: map, camera: camera)
            StarCanvas(map: map, camera: camera)
            StarInput(map: map, stream: StarStream(focus: map.focus, camera: camera, size: map.viewport, hidden: map.hidden, tick: map.tick, still: !map.moving && camera == map.camera), open: open)
        }
    }
}

/// 底图取自苏州石刻天文图：同心圆、二十八宿的经线，和一道斜放的黄道。只在镜头移动时重画
private struct StarChart: View {
    let map: StarMap
    let camera: StarCamera
    @Environment(\.colorScheme) private var scheme
    @State private var shown = false

    private static let mansions = Array("角亢氐房心尾箕斗牛女虚危室壁奎娄胃昴毕觜参井鬼柳星张翼轸")

    var body: some View {
        let flat = shown || !Motion.isFull
        Canvas { g, _ in draw(&g) }
            .opacity(shown ? 1 : 0)
            .scaleEffect(flat ? 1 : 0.92)
            .rotationEffect(.degrees(flat ? 0 : -16))
            .animation(Motion.level == .off ? nil : .timingCurve(0.16, 0.84, 0.30, 1, duration: Motion.isFull ? 1.7 : 0.3).delay(Motion.isFull ? 0.15 : 0), value: shown)
            .onAppear { shown = true }
            .accessibilityHidden(true)
    }

    private func draw(_ g: inout GraphicsContext) {
        let o = camera.screen(.zero, map.viewport), R = map.extent * 1.08 * camera.zoom, dark = scheme == .dark
        guard R > 20, R < 6000 else { return }
        let ink = Color(light: "#4A3B22", dark: "#B9C6E6")
        func ring(_ r: CGFloat, _ w: CGFloat, _ a: Double, _ c: Color? = nil, at p: CGPoint? = nil, dash: [CGFloat] = []) {
            let q = p ?? o
            g.stroke(Path(ellipseIn: CGRect(x: q.x - r, y: q.y - r, width: r * 2, height: r * 2)), with: .color((c ?? ink).opacity(a)), style: StrokeStyle(lineWidth: w, dash: dash))
        }
        // 中间亮一点，像绢本上的光
        g.fill(Path(ellipseIn: CGRect(x: o.x - R, y: o.y - R, width: R * 2, height: R * 2)),
               with: .radialGradient(Gradient(colors: [Color(light: "#FFFDF7", dark: "#26304A").opacity(dark ? 0.55 : 0.75), Color(light: "#FFFDF7", dark: "#26304A").opacity(0)]), center: o, startRadius: 0, endRadius: R))
        ring(R * 0.30, 0.7, 0.18)
        ring(R * 0.66, 0.7, 0.17)
        ring(R, 1.1, 0.28)
        ring(R * 1.085, 0.7, 0.22)
        ring(R * 0.66, 0.8, 0.28, Palette.seal, at: CGPoint(x: o.x + R * 0.20, y: o.y - R * 0.10), dash: [7, 5])
        var rays = Path(), ticks = Path()
        for i in 0..<28 {
            let a = Double(i) / 28 * 2 * .pi - .pi / 2
            rays.move(to: CGPoint(x: o.x + cos(a) * R * 0.30, y: o.y + sin(a) * R * 0.30))
            rays.addLine(to: CGPoint(x: o.x + cos(a) * R, y: o.y + sin(a) * R))
        }
        for i in 0..<140 {
            let a = Double(i) / 140 * 2 * .pi - .pi / 2, long = i % 5 == 0
            ticks.move(to: CGPoint(x: o.x + cos(a) * R, y: o.y + sin(a) * R))
            ticks.addLine(to: CGPoint(x: o.x + cos(a) * R * (long ? 1.085 : 1.022), y: o.y + sin(a) * R * (long ? 1.085 : 1.022)))
        }
        g.stroke(rays, with: .color(ink.opacity(dark ? 0.085 : 0.095)), lineWidth: 0.6)
        g.stroke(ticks, with: .color(ink.opacity(0.24)), lineWidth: 0.6)
        let fs = min(17, max(8, R * 0.040))
        for i in 0..<28 {
            let a = (Double(i) + 0.5) / 28 * 2 * .pi - .pi / 2
            g.draw(Text(String(Self.mansions[i])).font(.title(fs, .medium)).foregroundStyle(ink.opacity(0.50)), at: CGPoint(x: o.x + cos(a) * R * 1.042, y: o.y + sin(a) * R * 1.042))
        }
    }
}

struct StarCanvas: View {
    let map: StarMap
    let camera: StarCamera
    @Environment(\.colorScheme) private var scheme

    static func lineColor(_ k: PaperGraph.Kind) -> Color {
        switch k {
        case .cites: return Color(light: "#35548F", dark: "#A9BFF0")
        case .coauthor: return Palette.seal
        case .similar: return Color(light: "#857A66", dark: "#A79F8E")
        }
    }

    static func lineStyle(_ k: PaperGraph.Kind, _ w: CGFloat) -> StrokeStyle {
        switch k {
        case .cites: return StrokeStyle(lineWidth: w, lineCap: .round)
        case .coauthor: return StrokeStyle(lineWidth: w, lineCap: .round, dash: [5, 4])
        case .similar: return StrokeStyle(lineWidth: w * 1.1, lineCap: .round, dash: [0.5, 4.5])
        }
    }

    var body: some View {
        // 读一下这些值，变了就重画
        let _ = (map.tick, map.hover, map.picked, map.hidden)
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !map.moving)) { tl in
            Canvas { g, size in
                let now = map.moving ? tl.date : Date()
                map.frame(now)
                draw(&g, size, now)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("星图：\(map.stars.count) 篇论文，\(map.graph.edges.count) 条联系")
    }

    private func draw(_ g: inout GraphicsContext, _ size: CGSize, _ now: Date) {
        let spots = map.stars.indices.map { map.place($0, now) }, pts = spots.map { camera.screen($0.p, size) }
        let titles = names(&g, pts, now)
        edges(&g, pts, now)
        for i in map.stars.indices { star(&g, i, pts[i], spots[i].show, size) }
        labels(&g, pts, spots.map(\.show), size, titles)
    }

    /// 星座名：文件夹。返回占了哪些地方
    private func names(_ g: inout GraphicsContext, _ pts: [CGPoint], _ now: Date) -> [CGRect] {
        guard !map.titles.isEmpty else { return [] }
        var sum: [String: (x: CGFloat, y: CGFloat, n: CGFloat, lit: Double)] = [:]
        for (i, s) in map.stars.enumerated() {
            guard let c = s.cluster else { continue }
            let t = sum[c] ?? (0, 0, 0, 0)
            sum[c] = (t.x + pts[i].x, t.y + pts[i].y, t.n + 1, max(t.lit, map.lit[i]))
        }
        let size = StarMap.titleSize(camera.zoom), k = map.reveal(now)
        var boxes: [CGRect] = []
        for (c, t) in map.titles {
            guard let s = sum[c], let d = map.titleOffset(c, now) else { continue }
            let at = CGPoint(x: s.x / s.n + d.width * camera.zoom, y: s.y / s.n + d.height * camera.zoom), m = StarMap.titleBox(t.name, camera.zoom)
            g.draw(Text(t.name).font(.title(size)).tracking(3).foregroundStyle(Color.primary.opacity(0.34 * k * (0.35 + 0.65 * s.lit))), at: at)
            boxes.append(CGRect(x: at.x - m.width / 2, y: at.y - m.height / 2, width: m.width, height: m.height))
        }
        return boxes
    }

    /// 连线稍微弯一点，来回两条不会重在一起
    static func bend(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2 - (b.y - a.y) * 0.07, y: (a.y + b.y) / 2 + (b.x - a.x) * 0.07) }

    private func edges(_ g: inout GraphicsContext, _ pts: [CGPoint], _ now: Date) {
        let k = map.reveal(now), dark = scheme == .dark, hush = map.hush
        guard k > 0 else { return }
        // 有流光时线本身淡一点，像墨顺着淡墨线流过去
        let strong = Motion.isFull ? 0.50 : 0.95
        let order = map.graph.edges.indices.filter { !map.hidden.contains(map.graph.edges[$0].kind) }
        func base(_ kind: PaperGraph.Kind) -> Double { kind == .cites ? (dark ? 0.34 : 0.30) : 0.34 }
        // 没被强调的同一种线几十条合成一条路径画，比一条一条画省得多；合得太多反而慢（相交处的抗锯齿）
        for kind in [PaperGraph.Kind.similar, .coauthor, .cites] {
            let paint = GraphicsContext.Shading.color(Self.lineColor(kind).opacity(base(kind) * (1 - 0.78 * hush) * k)), style = Self.lineStyle(kind, 1)
            var path = Path(), n = 0
            for i in order where map.graph.edges[i].kind == kind && map.bright[i] < 0.02 && map.principal.contains(i) {
                let e = map.graph.edges[i], a = pts[e.from], b = pts[e.to]
                path.move(to: a)
                path.addQuadCurve(to: b, control: Self.bend(a, b))
                n += 1
                if n == 48 { g.stroke(path, with: paint, style: style); path = Path(); n = 0 }
            }
            if n > 0 { g.stroke(path, with: paint, style: style) }
        }
        // 被强调的画在上面
        for i in order where map.bright[i] >= 0.02 {
            let e = map.graph.edges[i], on = map.bright[i], a = pts[e.from], b = pts[e.to]
            let alpha = base(e.kind) * (1 - 0.78 * hush) * (1 - on) + (e.kind == .cites ? strong : 0.95) * on, c = Self.lineColor(e.kind)
            var path = Path()
            path.move(to: a)
            path.addQuadCurve(to: b, control: Self.bend(a, b))
            g.stroke(path, with: .color(c.opacity(alpha * k)), style: Self.lineStyle(e.kind, 1 + 0.6 * on))
            guard on > 0.05, e.kind == .cites else { continue }
            // 箭头指向被引用的一方
            let d = max(1, hypot(b.x - a.x, b.y - a.y)), t = 1 - min(0.5, (map.stars[e.to].radius * camera.drawScale + 5) / d)
            let tip = path.trimmedPath(from: 0, to: t).currentPoint ?? b, tail = path.trimmedPath(from: 0, to: max(0, t - 9 / d)).currentPoint ?? a
            let ang = atan2(tip.y - tail.y, tip.x - tail.x)
            var head = Path()
            head.move(to: tip)
            for s in [-1.0, 1.0] { head.addLine(to: CGPoint(x: tip.x - cos(ang + s * 0.42) * 7.5, y: tip.y - sin(ang + s * 0.42) * 7.5)) }
            head.closeSubpath()
            g.fill(head, with: .color(c.opacity(k * on)))
        }
    }

    private func star(_ g: inout GraphicsContext, _ i: Int, _ p: CGPoint, _ show: Double, _ size: CGSize) {
        guard show > 0.01, p.x > -60, p.y > -60, p.x < size.width + 60, p.y < size.height + 60 else { return }
        let s = map.stars[i], warm = map.warm[i], dark = scheme == .dark
        let r = s.radius * camera.drawScale * (1 + 0.22 * warm) * (0.4 + 0.6 * show)
        g.opacity = show * (0.24 + 0.76 * map.lit[i])
        defer { g.opacity = 1 }
        func disc(_ q: CGFloat) -> Path { Path(ellipseIn: CGRect(x: p.x - q, y: p.y - q, width: q * 2, height: q * 2)) }
        let glow = (dark ? 0.30 : 0) + (dark ? 0.20 : 0.32) * warm
        if glow > 0.01 {
            g.fill(disc(r * 3.1), with: .radialGradient(Gradient(colors: [s.color.opacity(glow), s.color.opacity(0)]), center: p, startRadius: r * 0.5, endRadius: r * 3.1))
        }
        let shape = s.paper.starred ? sparkle(p, r * 1.42) : disc(r)
        // 先垫一层底色，线不会从点里透出来
        g.fill(shape, with: .color(Palette.desk))
        if s.paper.status == .unread {
            g.fill(shape, with: .color(s.color.opacity(dark ? 0.30 : 0.20)))
            g.stroke(shape, with: .color(s.color), lineWidth: 1.5)
        } else {
            g.fill(shape, with: .color(s.color))
        }
        if s.paper.status == .finished { g.stroke(disc(r + 3), with: .color(s.color.opacity(0.75)), lineWidth: 1) }
        if let v = s.paper.readProgress, s.paper.status == .reading, v > 0.02 {
            g.stroke(disc(r + 3), with: .color(s.color.opacity(0.22)), lineWidth: 1.4)
            var arc = Path()
            arc.addArc(center: p, radius: r + 3, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * min(1, v)), clockwise: false)
            g.stroke(arc, with: .color(s.color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        }
        if map.picked == i { g.stroke(disc(r + 6.5), with: .color(Palette.seal), lineWidth: 1.4) }
    }

    /// 收藏的画成四芒星
    private func sparkle(_ c: CGPoint, _ r: CGFloat) -> Path {
        var p = Path()
        for i in 0..<4 {
            let a = Double(i) * .pi / 2 - .pi / 2, b = a + .pi / 2
            let tip = CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r), next = CGPoint(x: c.x + cos(b) * r, y: c.y + sin(b) * r)
            if i == 0 { p.move(to: tip) }
            p.addQuadCurve(to: next, control: CGPoint(x: c.x + cos(a + .pi / 4) * r * 0.20, y: c.y + sin(a + .pi / 4) * r * 0.20))
        }
        p.closeSubpath()
        return p
    }

    private static func touches(_ r: CGRect, _ c: CGPoint, _ radius: CGFloat) -> Bool {
        hypot(c.x - min(max(c.x, r.minX), r.maxX), c.y - min(max(c.y, r.minY), r.maxY)) < radius
    }

    /// 名字：重要的先放，会重叠的不放
    private func labels(_ g: inout GraphicsContext, _ pts: [CGPoint], _ show: [Double], _ size: CGSize, _ titles: [CGRect]) {
        let focus = map.focus, near = map.near, scale = camera.drawScale
        func rank(_ i: Int) -> (Int, Int, Double) { (i == focus ? 2 : near.contains(i) ? 1 : 0, map.graph.citedBy[i], map.stars[i].radius) }
        let order = map.stars.indices.sorted { rank($0) > rank($1) }
        var placed: [CGRect] = [], drawn: [(GraphicsContext.ResolvedText, CGPoint, Double)] = []
        let cap = camera.zoom < 0.5 ? 14 : 70, fs = StarMap.labelSize(camera.zoom)
        for i in order {
            let p = pts[i], fade = (show[i] - 0.6) / 0.4 * (focus == nil || near.contains(i) ? 1 : map.lit[i])
            guard drawn.count < cap, fade > 0.03, p.x > -40, p.x < size.width + 40, p.y > -20, p.y < size.height + 20 else { continue }
            let r = map.stars[i].radius * scale
            func spots(_ m: CGSize) -> [CGRect] {
                [CGPoint(x: p.x - m.width / 2, y: p.y + r + 4), CGPoint(x: p.x + r + 6, y: p.y - m.height / 2), CGPoint(x: p.x - r - 6 - m.width, y: p.y - m.height / 2), CGPoint(x: p.x - m.width / 2, y: p.y - r - 4 - m.height)]
                    .map { CGRect(origin: $0, size: m) }
            }
            let rough = spots(CGSize(width: map.stars[i].units * fs, height: fs * 1.3))
            // 依次试下、右、左、上；先找不会被画面边缘切掉、也不压着星座名的
            func free(_ b: CGRect) -> Bool {
                !placed.contains { $0.insetBy(dx: -3, dy: -1).intersects(b) } && !pts.indices.contains { $0 != i && show[$0] > 0.5 && Self.touches(b, pts[$0], map.stars[$0].radius * scale + 2) }
            }
            func inside(_ b: CGRect) -> Bool { b.minX > 3 && b.maxX < size.width - 3 }
            guard let k = i == focus ? 0 : rough.firstIndex(where: { b in inside(b) && free(b) && !titles.contains { $0.intersects(b) } })
                ?? rough.firstIndex(where: { inside($0) && free($0) }) ?? rough.firstIndex(where: free) else { continue }
            let t = g.resolve(Text(title: map.stars[i].short).font(.title(i == focus ? fs + 1.5 : fs, i == focus ? .bold : .medium)).foregroundStyle(Color.primary.opacity(i == focus ? 1 : 0.80)))
            let box = spots(t.measure(in: CGSize(width: 240, height: 30)))[k]
            placed.append(box)
            drawn.append((t, CGPoint(x: box.midX, y: box.midY), fade))
        }
        // 所有名字合成一层，再晕开一圈底色：滤镜只算一次
        var halo = g
        halo.addFilter(.shadow(color: Palette.desk, radius: 1.5))
        halo.addFilter(.shadow(color: Palette.desk, radius: 1.5))
        halo.drawLayer { l in
            for (t, at, o) in drawn {
                l.opacity = o
                l.draw(t, at: at)
            }
        }
    }
}

// MARK: - 鼠标、触控板和流光

/// 决定流光画在哪里的全部条件；有一样变了就重排
private struct StarStream: Equatable {
    var focus: Int?
    var camera: StarCamera
    var size: CGSize
    var hidden: Set<PaperGraph.Kind>
    var tick: Int
    /// 画面停着
    var still: Bool
}

private struct StarInput: NSViewRepresentable {
    let map: StarMap
    var stream: StarStream
    var open: (Int) -> Void

    func makeNSView(context: Context) -> StarPad { StarPad(map) }
    func updateNSView(_ v: StarPad, context: Context) {
        v.open = open
        v.follow(stream)
    }
}

final class StarPad: NSView {
    private let map: StarMap
    var open: (Int) -> Void = { _ in }
    private var down: CGPoint?, last = CGPoint.zero, held: Int?, dragged = false
    private let flow = CALayer()
    private var stream: StarStream?
    private var pending: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []

    init(_ m: StarMap) {
        map = m
        super.init(frame: .zero)
        wantsLayer = true
        layer = CALayer()
        layer?.isGeometryFlipped = true
        layer?.masksToBounds = true
        flow.actions = ["sublayers": NSNull(), "position": NSNull(), "bounds": NSNull()]
        layer?.addSublayer(flow)
        for n in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.restart() } })
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    override var isFlipped: Bool { true }

    #if DEMO
    func place(of id: String) -> CGPoint? { map.index(of: id).map { map.screen(map.place($0, Date()).p) } }
    #endif

    /// 右键交给 SwiftUI 的菜单
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let e = NSApp.currentEvent, e.type == .rightMouseDown || (e.type == .leftMouseDown && e.modifierFlags.contains(.control)) { return nil }
        return super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func at(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    private func point(_ i: Int?) {
        guard map.hover != i else { return }
        map.hover = i
        (i == nil ? NSCursor.arrow : .pointingHand).set()
    }

    override func mouseMoved(with e: NSEvent) { if down == nil { point(map.hit(at(e))) } }
    override func mouseExited(with e: NSEvent) { if down == nil { point(nil) } }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let p = at(e)
        down = p
        last = p
        dragged = false
        held = map.hit(p)
        if e.clickCount == 2 {
            down = nil
            if let i = held { open(i) } else { map.fit() }
            held = nil
        }
    }

    override func mouseDragged(with e: NSEvent) {
        guard let d = down else { return }
        let p = at(e)
        if !dragged {
            guard hypot(p.x - d.x, p.y - d.y) > 3 else { return }
            dragged = true
            map.grab(held)
            if held == nil { NSCursor.closedHand.set() }
        }
        if held != nil { map.drag(to: p) } else { map.pan(CGSize(width: p.x - last.x, height: p.y - last.y)) }
        last = p
    }

    override func mouseUp(with e: NSEvent) {
        guard down != nil else { return }
        if !dragged { map.pick(held) }
        map.grab(nil)
        down = nil
        held = nil
        NSCursor.arrow.set()
    }

    /// 双指滑动平移；按住 ⌘ 或用鼠标滚轮缩放
    override func scrollWheel(with e: NSEvent) {
        if e.hasPreciseScrollingDeltas, !e.modifierFlags.contains(.command) {
            map.pan(CGSize(width: e.scrollingDeltaX, height: e.scrollingDeltaY))
        } else {
            map.zoom(by: exp(e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.006 : 0.06)), at: at(e))
        }
    }

    override func magnify(with e: NSEvent) { map.zoom(by: 1 + e.magnification, at: at(e)) }
    override func smartMagnify(with e: NSEvent) { map.fit() }
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53, map.picked != nil { map.pick(nil) } else { super.keyDown(with: e) }
    }

    // MARK: 流光

    /// 画面停下来以后，在焦点的引用线上放几段流光，从引用的一方流向被引的一方。
    /// 用 Core Animation 沿线移动，不占应用的 CPU
    fileprivate func follow(_ s: StarStream) {
        guard s != stream else { return }
        stream = s
        restart()
    }

    private func restart() {
        pending?.cancel()
        flow.sublayers?.forEach { $0.removeFromSuperlayer() }
        guard let s = stream, s.still, s.focus != nil, !s.hidden.contains(.cites), Motion.isFull, Motion.isFront else { return }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.run(s) } }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10, execute: w)
    }

    private func run(_ s: StarStream) {
        guard let f = s.focus, map.stars.indices.contains(f), window != nil else { return }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua, now = Date()
        let color = dark ? NSColor(hex: "#E9F0FF") : NSColor(hex: "#35548F"), clear = color.withAlphaComponent(0).cgColor
        for e in map.graph.edges.filter({ $0.kind == .cites && ($0.from == f || $0.to == f) }).prefix(40) {
            let a = s.camera.screen(map.place(e.from, now).p, s.size), b = s.camera.screen(map.place(e.to, now).p, s.size)
            let length = hypot(b.x - a.x, b.y - a.y)
            guard length > 40 else { continue }
            let path = CGMutablePath()
            path.move(to: a)
            path.addQuadCurve(to: b, control: StarCanvas.bend(a, b))
            let seconds = Double(length) / 78, n = max(1, Int(length / 74)), tail = min(26, length * 0.24)
            // 只在两颗星之间露出来
            let k = s.camera.drawScale, head = Double((map.stars[e.from].radius * k + 4 + tail) / length), end = 1 - Double((map.stars[e.to].radius * k + 12) / length)
            guard end - head > 0.15 else { continue }
            for i in 0..<n {
                let l = CAGradientLayer()
                l.bounds = CGRect(x: 0, y: 0, width: tail, height: 3)
                l.anchorPoint = CGPoint(x: 1, y: 0.5)
                l.cornerRadius = 1.5
                l.startPoint = CGPoint(x: 0, y: 0.5)
                l.endPoint = CGPoint(x: 1, y: 0.5)
                l.colors = [clear, color.cgColor]
                l.opacity = 0
                l.position = a
                let move = CAKeyframeAnimation(keyPath: "position")
                move.path = path
                move.calculationMode = .paced
                move.rotationMode = .rotateAuto
                move.duration = seconds
                let show = CAKeyframeAnimation(keyPath: "opacity")
                show.values = [0, 0, 1, 1, 0, 0]
                let soft = (end - head) * 0.35
                show.keyTimes = [0, head, head + min(0.14, soft), end - min(0.10, soft), end, 1].map { NSNumber(value: $0) }
                show.duration = seconds
                let g = CAAnimationGroup()
                g.animations = [move, show]
                g.duration = seconds
                g.repeatCount = .infinity
                g.timeOffset = seconds * (Double(i) + 0.5 * Double(e.from % 2)) / Double(n)
                g.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
                l.add(g, forKey: "flow")
                flow.addSublayer(l)
            }
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = 0.35
        flow.add(fade, forKey: "fade")
    }
}
