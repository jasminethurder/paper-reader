import SwiftUI
import PaperCore

/// 朱文小印：会议 / 期刊。列表里用
struct VenueChip: View {
    let venue: Venue
    var showNote = true

    var body: some View {
        HStack(spacing: 4) {
            if let c = venue.ccf { CCFMark(level: c) }
            Text(venue.label).font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
            if showNote, let n = venue.note { Text(n).font(.system(size: 9.5, weight: .medium)).opacity(0.85).lineLimit(1) }
        }
        .foregroundStyle(Palette.seal)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(Palette.seal.opacity(0.09), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Palette.seal.opacity(0.35), lineWidth: 0.6))
        .help(tip)
        .accessibilityLabel(tip)
    }

    private var tip: String {
        var s = [venue.fullLabel, venue.name == venue.short ? nil : venue.name].compactMap { $0 }
        s.append(venue.ccf.map { "CCF \($0) 类（第七版目录，2026）" } ?? "")
        s.append("来源：\(venue.source.label)")
        return s.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// CCF 等级的小方章：A 最浓，C 最淡
struct CCFMark: View {
    let level: String
    var size: CGFloat = 12

    var body: some View {
        Text(level)
            .font(.system(size: size * 0.7, weight: .heavy))
            .foregroundStyle(level == "C" ? Palette.seal : Palette.paper)
            .frame(width: size, height: size)
            .background(Palette.seal.opacity(level == "A" ? 1 : level == "B" ? 0.68 : 0.16), in: RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
    }
}

/// 白文方印：封面和信息面板用。边缘有一点残破，像真的盖出来的
struct SealStamp: View {
    let top: String
    var bottom: String?
    var size: CGFloat = 46

    init(venue: Venue, size: CGFloat = 46) {
        // 太长的名字（没有通用简称的期刊）取首字母
        let s = venue.short
        top = s.count <= 9 ? s : String(s.split { !$0.isLetter }.compactMap(\.first).filter(\.isUppercase).prefix(6))
        bottom = venue.year.map(String.init)
        self.size = size
    }

    init(_ top: String, _ bottom: String? = nil, size: CGFloat = 46) {
        self.top = top
        self.bottom = bottom
        self.size = size
    }

    private static let red = Color(hex: "#B7392A"), white = Color(hex: "#FBF3E6")

    var body: some View {
        VStack(spacing: 0) {
            Text(top)
                .font(.system(size: size * (top.count > 5 ? 0.24 : 0.30), weight: .heavy, design: .serif))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if let bottom { Text(bottom).font(.system(size: size * 0.24, weight: .semibold, design: .serif).monospacedDigit()) }
        }
        .foregroundStyle(Self.white)
        .padding(.horizontal, size * 0.11)
        .frame(width: size, height: size)
        .background {
            RoundedRectangle(cornerRadius: size * 0.10, style: .continuous).fill(Self.red)
            RoundedRectangle(cornerRadius: size * 0.06, style: .continuous).strokeBorder(Self.white.opacity(0.75), lineWidth: max(0.6, size * 0.022)).padding(size * 0.065)
        }
        .mask { Worn(seed: InkRandom.seed(top + (bottom ?? ""))) }
        .accessibilityLabel([top, bottom].compactMap { $0 }.joined(separator: " "))
    }

    /// 缺几个小口
    private struct Worn: View {
        let seed: UInt64
        var body: some View {
            Canvas { g, size in
                g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
                g.blendMode = .destinationOut
                var r = InkRandom(seed)
                for _ in 0..<26 {
                    let edge = r.below(4), t = r.unit(), d = size.width * r.range(0.008, 0.030)
                    let p: CGPoint
                    switch edge {
                    case 0: p = CGPoint(x: t * size.width, y: 0)
                    case 1: p = CGPoint(x: t * size.width, y: size.height)
                    case 2: p = CGPoint(x: 0, y: t * size.height)
                    default: p = CGPoint(x: size.width, y: t * size.height)
                    }
                    g.fill(Path(ellipseIn: CGRect(x: p.x - d, y: p.y - d, width: d * 2, height: d * 2)), with: .color(.black))
                }
                for _ in 0..<18 {
                    let d = size.width * r.range(0.004, 0.012)
                    g.fill(Path(ellipseIn: CGRect(x: r.unit() * size.width, y: r.unit() * size.height, width: d * 2, height: d * 1.4)), with: .color(.black.opacity(0.75)))
                }
            }
        }
    }
}

/// 出现时盖下去
struct StampIn: ViewModifier {
    var delay: Double = 0
    @State private var down = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(down || !Motion.isFull ? 1 : 1.9)
            .rotationEffect(.degrees(down || !Motion.isFull ? -3 : 7))
            .opacity(down ? 1 : 0)
            .onAppear { withAnimation(Motion.stamp?.delay(Motion.isFull ? delay : 0)) { down = true } }
    }
}
