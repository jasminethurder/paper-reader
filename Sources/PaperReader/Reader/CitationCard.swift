import SwiftUI
import PaperCore

/// 引用卡片上的操作，由阅读区提供
@MainActor
struct CitationActions {
    /// 文献库里有没有这一篇
    var find: (PDFReferenceEntry) -> Paper?
    var open: (Paper) -> Void
    /// 有 arXiv 编号：直接加入
    var add: (PDFReferenceEntry) -> Void
    /// 没有编号：用标题搜索，由用户挑选
    var search: (PDFReferenceEntry) -> Void
}

/// 鼠标停在引用上时显示被引的文献
struct CitationCard: View {
    let entry: PDFReferenceEntry
    let actions: CitationActions
    var onJump: () -> Void
    var onClose: () -> Void
    @State private var added = false

    var body: some View {
        let mine = actions.find(entry)
        VStack(alignment: .leading, spacing: 8) {
            if let t = entry.title {
                Text(t).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                if let zh = mine?.titleZh, !zh.isEmpty { Text(zh).font(.system(size: 12)).foregroundStyle(.secondary) }
            }
            Text(entry.text.count > 420 ? String(entry.text.prefix(240)) + " … " + String(entry.text.suffix(150)) : entry.text)
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let t = mine?.tldr, !t.isEmpty {
                Text(t).font(.system(size: 11.5)).lineLimit(3)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            }
            HStack(spacing: 6) {
                if let mine {
                    Button { onClose(); actions.open(mine) } label: { Label("已在文献库，打开", systemImage: "books.vertical") }
                        .buttonStyle(.borderedProminent)
                } else if let id = entry.arxivId {
                    Button { added = true; actions.add(entry) } label: {
                        Label(added ? "已加入" : "加入文献库", systemImage: added ? "checkmark" : "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(added)
                    .help("下载 arXiv:\(id)，留在当前论文继续读")
                } else if entry.title != nil {
                    Button { onClose(); actions.search(entry) } label: { Label("在 arXiv 找这篇…", systemImage: "magnifyingglass") }
                }
                Spacer(minLength: 0)
                Button { copyToPasteboard(entry.text) } label: { Image(systemName: "doc.on.doc") }.help("复制这条参考文献")
                if let doi = entry.doi, let u = URL(string: "https://doi.org/" + doi) {
                    Button { NSWorkspace.shared.open(u) } label: { Image(systemName: "safari") }.help("在浏览器中打开 DOI")
                }
                Button("跳到参考文献", action: onJump).help("跳转后可按 ⌘[ 返回")
            }
            .controlSize(.small)
        }
        .padding(13)
        .frame(width: 400, alignment: .leading)
    }
}

/// 装在弹窗里的容器：鼠标移出时关闭
final class CitationCardHost: NSView {
    var onExit: (() -> Void)?
    private let host: NSHostingView<CitationCard>

    init(entry: PDFReferenceEntry, actions: CitationActions, onJump: @escaping () -> Void, onClose: @escaping () -> Void) {
        host = NSHostingView(rootView: CitationCard(entry: entry, actions: actions, onJump: onJump, onClose: onClose))
        super.init(frame: .zero)
        let size = host.fittingSize
        frame = NSRect(origin: .zero, size: size)
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var fittingSize: NSSize { host.fittingSize }
    override func mouseExited(with event: NSEvent) { onExit?() }
}
