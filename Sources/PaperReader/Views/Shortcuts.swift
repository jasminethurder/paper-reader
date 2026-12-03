import SwiftUI
import AppKit

/// 快捷键一览（⌘/）
struct ShortcutsView: View {
    struct Group: Identifiable {
        var id: String { title }
        var title: String
        var rows: [(String, String)]
    }

    static let groups: [Group] = [
        Group(title: "查找与打开", rows: [
            ("⌘K", "快速查找：论文、文件夹、操作、全文"),
            ("⌥⌘1 – ⌥⌘3", "案头 / 书架 / 星图"),
            ("⌃⇥  ⌃⇧⇥", "下一个 / 上一个标签"),
            ("⌘W  ⇧⌘W", "关闭标签（只剩一个时关窗口） / 关闭窗口"),
            ("⌥⌘O", "在新窗口中打开"),
            ("⌘N", "添加论文"),
            ("⇧⌘V", "从剪贴板添加链接"),
            ("⌘O", "导入本地文件"),
        ]),
        Group(title: "阅读", rows: [
            ("⌘1 – ⌘6", "切换阅读模式"),
            ("空格  ⇧空格", "向下 / 向上翻一屏"),
            ("J  K", "小步滚动"),
            ("⌘L", "跳到指定页"),
            ("⌘[  ⌘]", "返回 / 前进"),
            ("⌥⌘T", "目录与缩略图"),
            ("⌘F", "查找（跨行也能找到）"),
            ("⌘G  ⇧⌘G", "下一个 / 上一个结果"),
            ("⌘+  ⌘-  ⌘0", "放大 / 缩小 / 适合宽度"),
            ("⌥ 点击段落", "就地看这一段的译文或原文"),
            ("⇧⌘F", "专注阅读"),
        ]),
        Group(title: "选中文字后（工具条出现时）", rows: [
            ("1 – 5", "用对应颜色高亮"),
            ("U", "下划线"),
            ("T", "翻译"),
            ("E", "解释"),
            ("A", "问 Codex"),
            ("N", "加入笔记"),
            ("C", "复制（合并断行）"),
            ("V", "看这一段的译文或原文"),
            ("esc", "取消选择"),
            ("⇧⌘H  ⇧⌘Y", "高亮 / 翻译（随时可用）"),
            ("⌘Z  ⇧⌘Z", "撤销 / 重做标注"),
        ]),
        Group(title: "论文", rows: [
            ("⇧⌘T", "翻译为中文"),
            ("⇧⌘S", "AI 精读总结"),
            ("⌥⌘I", "显示 / 隐藏 AI 面板"),
            ("⇧⌘C", "复制引用（GB/T 7714）"),
            ("⌘D", "收藏 / 取消收藏"),
            ("⇧⌘R", "在 Finder 中显示"),
            ("⌘,", "设置"),
            ("⌘/", "这张表"),
        ]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("快捷键").font(.system(size: 17, weight: .semibold))
                Spacer()
                Text("esc 关闭").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 28) {
                column([Self.groups[0], Self.groups[3]])
                column([Self.groups[1]])
                column([Self.groups[2]])
            }
        }
        .padding(22)
        .fixedSize()
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
    }

    private func column(_ groups: [Group]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(groups) { g in
                VStack(alignment: .leading, spacing: 6) {
                    Text(g.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.accent)
                    ForEach(g.rows, id: \.0) { r in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(r.0).font(.system(size: 12, weight: .medium).monospacedDigit()).frame(width: 92, alignment: .leading)
                            Text(r.1).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
        }
    }
}

@MainActor
enum ShortcutsPanel {
    private(set) static var panel: FloatingPanel?

    static func show() {
        if let p = panel { p.close(); return }
        let host = NSApp.keyWindow ?? NSApp.mainWindow
        let view = NSHostingView(rootView: ShortcutsView())
        let p = FloatingPanel(size: view.fittingSize, content: view)
        p.onClose = { panel = nil }
        panel = p
        p.show(over: host)
    }
}
