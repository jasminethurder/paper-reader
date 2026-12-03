import SwiftUI
import PDFKit
import PaperCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("通用", systemImage: "gearshape") }
            AppearanceSettings().tabItem { Label("外观", systemImage: "paintbrush.pointed") }
            CodexSettings().tabItem { Label("Codex", systemImage: "cpu") }
            TranslateSettings().tabItem { Label("翻译", systemImage: "character.bubble") }
            TypesetSettings().tabItem { Label("排版", systemImage: "textformat") }
            NetworkSettings().tabItem { Label("网络", systemImage: "network") }
        }
        .frame(width: 620, height: 520)
        .environment(model)
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Section("文献库") {
                LabeledContent("位置") {
                    HStack {
                        Text(model.settings.libraryPath).font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Button("更改…") { chooseLibrary() }
                        Button("打开") { NSWorkspace.shared.open(model.settings.libraryURL) }
                    }
                }
                Text("每篇论文一个文件夹（PDF、源码、译文、笔记、标注、对话）。可以把文献库放到 iCloud Drive 或网盘中，在多台 Mac 间同步。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                if AppPaths.isPrivacyProtected(model.settings.libraryURL) {
                    Label("这个位置受 macOS 隐私保护（文稿/桌面/下载/iCloud/外置磁盘）：首次访问会弹窗请求授权，且本应用未经 Apple 签名，更新后可能需要重新授权。", systemImage: "lock.shield")
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
                if model.settings.libraryURL.standardizedFileURL != AppPaths.defaultLibraryDirectory.standardizedFileURL {
                    Button("恢复默认位置（~/PaperReader Library）") { model.settings.libraryPath = AppPaths.defaultLibraryDirectory.path }
                        .controlSize(.small)
                }
            }
            Section("添加论文时") {
                Toggle("自动翻译为中文", isOn: $model.settings.autoTranslate)
                Toggle("自动生成 AI 总结", isOn: $model.settings.autoSummarize)
                if model.settings.autoSummarize {
                    Picker("总结类型", selection: $model.settings.autoSummaryKind) {
                        Text("精炼总结（30 秒读懂）").tag("brief")
                        Text("详细精读").tag("detailed")
                        Text("两者都生成").tag("both")
                    }
                }
                Toggle("检测剪贴板中的 arXiv 链接", isOn: $model.settings.watchClipboard)
            }
            Section("会议与期刊") {
                Toggle("自动查询 arXiv 论文的发表信息和被引次数", isOn: $model.settings.lookupVenues)
                Text("先在本机从 arXiv 备注和论文首页识别；再把 arXiv 编号发给 OpenAlex，仍没有结果的较早论文把标题和第一作者发给 Crossref。本地导入的论文不会自动查询。OpenReview 只在点“重新查询”时使用。CCF 等级按第七版目录（2026）标注，正会长文以外的 Findings、Workshop、短文不标。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section("阅读") {
                Picker("默认阅读模式", selection: $model.settings.defaultReadingMode) {
                    ForEach(ReadingMode.standard) { Text($0.label).tag($0) }
                }
                Toggle("对照模式同步滚动", isOn: $model.settings.syncScroll)
                Toggle("对照模式点击段落时定位另一侧", isOn: $model.settings.clickToLocate)
                Toggle("对照模式悬停时标出两侧对应段落", isOn: $model.settings.hoverParagraph)
                Toggle("记住每篇论文上次的阅读模式", isOn: $model.settings.rememberMode)
                Toggle("在 PDF 中选中文字后显示工具条", isOn: $model.settings.selectionBar)
                Toggle("在 PDF 中选中文字后自动翻译", isOn: $model.settings.translateOnSelect)
                Picker("PDF 页面颜色", selection: Binding(get: { model.settings.pdfTheme }, set: { model.settings.pdfTheme = $0; model.settings.pdfDarkMode = $0 == .dark })) {
                    ForEach(PDFTheme.allCases) { Text($0.label).tag($0) }
                }
            }
        }
        .formStyle(.grouped)
    }

    func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        panel.message = "选择文献库文件夹（会在其中创建 papers 子目录）"
        if panel.runModal() == .OK, let u = panel.url {
            model.settings.libraryPath = u.path
        }
    }
}

struct AppearanceSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("界面") {
                Picker("风格", selection: $model.settings.look) { ForEach(Look.allCases) { Text($0.label).tag($0) } }
                    .pickerStyle(.segmented)
                Text("纸墨：暖白纸面、衬线标题、黛蓝和朱砂。系统原色：系统底色和无衬线标题。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section("动效") {
                Picker("强度", selection: $model.settings.motion) { ForEach(MotionLevel.allCases) { Text($0.label).tag($0) } }
                    .pickerStyle(.segmented)
                Text(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? "系统打开了“减弱动态效果”，最多使用“简洁”。" : "简洁：只保留很短的淡入淡出，没有环境动画。窗口看不见或切到别的应用时，环境动画会自动暂停。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section("案头与书架") {
                Picker("案头的远山", selection: $model.settings.landscape) { ForEach(LandscapeChoice.allCases) { Text($0.label).tag($0) } }
                Picker("书架封面", selection: $model.settings.pageCovers) {
                    Text("自动生成的书衣").tag(false)
                    Text("论文首页").tag(true)
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct CodexSettings: View {
    @Environment(AppModel.self) private var model
    @State private var checking = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section("连接") {
                LabeledContent("状态") {
                    HStack {
                        switch model.codexState {
                        case .ready(let v): Label("已连接 · \(v)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        case .checking: ProgressView().controlSize(.small); Text("检查中…")
                        case .missing: Label("未找到 codex", systemImage: "xmark.circle.fill").foregroundStyle(.orange)
                        case .error(let e): Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).lineLimit(3)
                        }
                        Spacer()
                        Button("重新检测") { Task { await ShellEnvironment.shared.load(force: true); await model.refreshCodex() } }
                    }
                }
                TextField("codex 路径（留空自动检测）", text: $model.settings.codexPath, prompt: Text("自动检测"))
                if let rl = model.rateLimit {
                    LabeledContent("本周期用量") {
                        HStack {
                            ProgressView(value: min(1, rl.usedPercent / 100)).frame(width: 140)
                            Text("\(Int(rl.usedPercent))%")
                            if let r = rl.resetsAt { Text("· \(r.relativeString)重置").foregroundStyle(.secondary) }
                        }
                    }
                }
                Text("本应用通过本机的 Codex CLI（使用你的 ChatGPT / Codex 订阅）调用模型。其它 Mac 上只需安装 Codex CLI 并运行 codex login 即可使用：\nnpm install -g @openai/codex && codex login")
                    .font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Section("默认模型") {
                modelPicker("对话", model: $model.settings.chatModel, effort: $model.settings.chatEffort)
                modelPicker("AI 精读", model: $model.settings.summaryModel, effort: $model.settings.summaryEffort)
                modelPicker("翻译", model: $model.settings.translateModel, effort: $model.settings.translateEffort)
                Text("翻译建议使用较低的思考强度（更快、更省额度）；对话和精读可以使用更高强度。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    func modelPicker(_ title: String, model m: Binding<String>, effort: Binding<String>) -> some View {
        let selected = model.models.first { $0.id == m.wrappedValue } ?? model.models.first(where: \.isDefault)
        let efforts = selected?.efforts.isEmpty == false ? selected!.efforts : ["low", "medium", "high"]
        return LabeledContent(title) {
            HStack {
                Picker("", selection: m) {
                    Text("Codex 默认").tag("")
                    ForEach(model.models) { Text($0.displayName).tag($0.id) }
                }
                .labelsHidden()
                .frame(width: 180)
                Picker("", selection: effort) {
                    ForEach(efforts, id: \.self) { Text("思考：" + EffortLabel.label($0)).tag($0) }
                }
                .labelsHidden()
                .frame(width: 120)
            }
        }
    }
}

struct TranslateSettings: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Section("翻译") {
                Stepper("每篇的并发数：\(model.settings.concurrency)", value: $model.settings.concurrency, in: 1...10)
                Text("一篇论文同时进行的翻译请求数。越大越快，但会更快消耗额度。一般论文约 3~6 分钟。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Stepper("同时翻译的论文：\(model.settings.maxConcurrentTranslations) 篇", value: $model.settings.maxConcurrentTranslations, in: 1...6)
                Text("批量翻译或连续添加多篇论文时，超出的会排队依次进行。可在侧边栏底部的任务中心暂停或调整顺序。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Toggle("先提取术语表，保证全文译名统一", isOn: $model.settings.useGlossary)
            }
            Section("译文风格（可选）") {
                TextEditor(text: $model.settings.translationStyle)
                    .font(.system(size: 12.5))
                    .frame(height: 90)
                Text("例如：“Transformer、token 保留英文；attention 统一译为注意力；语气更口语化一些”。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct TypesetSettings: View {
    @Environment(AppModel.self) private var model
    @State private var installing = false
    @State private var installStatus = ""
    @State private var fonts: [String] = []

    var body: some View {
        @Bindable var model = model
        Form {
            Section("TeX 环境") {
                LabeledContent("XeLaTeX") { status(model.toolchain.xelatex) }
                LabeledContent("pdfLaTeX") { status(model.toolchain.pdflatex) }
                LabeledContent("Tectonic") {
                    HStack {
                        status(model.toolchain.tectonic)
                        if model.toolchain.tectonic == nil {
                            Button(installing ? "安装中…" : "一键安装") { installTectonic() }.disabled(installing)
                        }
                    }
                }
                if !installStatus.isEmpty { Text(installStatus).font(.system(size: 11)).foregroundStyle(.secondary) }
                Picker("优先使用", selection: $model.settings.preferredEngine) {
                    ForEach(TeXEngine.allCases) { Text($0.label).tag($0) }
                }
                TextField("额外的 PATH 目录（冒号分隔）", text: $model.settings.extraPath, prompt: Text("例如 /usr/local/texlive/2025/bin/universal-darwin"))
                Text("推荐安装 MacTeX（brew install --cask mactex-no-gui）。没有 TeX 时可一键安装 Tectonic（约 30MB，首次编译会自动下载所需宏包）。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            CJKCheckSection()
            Section("中文字体") {
                fontPicker("正文（宋体）", selection: $model.settings.fontMain, auto: CJKFontSet.detectDefault().main)
                fontPicker("标题（黑体）", selection: $model.settings.fontSans, auto: CJKFontSet.detectDefault().sans)
                fontPicker("强调（楷体）", selection: $model.settings.fontItalic, auto: CJKFontSet.detectDefault().italic ?? "无")
                LabeledContent("行距") {
                    HStack {
                        Slider(value: $model.settings.lineSpread, in: 1.0...1.4, step: 0.05).frame(width: 180)
                        Text(String(format: "%.2f", model.settings.lineSpread)).monospacedDigit()
                    }
                }
                Text("修改字体或行距后，在论文的翻译菜单中选择「仅重新编译中文 PDF」即可生效，无需重新翻译。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            fonts = CJKFontSet.installedCJKFamilies()
            model.toolchain = TeXToolchain.detect()
        }
    }

    @ViewBuilder
    func status(_ path: String?) -> some View {
        if let path {
            Label(path, systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
        } else {
            Label("未安装", systemImage: "minus.circle").foregroundStyle(.secondary).font(.system(size: 11))
        }
    }

    func fontPicker(_ title: String, selection: Binding<String>, auto: String) -> some View {
        Picker(title, selection: selection) {
            Text("自动（\(auto)）").tag("")
            ForEach(fonts, id: \.self) { Text($0).tag($0) }
        }
    }

    func installTectonic() {
        installing = true
        Task {
            do {
                _ = try await TectonicInstaller.install { s in Task { @MainActor in installStatus = s } }
                model.toolchain = TeXToolchain.detect()
            } catch {
                installStatus = "安装失败：\(error.localizedDescription)"
            }
            installing = false
        }
    }
}

struct NetworkSettings: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Section("代理（用于下载 arXiv 论文）") {
                Picker("模式", selection: $model.settings.proxyMode) {
                    Text("自动（跟随终端的 HTTPS_PROXY）").tag(ProxyMode.automatic)
                    Text("跟随系统设置").tag(ProxyMode.system)
                    Text("自定义").tag(ProxyMode.custom)
                    Text("直连").tag(ProxyMode.direct)
                }
                if model.settings.proxyMode == .custom {
                    TextField("代理地址", text: $model.settings.customProxy, prompt: Text("http://127.0.0.1:7890 或 socks5://127.0.0.1:7890"))
                }
                LabeledContent("当前生效") { Text(HTTPClient.shared.effectiveProxyDescription).foregroundStyle(.secondary) }
                Text("Codex CLI 会继承你在终端（~/.zshrc）中配置的环境变量，包括代理。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}


/// 中文排版检查：宏包、字体、样张预览
struct CJKCheckSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            HStack {
                if model.cjkChecking {
                    ProgressView().controlSize(.small)
                    Text("正在编译中文样张…").foregroundStyle(.secondary)
                } else if let r = model.cjkReport {
                    if let best = r.best {
                        Label("可以正常排版中文：\(best.0.rawValue)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Label("中文排版有问题，生成的 PDF 可能出现方块", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                } else {
                    Text("检查 TeX 宏包与中文字体是否完整，并编译一段中文样张").foregroundStyle(.secondary)
                }
                Spacer()
                Button(model.cjkReport == nil ? "开始检查" : "重新检查") { Task { await model.runCJKCheck(force: true) } }
                    .disabled(model.cjkChecking)
            }
            if let r = model.cjkReport, !model.cjkChecking {
                if !r.toolchain.hasAny {
                    Text("没有检测到 TeX 引擎。").foregroundStyle(.orange)
                }
                ForEach(r.toolchain.available) { e in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: r.usable[e] != nil ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(r.usable[e] != nil ? .green : .red)
                            Text(e.label).font(.system(size: 12.5, weight: .medium))
                            Spacer()
                        }
                        if let pk = r.packages[e], !pk.isEmpty {
                            Text(pk.map { ($0.found ? "✓ " : "✗ ") + $0.file }.joined(separator: "   "))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(pk.allSatisfy(\.found) ? Color.secondary : Color.orange)
                        }
                        if let p = r.probes[e] {
                            Text("样张：" + p.summary).font(.system(size: 11)).foregroundStyle(p.ok ? Color.secondary : Color.orange)
                        }
                        if let f = r.usable[e] {
                            Text("使用字体：" + (e == .pdflatex ? "文鼎宋体 / 楷体（gbsn、gkai）" : f.summary))
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
                if let best = r.best, let pdf = r.probes[best.0]?.pdf, let img = PDFStrip.image(pdf) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("样张预览（不应出现方块）").font(.system(size: 11)).foregroundStyle(.secondary)
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .background(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                    }
                }
                let hint = CJKDoctor.fixHint(r)
                if !hint.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(hint).font(.system(size: 11)).foregroundStyle(.orange).textSelection(.enabled)
                        Button("复制修复命令") { copyToPasteboard(hint) }.controlSize(.small)
                    }
                }
            }
        } header: {
            Text("中文排版检查")
        } footer: {
            Text("翻译时也会自动做同样的检查：字体无法使用时会自动换成可用的字体（最后退回 TeX 自带的 Fandol 字体），不会再生成全是方块的 PDF。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .task { if model.cjkReport == nil && !model.cjkChecking { await model.runCJKCheck(force: false) } }
    }
}

/// 把 PDF 第一页顶部渲染成预览图
enum PDFStrip {
    static func image(_ url: URL, fraction: CGFloat = 0.2, width: CGFloat = 900) -> NSImage? {
        guard let doc = PDFDocument(url: url), let page = doc.page(at: 0) else { return nil }
        let box = page.bounds(for: .cropBox)
        let crop = CGRect(x: box.minX + box.width * 0.12, y: box.maxY - box.height * fraction, width: box.width * 0.76, height: box.height * fraction * 0.85)
        let scale = width / crop.width
        let size = NSSize(width: crop.width * scale, height: crop.height * scale)
        let img = NSImage(size: size)
        img.lockFocus()
        guard let ctx = NSGraphicsContext.current?.cgContext else { img.unlockFocus(); return nil }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -crop.minX, y: -crop.minY)
        page.draw(with: .cropBox, to: ctx)
        img.unlockFocus()
        return img
    }
}
