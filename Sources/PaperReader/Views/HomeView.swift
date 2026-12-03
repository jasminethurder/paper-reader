import SwiftUI
import PaperCore

/// 没有打开论文时的首页
enum HomeTab: String, CaseIterable, Identifiable {
    case desk, shelf, stars
    var id: String { rawValue }
    var label: String {
        switch self {
        case .desk: return "案头"
        case .shelf: return "书架"
        case .stars: return "星图"
        }
    }
    var symbol: String {
        switch self {
        case .desk: return "mountain.2"
        case .shelf: return "books.vertical"
        case .stars: return "point.3.connected.trianglepath.dotted"
        }
    }
    var about: String {
        switch self {
        case .desk: return "导入论文，接着上次的读"
        case .shelf: return "用封面浏览当前列表"
        case .stars: return "论文之间的引用和联系"
        }
    }
}

extension AppModel {
    /// 回到首页。tab 为空时停在上次看的那一页
    func goHome(_ tab: HomeTab? = nil) {
        if let tab { homeTab = tab }
        if case .topic = sidebar { sidebar = .all }
        selection = []
    }
}

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var forward = true

    var body: some View {
        ZStack {
            switch model.homeTab {
            case .desk: DeskView().transition(slide)
            case .shelf: ShelfView().transition(slide)
            case .stars: StarMapView().transition(slide)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.desk.ignoresSafeArea())
        .animation(Motion.appear, value: model.homeTab)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("首页", selection: Binding(get: { model.homeTab }, set: { go($0) })) {
                    ForEach(HomeTab.allCases) { t in Text(t.label).tag(t).help(t.about) }
                }
                .pickerStyle(.segmented)
                .frame(width: 210)
                .help("案头：导入和继续阅读；书架：看封面；星图：看论文之间的联系")
            }
        }
        .onChange(of: model.homeTab) { old, new in forward = index(new) >= index(old) }
    }

    private func index(_ t: HomeTab) -> Int { HomeTab.allCases.firstIndex(of: t) ?? 0 }

    private func go(_ t: HomeTab) {
        forward = index(t) >= index(model.homeTab)
        model.homeTab = t
    }

    /// 新的一页从前进方向滑入一点，旧的原地淡出
    private var slide: AnyTransition {
        guard Motion.isFull else { return .opacity }
        return .asymmetric(insertion: .offset(x: forward ? 46 : -46).combined(with: .opacity), removal: .opacity)
    }
}

// MARK: - 案头

struct DeskView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var input = ""
    @State private var shown = false
    @State private var now = Date()
    /// 展卷只在打开 app 后播放一次
    private static var opened = false
    @State private var opening = false

    var body: some View {
        let hour = model.settings.landscape.hour(dark: scheme == .dark, now: now)
        GeometryReader { geo in
            ZStack {
                if let hour {
                    InkLandscapeView(hour: hour, alive: model.settings.motion == .full, opening: opening)
                        .ignoresSafeArea()
                }
                ScrollView {
                    content(hour, geo.size)
                        .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .topLeading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.never)
            }
            // 画是什么时辰，上面的字就用那个时辰的明暗
            .environment(\.colorScheme, hour.map { $0.isDark ? .dark : .light } ?? scheme)
        }
        .onAppear {
            if !Self.opened { Self.opened = true; opening = true }
            shown = true
        }
        // 随时辰换画
        .onReceive(Timer.publish(every: 300, on: .main, in: .common).autoconnect()) { now = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in now = Date() }
        #if DEMO
        .onChange(of: DemoHooks.shared.submitImport) { _, _ in add() }
        .onChange(of: DemoHooks.shared.clock, initial: true) { _, t in if let t { now = t } }
        .onChange(of: now) { _, n in if let t = DemoHooks.shared.clock, n != t { now = t } }
        #endif
    }

    private func content(_ hour: InkHour?, _ size: CGSize) -> some View {
        let recent = recentPapers, margin = max(24, min(64, size.width * 0.07))
        return HStack(alignment: .top, spacing: 28) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(greeting).font(.title(34, .bold)).rises(shown, 0)
                    Text(status).font(.system(size: 13)).foregroundStyle(.secondary).rises(shown, 1)
                }
                importBar.frame(maxWidth: 540).padding(.top, 22).rises(shown, 2)
                if recent.isEmpty { features.padding(.top, 26).rises(shown, 3) }
                Spacer(minLength: max(36, size.height * 0.16))
                if !recent.isEmpty { shelf(recent, wide: size.width - margin * 2).rises(shown, 4, distance: 24) }
                StatusLine().padding(.top, 14).rises(shown, 6)
            }
            .frame(maxWidth: 760, alignment: .leading)
            Spacer(minLength: 0)
            if let hour, size.width > 700, size.height > 520 { VerseColumn(hour: hour).rises(shown, 5) }
        }
        .padding(.horizontal, margin)
        .padding(.top, max(26, min(72, size.height * 0.075)))
        .padding(.bottom, 24)
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: now) {
        case 5..<9: return "早上好"
        case 9..<12: return "上午好"
        case 12..<14: return "中午好"
        case 14..<18: return "下午好"
        case 18..<23: return "晚上好"
        default: return "夜深了"
        }
    }

    private var status: String {
        guard model.libraryLoaded else { return "正在打开文献库…" }
        guard !model.papers.isEmpty else { return "粘贴 arXiv 链接，自动下载、翻译成中文 PDF，并用 Codex 精读" }
        let reading = model.papers.filter { $0.status == .reading }.count, unread = model.papers.filter { $0.status == .unread }.count
        let week = model.papers.filter { ($0.lastOpenedAt ?? .distantPast) > now.addingTimeInterval(-7 * 86400) }.count
        return ["文献库 \(model.papers.count) 篇", reading > 0 ? "在读 \(reading)" : nil, unread > 0 ? "待读 \(unread)" : nil, week > 0 ? "近七天翻开过 \(week) 篇" : nil]
            .compactMap { $0 }.joined(separator: "　")
    }

    private var importBar: some View {
        HStack(spacing: 9) {
            Image(systemName: "link").foregroundStyle(.secondary)
            TextField("arXiv 链接、论文网页或 PDF 链接", text: $input)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .onSubmit(add)
            Button("添加", action: add)
                .buttonStyle(.borderedProminent)
                .disabled(!AppModel.canAddLink(input))
        }
        .padding(.leading, 15).padding(.trailing, 9).padding(.vertical, 9)
        .modifier(Vellum(radius: 13, strong: true))
    }

    private func shelf(_ recent: [Paper], wide: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("继续阅读").font(.title(15))
                Spacer()
                if wide >= 520 { Text("⌘K 查找全部论文和正文").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.72)) }
            }
            .modifier(Halo())
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: wide < 520 ? 1 : 2), spacing: 12) {
                ForEach(recent) { p in ContinueCard(paper: p) }
            }
        }
    }

    private var features: some View {
        HStack(alignment: .top, spacing: 12) {
            feature("arrow.down.doc", "自动下载", "PDF + LaTeX 源码")
            feature("character.book.closed.zh", "中文 PDF", "翻译源码后重新编译")
            feature("sparkles", "AI 精读", "创新点、方法、实验")
            feature("bubble.left.and.text.bubble.right", "论文对话", "选模型与思考强度")
        }
        .frame(maxWidth: 600)
    }

    private func feature(_ symbol: String, _ title: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(systemName: symbol).font(.system(size: 17)).foregroundStyle(Palette.accent).frame(height: 24)
            Text(title).font(.title(13))
            Text(sub).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .modifier(Vellum(radius: 11))
    }

    /// 上次打开的标签在前，然后是最近读过的（原文没下载好的不算）
    private var recentPapers: [Paper] {
        func byDate(_ l: [Paper]) -> [Paper] { l.sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) } }
        let open = Set(model.tabs.open)
        let read = model.papers.filter { $0.lastOpenedAt != nil && $0.status != .finished }
        return Array((byDate(read.filter { open.contains($0.id) }) + byDate(read.filter { !open.contains($0.id) })).lazy
            .filter { model.hasOriginal($0.id) }.prefix(4))
    }

    private func add() {
        guard AppModel.canAddLink(input) else { return }
        model.addLink(input)
        input = ""
    }
}

/// 画上的半透明纸片。不用毛玻璃：下面的雾一直在动，实时模糊很费电
struct Vellum: ViewModifier {
    var radius: CGFloat = 12
    var strong = false
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        content
            .background((dark ? Color(hex: "#181D2A") : Color(hex: "#FFFDF8")).opacity(strong ? (dark ? 0.86 : 0.93) : (dark ? 0.74 : 0.86)), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder((dark ? Color.white : Color(hex: "#4A3B22")).opacity(dark ? 0.13 : 0.13), lineWidth: 0.6))
            .shadow(color: .black.opacity(dark ? 0.25 : 0.07), radius: strong ? 12 : 8, y: 3)
    }
}

/// 写在画上的字，四周晕开一点底色，压在山上也看得清
struct Halo: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let c = scheme == .dark ? Color(hex: "#0B1322") : Color(hex: "#FFF8EE")
        content.shadow(color: c.opacity(0.95), radius: 2).shadow(color: c.opacity(0.75), radius: 7)
    }
}

/// 竖排的诗句，末尾盖一方小印
struct VerseColumn: View {
    let hour: InkHour

    var body: some View {
        let v = hour.verse
        HStack(alignment: .top, spacing: 11) {
            VStack(spacing: 10) {
                line(v.lines[1])
                Text(v.from.map(String.init).joined(separator: "\n"))
                    .font(.title(9.5, .bold))
                    .lineSpacing(0)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color(hex: "#FBF3E6"))
                    .padding(.horizontal, 3.5).padding(.vertical, 3)
                    .background(Color(hex: "#B7392A"), in: RoundedRectangle(cornerRadius: 2))
            }
            .padding(.top, 30)
            line(v.lines[0])
        }
        .fixedSize()
        .opacity(0.84)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(v.lines.joined(separator: "，") + "。" + v.from)
    }

    private func line(_ s: String) -> some View {
        VStack(spacing: 4) { ForEach(Array(s.enumerated()), id: \.offset) { Text(String($0.element)).font(.title(16.5, .medium)) } }
    }
}

/// 一篇最近在读的论文：封面、标题、进度
struct ContinueCard: View {
    @Environment(AppModel.self) private var model
    let paper: Paper
    @State private var hover = false
    @State private var probe = FrameProbe()

    var body: some View {
        let progress = min(1, max(0, paper.readProgress ?? 0))
        Button { model.openBook(paper, from: probe.frame) } label: {
            HStack(spacing: 12) {
                CoverThumb(paper: paper, width: 54)
                    .background(FrameReader(probe: probe))
                    .rotation3DEffect(.degrees(hover && Motion.isFull ? -16 : 0), axis: (x: 0, y: 1, z: 0), anchor: .leading, perspective: 0.6)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title: paper.shownTitle)
                        .font(.title(13)).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        if let v = paper.venue { VenueChip(venue: v, showNote: false).fixedSize() }
                        Text(CoverFace.byline(paper)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    HStack(spacing: 8) {
                        InkProgress(value: progress).frame(height: 3)
                        Text(paper.readProgress == nil ? "刚打开" : "\(Int((progress * 100).rounded()))%").font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.secondary)
                        if let d = paper.lastOpenedAt { Text(d.relativeString).font(.system(size: 10.5)).foregroundStyle(.secondary).fixedSize() }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .modifier(Vellum(radius: 12, strong: hover))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .offset(y: hover && Motion.isFull ? -2 : 0)
        .animation(Motion.quick, value: hover)
        .onHover { hover = $0 }
        .contextMenu { PaperContextMenu(ids: [paper.id]) }
        .help(paper.displayTitle)
    }
}

/// 小封面：只有画，没有题签
struct CoverThumb: View {
    @Environment(AppModel.self) private var model
    let paper: Paper
    let width: CGFloat
    @State private var art: CGImage?

    var body: some View {
        let source = model.coverSource(paper), shape = CoverFace.shape(width / 120)
        ZStack {
            if let i = CoverStore.shared.cached(source, 240) ?? art { Image(decorative: i, scale: 2).resizable() } else { Rectangle().fill(.quaternary) }
        }
        .frame(width: width, height: width * 4 / 3)
        .clipShape(shape)
        .overlay(shape.stroke(.black.opacity(0.10), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.24), radius: 3, x: 1, y: 2)
        .task(id: source) { art = await CoverStore.shared.image(source, 240) }
    }
}

/// 一道墨线的进度
struct InkProgress: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            Capsule().fill(.primary.opacity(0.10))
            Capsule().fill(Palette.accent).frame(width: max(value > 0 ? 3 : 0, g.size.width * value))
        }
        .animation(Motion.appear, value: value)
        .accessibilityValue("\(Int(value * 100))%")
    }
}

/// 环境检查：都正常时只占一行，点开看详情；有问题时直接展开
struct StatusLine: View {
    @Environment(AppModel.self) private var model
    @State private var open = false

    /// nil：还在检查
    private var fine: Bool? {
        if model.codexState == .checking || (model.toolchain.hasAny && model.cjkReport == nil) { return nil }
        return model.codexState.isReady && model.toolchain.hasAny && model.cjkReport?.ok == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if fine != false {
                Button { withAnimation(Motion.glide) { open.toggle() } } label: {
                    HStack(spacing: 6) {
                        Circle().fill(fine == nil ? Color.secondary : .green).frame(width: 6, height: 6)
                        Text(fine == nil ? "正在检查 Codex 和 TeX…" : "Codex、TeX、中文排版都正常").font(.system(size: 11.5))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).rotationEffect(.degrees(open ? 180 : 0))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .modifier(Vellum(radius: 9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if fine == false || open {
                StatusChecklist()
                    .modifier(Vellum(radius: 12, strong: true))
                    .frame(maxWidth: 520)
                    .transition(.opacity.combined(with: .offset(y: -6)))
            }
        }
    }
}
