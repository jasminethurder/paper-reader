import SwiftUI
import AppKit
import PaperCore

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        let r, g, b: Double
        if s.count == 6 {
            r = Double((v >> 16) & 0xFF) / 255
            g = Double((v >> 8) & 0xFF) / 255
            b = Double(v & 0xFF) / 255
        } else {
            r = 0.36; g = 0.49; b = 0.98
        }
        self.init(red: r, green: g, blue: b)
    }
}

extension NSColor {
    convenience init(hex: String, alpha: CGFloat = 1) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        self.init(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: alpha)
    }

    var hexString: String {
        guard let c = usingColorSpace(.sRGB) else { return "#FFD84D" }
        return String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}

/// 界面风格
enum Look: String, Codable, CaseIterable, Identifiable {
    /// 暖白纸面、黛蓝、朱砂
    case ink
    /// 系统底色、原来的蓝色
    case classic
    var id: String { rawValue }
    var label: String { self == .ink ? "纸墨" : "系统原色" }

    /// 当前风格（AppModel 负责同步；切换时主窗口会重建一次）
    nonisolated(unsafe) static var current: Look = .ink
    static var isInk: Bool { current == .ink }
}

extension Color {
    /// 明暗外观各用一个颜色
    init(light: String, dark: String) {
        let l = NSColor(hex: light), d = NSColor(hex: dark)
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l })
    }
}

enum Palette {
    static let collectionColors = ["#5B7CFA", "#8E6CF0", "#E5609B", "#F0805A", "#F2B43C", "#4CBF7A", "#2EB5C9", "#7C8A9E"]
    private static let inkAccent = Color(light: "#35548F", dark: "#94ADE8"), classicAccent = Color(hex: "#5B7CFA")
    private static let inkTint = Color(light: "#35548F", dark: "#4E6DB4")
    private static let inkPaper = Color(light: "#FBF8F1", dark: "#1D1C1B"), inkDesk = Color(light: "#F2EDE2", dark: "#171615")
    private static let inkCard = Color(light: "#FFFDF8", dark: "#272523")

    /// 强调色（文字、图标）
    static var accent: Color { Look.isInk ? inkAccent : classicAccent }
    /// 强调色（按钮底色，上面是白字）
    static var tint: Color { Look.isInk ? inkTint : classicAccent }
    /// 印章的朱砂色
    static let seal = Color(light: "#B23A2B", dark: "#E2735F")
    /// 内容区底色：列表、侧面板
    static var paper: Color { Look.isInk ? inkPaper : Color(nsColor: .textBackgroundColor) }
    /// 案头底色：书架、星图
    static var desk: Color { Look.isInk ? inkDesk : Color(nsColor: .underPageBackgroundColor).opacity(0.35) }
    /// PDF 四周，比案头再深一点，纸页才浮得起来
    static var around: NSColor { Look.isInk ? inkAround : .underPageBackgroundColor }
    private static let inkAround = NSColor(Color(light: "#E9E3D6", dark: "#131211"))
    /// 阅读区里的面板、标签栏和工具条；系统原色时用系统自己的材质
    static var pane: AnyShapeStyle { Look.isInk ? AnyShapeStyle(inkPaper) : AnyShapeStyle(.background) }
    static var bar: AnyShapeStyle { Look.isInk ? AnyShapeStyle(inkPaper) : AnyShapeStyle(.bar) }
    /// 卡片
    static var card: Color { Look.isInk ? inkCard : Color(nsColor: .controlBackgroundColor) }
    /// 浮在书架和星图上的小条、卡片：纸墨用纸色；毛玻璃会透出下面封面的颜色，在窗口圆角旁边还会缺一小块
    static var slip: AnyShapeStyle { Look.isInk ? AnyShapeStyle(inkCard) : AnyShapeStyle(.regularMaterial) }

    static let tagColors = ["#5B7CFA", "#8E6CF0", "#E5609B", "#F0805A", "#E0A526", "#3FAF6C", "#2EA6B9"]

    static func tagColor(_ tag: String, custom: [String: String]) -> Color {
        if let c = custom[tag] { return Color(hex: c) }
        var h: UInt64 = 5381
        for b in tag.utf8 { h = (h &* 33) &+ UInt64(b) }
        return Color(hex: tagColors[Int(h % UInt64(tagColors.count))])
    }

    static let collectionIcons = ["folder", "books.vertical", "brain", "cpu", "atom", "function", "eye", "text.bubble", "waveform", "chart.xyaxis.line", "star", "bookmark", "flask", "graduationcap", "lightbulb", "puzzlepiece"]
}

extension Font {
    /// 标题用的衬线字体：西文 New York，中文宋体
    static func title(_ size: CGFloat, _ weight: NSFont.Weight = .semibold) -> Font { Font(NSFont.paperTitle(size, weight)) }
}

extension NSFont {
    static func paperTitle(_ size: CGFloat, _ weight: NSFont.Weight = .semibold) -> NSFont {
        let sans = NSFont.systemFont(ofSize: size, weight: weight)
        guard Look.isInk, let d = sans.fontDescriptor.withDesign(.serif) else { return sans }
        let bold = weight.rawValue >= NSFont.Weight.semibold.rawValue
        // π₀ 的下标 New York 里没有，宋体的又占一整个字宽，所以先找 Georgia
        let names = [bold ? "Georgia-Bold" : "Georgia", bold ? (size >= 17 ? "STSongti-SC-Black" : "STSongti-SC-Bold") : "STSongti-SC-Regular"]
        return NSFont(descriptor: d.addingAttributes([.cascadeList: names.map { NSFontDescriptor(fontAttributes: [.name: $0]) }]), size: size) ?? sans
    }
}

extension Text {
    /// 论文标题。宋体的标点后面会多空出半个字，这里收回来（只动标点，西文的字距不变）
    init(title s: String) {
        guard s.contains(where: Self.marks.contains) else { self.init(verbatim: s); return }
        var a = AttributedString(s), i = a.startIndex
        while i < a.endIndex {
            let j = a.index(afterCharacter: i)
            if Self.marks.contains(a.characters[i]) { a[i..<j].kern = 0.01 }
            i = j
        }
        self.init(a)
    }

    private static let marks: Set<Character> = ["：", "，", "。", "；", "！", "？", "、"]
}

extension Paper {
    /// 有中文标题就用中文标题
    var shownTitle: String { titleZh.flatMap { $0.isEmpty ? nil : $0 } ?? displayTitle }
}

struct Chip: View {
    var text: String
    var color: Color = .secondary
    var symbol: String? = nil
    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)) }
            Text(text).font(.system(size: 10.5, weight: .medium))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .foregroundStyle(color)
        .background(color.opacity(0.12), in: Capsule())
    }
}

struct SectionHeader: View {
    var title: String
    var symbol: String? = nil
    var body: some View {
        HStack(spacing: 6) {
            // 一点朱砂，像批注用的圈点
            if Look.isInk { RoundedRectangle(cornerRadius: 1).fill(Palette.seal).frame(width: 2.5, height: 10) }
            if let symbol { Image(systemName: symbol).foregroundStyle(.secondary) }
            Text(title).font(Look.isInk ? .title(12.5) : .system(size: 11, weight: .semibold)).foregroundStyle(Look.isInk ? .primary : .secondary).textCase(.uppercase)
            Spacer()
        }
    }
}

/// 卡片背景
struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(12)
            .background(Palette.card.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }
}

extension Date {
    var shortString: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: self)
    }

    var relativeString: String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .short
        return f.localizedString(for: self, relativeTo: Date())
    }
}

/// 复制到剪贴板
func copyToPasteboard(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}
