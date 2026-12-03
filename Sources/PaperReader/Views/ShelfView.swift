import SwiftUI
import PaperCore

/// 书架：把当前列表按封面摆出来。范围、筛选、排序、分组都和左边的列表一致
struct ShelfView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("shelf.size") private var size = 148.0
    /// 刚出现时依次浮起；之后滚动出来的不再等
    @State private var settled = false
    @State private var lifted: String?

    var body: some View {
        let papers = model.visiblePapers
        let groups = model.grouping.groups(papers, index: model.index, scope: folderScope)
        let grouped = model.grouping != .none && groups.count > 1
        let order = settled ? [:] : Dictionary(papers.prefix(40).enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size, maximum: size * 1.45), spacing: size * 0.20, alignment: .top)], alignment: .leading, spacing: size * 0.20) {
                if grouped {
                    ForEach(groups) { g in
                        Section { books(g.papers, order) } header: { header(g) }
                    }
                } else {
                    books(papers, order)
                }
            }
            .padding(.horizontal, 30).padding(.top, 22).padding(.bottom, 64)
            // 换页的动画只作用在整页上，别让每本书从左上角飞过来
            .transaction(value: model.homeTab) { $0.animation = nil }
        }
        .scrollContentBackground(.hidden)
        .overlay { if papers.isEmpty, model.libraryLoaded { empty } }
        .overlay(alignment: .bottomTrailing) { sizer.padding(16) }
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { settled = true } }
    }

    private var folderScope: String? { if case .collection(let c) = model.sidebar { return c } else { return nil } }

    private func books(_ papers: [Paper], _ order: [String: Int]) -> some View {
        ForEach(papers) { p in ShelfBook(paper: p, width: size, index: order[p.id]) }
    }

    private func header(_ g: PaperGroup) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1).fill(g.colorHex.map { Color(hex: $0) } ?? Palette.seal).frame(width: 3, height: 15)
            Text(g.title).font(.title(17)).lineLimit(1)
            Text("\(g.papers.count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
            Rectangle().fill(.primary.opacity(0.10)).frame(height: 0.6)
        }
        .padding(.top, 8)
    }

    private var empty: some View {
        let narrowed = !model.searchText.isEmpty || !model.filter.isEmpty
        return ContentUnavailableView(narrowed ? "没有找到匹配的论文" : "书架还空着", systemImage: narrowed ? "magnifyingglass" : "books.vertical",
                                      description: Text(narrowed ? "试试其他关键词，或放宽筛选条件" : "添加论文后，每篇都会有一张自己的封面"))
    }

    private var sizer: some View {
        HStack(spacing: 7) {
            Image(systemName: "square.grid.3x3").font(.system(size: 10))
            Slider(value: $size, in: 104...230).controlSize(.mini).frame(width: 96)
            Image(systemName: "square.grid.2x2").font(.system(size: 12))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Palette.slip, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator.opacity(0.5), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
        .help("封面大小")
    }
}

private struct ShelfBook: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let paper: Paper
    let width: CGFloat
    /// 第几个浮起；为空时直接显示
    let index: Int?
    @State private var shown = false
    @State private var probe = FrameProbe()

    var body: some View {
        // 正在翻开的那本先从架上拿走
        let taken = model.opening?.paperId == paper.id
        let up = shown || index == nil, flat = up || !Motion.isFull
        VStack(spacing: 9) {
            Button { model.openBook(paper, from: probe.frame) } label: {
                TiltingCover(paper: paper, width: width)
                    .background(FrameReader(probe: probe))
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.98))
            .opacity(taken ? 0 : 1)
            caption.frame(width: width)
        }
        .frame(maxWidth: .infinity)
        // 只动画这三样，不动画书的位置
        .animation(Motion.appear?.delay(Motion.stagger(index ?? 0, step: 0.028, cap: 24))) {
            $0.opacity(up ? 1 : 0)
                .offset(y: flat ? 0 : 26)
                .rotation3DEffect(.degrees(flat ? 0 : 14), axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.5)
        }
        .onAppear { shown = true }
        .draggable(paper.id)
        .contextMenu {
            CoverMenu(paper: paper)
            Divider()
            PaperContextMenu(ids: [paper.id])
        }
        .help(paper.displayTitle)
        .accessibilityElement(children: .combine)
    }

    private var caption: some View {
        HStack(spacing: 5) {
            Image(systemName: paper.status.symbol).font(.system(size: 8.5))
                .foregroundStyle(paper.status == .finished ? .green : paper.status == .reading ? Palette.accent : .secondary.opacity(0.6))
            if let v = paper.readProgress, v >= 0.01, paper.status != .finished {
                InkProgress(value: min(1, v)).frame(maxWidth: 34).frame(height: 2.5)
            }
            Spacer(minLength: 0)
            if let n = paper.publication?.citations, n > 0 {
                Label(n >= 10000 ? String(format: "%.1f 万", Double(n) / 10000) : "\(n)", systemImage: "quote.opening").labelStyle(TightLabel()).help("被引 \(n) 次")
            }
            if paper.translation.status == .done { Image(systemName: "character.book.closed.zh").help("已翻译") }
            if paper.starred { Image(systemName: "star.fill").foregroundStyle(.yellow) }
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 2)
    }
}

struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2.5) {
            configuration.icon.font(.system(size: 7))
            configuration.title.monospacedDigit().lineLimit(1).fixedSize()
        }
    }
}

/// 换封面
struct CoverMenu: View {
    @Environment(AppModel.self) private var model
    let paper: Paper

    var body: some View {
        let page = paper.coverVariant.map { $0 < 0 } ?? model.settings.pageCovers
        Button("换一张封面") { withAnimation(Motion.glide) { model.rerollCover(paper.id) } }
        Button(page ? "用生成的封面" : "用论文首页作封面") { model.update(paper.id) { $0.coverVariant = page ? 0 : -1 } }
            .disabled(!page && !model.hasOriginal(paper.id))
    }
}
