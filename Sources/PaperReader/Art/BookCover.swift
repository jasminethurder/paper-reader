import PDFKit
import PaperCore
import SwiftUI

/// 封面图片：在后台画，画好的留在内存里
@MainActor
final class CoverStore {
    static let shared = CoverStore()

    enum Source: Hashable, Sendable {
        case art(CoverSpec)
        case page(URL)
    }
    private final class Box { let image: CGImage; init(_ i: CGImage) { image = i } }
    private let cache = NSCache<NSString, Box>()

    init() { cache.totalCostLimit = 200 << 20 }

    /// 只用三种尺寸，拖动大小时不用每一步都重画
    static func pixels(for width: CGFloat) -> Int { width <= 100 ? 240 : width <= 170 ? 380 : 600 }

    private func key(_ s: Source, _ px: Int) -> NSString {
        switch s {
        case .art(let a): return "\(a.style.rawValue)/\(a.palette)/\(a.seed)/\(px)" as NSString
        case .page(let u): return "\(u.path)/\(px)" as NSString
        }
    }

    func cached(_ s: Source, _ px: Int) -> CGImage? { cache.object(forKey: key(s, px))?.image }

    func image(_ s: Source, _ px: Int) async -> CGImage? {
        if let i = cached(s, px) { return i }
        let made = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            if Task.isCancelled { return nil }
            switch s {
            case .art(let a): return CoverArt.image(a, width: px)
            case .page(let u): return Self.firstPage(u, px)
            }
        }.value
        if let made { cache.setObject(Box(made), forKey: key(s, px), cost: made.bytesPerRow * made.height) }
        return made
    }

    /// 论文首页，按 3:4 裁切（保留上方的标题）
    nonisolated private static func firstPage(_ url: URL, _ px: Int) -> CGImage? {
        guard LibraryTextSearch.isLocal(url), let page = CGPDFDocument(url as CFURL)?.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox), h = px * 4 / 3
        guard box.width > 10, box.height > 10, let c = CGContext.ink(px, h) else { return nil }
        c.setFillColor(CGColor(gray: 1, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: px, height: h))
        let turned = page.rotationAngle % 180 != 0
        let w = turned ? box.height : box.width, ph = turned ? box.width : box.height
        let k = max(CGFloat(px) / w, CGFloat(h) / ph)
        // 上边对齐，左右居中
        c.translateBy(x: (CGFloat(px) - w * k) / 2, y: CGFloat(h) - ph * k)
        c.scaleBy(x: k, y: k)
        c.interpolationQuality = .high
        c.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: w, height: ph), rotate: 0, preserveAspectRatio: true))
        c.drawPDFPage(page)
        return c.makeImage()
    }
}

extension AppModel {
    /// 这篇论文用哪种封面：自动生成的书衣，或论文首页（选了首页但没有 PDF 时仍用书衣）
    func coverSource(_ p: Paper) -> CoverStore.Source {
        let page = p.coverVariant.map { $0 < 0 } ?? settings.pageCovers
        return page && hasOriginal(p.id) ? .page(files(p.id).originalPDF) : .art(CoverSpec(p))
    }

    func rerollCover(_ id: String) { update(id) { $0.coverVariant = max(0, $0.coverVariant ?? 0) + 1 } }
}

/// 一张封面：画、题签、印章
struct CoverFace: View {
    let paper: Paper
    let source: CoverStore.Source
    let art: CGImage?
    let width: CGFloat

    private static let slip = Color(hex: "#F8F2E5"), ink = Color(hex: "#2B2823")
    private var isPage: Bool { if case .page = source { return true } else { return false } }
    private var k: CGFloat { width / 180 }

    var body: some View {
        ZStack(alignment: .bottom) {
            if let art {
                Image(decorative: art, scale: 2).resizable()
            } else {
                placeholder
            }
            if !isPage { label }
        }
        .frame(width: width, height: width * 4 / 3)
        .overlay(alignment: .topTrailing) {
            if let v = paper.venue { SealStamp(venue: v, size: 30 * k).padding(isPage ? 6 * k : 10 * k) }
        }
        .clipShape(Self.shape(k))
        .overlay { Self.shape(k).stroke(.black.opacity(isPage ? 0.14 : 0.10), lineWidth: 0.5) }
    }

    /// 书脊一侧是直角，翻口一侧略圆
    static func shape(_ k: CGFloat) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 2 * k, bottomLeadingRadius: 2 * k, bottomTrailingRadius: 5 * k, topTrailingRadius: 5 * k)
    }

    @ViewBuilder
    private var placeholder: some View {
        if case .art(let s) = source {
            let c = inkColor(s.colors.paper)
            Rectangle().fill(Color(cgColor: c))
        } else {
            Rectangle().fill(.white)
        }
    }

    private var label: some View {
        let t = Self.titleParts(paper)
        return VStack(alignment: .leading, spacing: 4 * k) {
            Text(title: t.main)
                .font(Self.serif((t.sub != nil && t.main.count < 12 ? 16 : 13) * k, .semibold, "STSongti-SC-Black"))
                .lineSpacing(1.5 * k).lineLimit(3)
            if let s = t.sub {
                Text(title: s).font(Self.serif(10.5 * k, .medium, "STSongti-SC-Bold")).lineSpacing(1.5 * k).lineLimit(3).opacity(0.85)
            }
            Text(Self.byline(paper)).font(.system(size: 8.5 * k, weight: .medium, design: .serif)).opacity(0.62).lineLimit(1)
        }
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(Self.ink)
        .padding(.horizontal, 11 * k).padding(.vertical, 10 * k)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.slip)
        .overlay(Rectangle().strokeBorder(Self.ink.opacity(0.28), lineWidth: max(0.5, 0.6 * k)).padding(3.5 * k))
        .compositingGroup()
        .shadow(color: .black.opacity(0.22), radius: 1.5 * k, y: k)
        .padding(.horizontal, 12 * k).padding(.bottom, 14 * k)
    }

    /// 题签上的字：有中文用中文，冒号前后分成大小两行
    static func titleParts(_ p: Paper) -> (main: String, sub: String?) {
        let full = p.shownTitle
        let parts = full.split(maxSplits: 1, whereSeparator: { $0 == "：" || $0 == ":" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return parts.count == 2 ? (parts[0], parts[1]) : (full, nil)
    }

    static func byline(_ p: Paper) -> String {
        [p.authors.first.map { $0 + (p.authors.count > 1 ? " 等" : "") }, (p.venue?.year ?? p.year).map(String.init)].compactMap { $0 }.joined(separator: " · ")
    }

    private static func serif(_ size: CGFloat, _ weight: NSFont.Weight, _ cjk: String) -> Font {
        let sans = NSFont.systemFont(ofSize: size, weight: weight)
        guard let d = sans.fontDescriptor.withDesign(.serif) else { return Font(sans) }
        return Font(NSFont(descriptor: d.addingAttributes([.cascadeList: [NSFontDescriptor(fontAttributes: [.name: cjk])]]), size: size) ?? sans)
    }
}

/// 会自己加载图片的封面
struct CoverView: View {
    @Environment(AppModel.self) private var model
    let paper: Paper
    let width: CGFloat
    @State private var loaded: (CoverStore.Source, CGImage)?

    var body: some View {
        let source = model.coverSource(paper), px = CoverStore.pixels(for: width)
        let art = CoverStore.shared.cached(source, px) ?? loaded.flatMap { $0.0 == source ? $0.1 : nil }
        CoverFace(paper: paper, source: source, art: art, width: width)
            .task(id: TaskKey(source: source, px: px)) {
                guard CoverStore.shared.cached(source, px) == nil, let i = await CoverStore.shared.image(source, px), !Task.isCancelled else { return }
                withAnimation(Motion.level == .off ? nil : .easeOut(duration: 0.25)) { loaded = (source, i) }
            }
    }

    private struct TaskKey: Hashable { var source: CoverStore.Source; var px: Int }
}

/// 随鼠标倾斜的一本书：靠近的一角沉下去，光跟着走
struct TiltingCover: View {
    let paper: Paper
    let width: CGFloat
    @State private var at: CGPoint?

    var body: some View {
        let h = width * 4 / 3, live = Motion.isFull
        // 鼠标相对中心的位置，-1…1
        let p = at.map { CGPoint(x: ($0.x / width - 0.5) * 2, y: ($0.y / h - 0.5) * 2) } ?? .zero
        CoverView(paper: paper, width: width)
            .overlay {
                if live {
                    RadialGradient(colors: [.white.opacity(0.30), .white.opacity(0)], center: UnitPoint(x: (p.x + 1) / 2, y: (p.y + 1) / 2), startRadius: 0, endRadius: width * 0.85)
                        .blendMode(.softLight)
                        .opacity(at == nil ? 0 : 1)
                        .clipShape(CoverFace.shape(width / 180))
                        .allowsHitTesting(false)
                }
            }
            .rotation3DEffect(.degrees(live ? p.x * 7 : 0), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            .rotation3DEffect(.degrees(live ? -p.y * 5.5 : 0), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
            .scaleEffect(at != nil && live ? 1.035 : 1)
            .shadow(color: .black.opacity(at == nil ? 0.20 : 0.28), radius: at == nil ? width * 0.032 : width * 0.085, x: 1 - p.x * 3, y: at == nil ? width * 0.022 : width * 0.055)
            .onContinuousHover(perform: follow)
        #if DEMO
            .background(DemoHover { follow($0.map { .active($0) } ?? .ended) })
        #endif
    }

    private func follow(_ phase: HoverPhase) {
        switch phase {
        case .active(let q): withAnimation(Motion.isFull ? .interactiveSpring(response: 0.22, dampingFraction: 0.80) : Motion.quick) { at = q }
        case .ended: withAnimation(Motion.appear) { at = nil }
        }
    }
}
