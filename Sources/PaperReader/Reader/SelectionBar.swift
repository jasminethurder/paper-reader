import SwiftUI
import PaperCore

/// 选中文字后出现在旁边的工具条：高亮、下划线、翻译、解释、提问、笔记、看译文、复制
struct SelectionBar: View {
    let ctl: PDFController
    /// 当前这份是译文（“看原文”）还是原文（“看译文”）
    let translated: Bool

    /// 工具条显示时的单键
    static func action(for key: String, canPeek: Bool) -> SelectionAction? {
        if let n = Int(key), (1...HighlightColor.all.count).contains(n) { return .highlight(HighlightColor.all[n - 1].hex) }
        switch key {
        case "u": return .underline(Self.underlineHex)
        case "t": return .translate
        case "e": return .explain
        case "a": return .ask
        case "n": return .note
        case "c": return .copy
        case "v": return canPeek ? .peek : nil
        default: return nil
        }
    }

    static let underlineHex = "#E5609B"
    static let colorNames = ["黄色", "绿色", "蓝色", "粉色", "紫色"]

    var body: some View {
        HStack(spacing: 5) {
            HighlightDots { ctl.apply(.highlight($0)) }
            icon("underline", "下划线（U）", .underline(Self.underlineHex))
            Divider().frame(height: 16)
            word("翻译", "翻译（T）", .translate)
            word("解释", "解释（E）", .explain)
            word("提问", "就这段文字问 Codex（A）", .ask)
            if ctl.canPeek {
                word(translated ? "看原文" : "看译文", translated ? "看这一段的原文（V）" : "看这一段已有的译文，不调用模型（V）", .peek)
            }
            Divider().frame(height: 16)
            icon("note.text.badge.plus", "加入笔记（N）", .note)
            icon("doc.on.doc", "复制（C），去掉断行和连字符", .copy)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .fixedSize()
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
    }

    private func word(_ title: String, _ help: String, _ action: SelectionAction) -> some View {
        Button(title) { ctl.apply(action) }
            .buttonStyle(BarButtonStyle())
            .font(.system(size: 12))
            .help(help)
    }

    private func icon(_ symbol: String, _ help: String, _ action: SelectionAction) -> some View {
        Button { ctl.apply(action) } label: { Image(systemName: symbol).font(.system(size: 12)).frame(width: 16) }
            .buttonStyle(BarButtonStyle())
            .help(help)
    }
}

struct BarButtonStyle: ButtonStyle {
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 5)
            .frame(height: 22)
            .background(Color.primary.opacity(configuration.isPressed ? 0.14 : (hover ? 0.08 : 0)), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
    }
}

/// 五种高亮颜色
struct HighlightDots: View {
    var onPick: (String) -> Void
    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(HighlightColor.all.enumerated()), id: \.element.hex) { i, c in
                Button { onPick(c.hex) } label: {
                    Circle().fill(Color(hex: c.hex)).frame(width: 15, height: 15)
                        .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 1))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("高亮：\(SelectionBar.colorNames[i])（\(i + 1)）")
            }
        }
    }
}

/// 工具条放在选中文字的上方，放不下时放到下方；文字滚出视野时隐藏
struct SelectionBarOverlay: View {
    let ctl: PDFController
    let translated: Bool
    @State private var size = CGSize(width: 420, height: 32)

    var body: some View {
        if let r = ctl.selectionAnchor {
            GeometryReader { geo in
                if r.maxY > 0, r.minY < geo.size.height {
                    let above = r.minY - size.height - 8
                    let y = above >= 6 ? above : min(r.maxY + 8, geo.size.height - size.height - 6)
                    let x = min(max(6, r.midX - size.width / 2), max(6, geo.size.width - size.width - 6))
                    SelectionBar(ctl: ctl, translated: translated)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                        .offset(x: x, y: max(6, y))
                }
            }
            .transition(.opacity)
        }
    }
}
