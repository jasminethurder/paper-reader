import SwiftUI
import PaperCore

enum SummaryMode: String, CaseIterable, Identifiable {
    case brief, detailed
    var id: String { rawValue }
    var label: String { self == .brief ? "精炼" : "详细" }
}

/// AI 总结：精炼（卡片）/ 详细（Markdown）
struct SummaryView: View {
    @Environment(AppModel.self) private var model
    let paperId: String
    @AppStorage("summary.mode") private var mode: SummaryMode = .brief
    @State private var detailed = ""
    @State private var brief: BriefSummary?

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $mode) {
                ForEach(SummaryMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 180)
            .padding(.vertical, 8)
            Divider()
            Group {
                if mode == .brief { briefPane } else { detailedPane }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear(perform: load)
        .onReceive(NotificationCenter.default.publisher(for: .paperFilesChanged)) { n in
            if (n.object as? String) == paperId { load() }
        }
        .onChange(of: model.isRunning(paperId, .summary)) { load() }
        .onChange(of: model.isRunning(paperId, .brief)) { load() }
    }

    func load() {
        detailed = TextFile.read(model.files(paperId).summary) ?? ""
        brief = model.loadBrief(paperId)
    }

    // MARK: 精炼

    @ViewBuilder
    var briefPane: some View {
        let running = model.isRunning(paperId, .brief)
        if running {
            VStack(spacing: 10) {
                ProgressView()
                Text(model.job(paperId, .brief)?.stage ?? "Codex 正在提炼要点…").font(.system(size: 12)).foregroundStyle(.secondary)
                Text("通常 20~60 秒").font(.system(size: 11)).foregroundStyle(.tertiary)
                Button("停止") { model.cancelJob(paperId, .brief) }.controlSize(.small)
            }
        } else if let b = brief {
            VStack(spacing: 0) {
                ScrollView {
                    BriefCard(brief: b).padding(12)
                }
                Divider()
                footer(copyText: b.markdown, regenerate: { model.summarizeBrief(paperId) }, noteTitle: "精炼总结")
            }
        } else {
            emptyState(icon: "bolt.fill", title: "精炼总结",
                       desc: "30 秒读懂：一句话结论、要解决的问题、方法思路、2~4 个创新点、关键数字、局限与启发。",
                       button: "生成精炼总结") { model.summarizeBrief(paperId) }
        }
    }

    // MARK: 详细

    @ViewBuilder
    var detailedPane: some View {
        let running = model.isRunning(paperId, .summary)
        let live = model.liveSummary[paperId]
        if running || !detailed.isEmpty {
            VStack(spacing: 0) {
                MarkdownWebView(markdown: running ? (live ?? "") : detailed, streaming: running)
                    .overlay {
                        if running && (live ?? "").isEmpty {
                            VStack(spacing: 10) {
                                ProgressView()
                                Text(model.job(paperId, .summary)?.stage ?? "Codex 正在精读论文…").font(.system(size: 12)).foregroundStyle(.secondary)
                                Text("通常需要 30 秒到 2 分钟").font(.system(size: 11)).foregroundStyle(.tertiary)
                            }
                        }
                    }
                Divider()
                if running {
                    HStack {
                        Button("停止") { model.cancelJob(paperId, .summary) }
                        Spacer()
                    }
                    .buttonStyle(.borderless).controlSize(.small).padding(.horizontal, 12).padding(.vertical, 8)
                } else {
                    footer(copyText: detailed, regenerate: { model.summarize(paperId) }, noteTitle: "AI 精读")
                }
            }
        } else {
            emptyState(icon: "sparkles", title: "详细精读",
                       desc: "完整解读：研究问题与动机、核心方法（含公式）、主要创新点、实验与结果、局限、关键术语与阅读建议。",
                       button: "生成详细精读") { model.summarize(paperId) }
        }
    }

    // MARK: 公共部分

    func footer(copyText: String, regenerate: @escaping () -> Void, noteTitle: String) -> some View {
        HStack {
            Button(action: regenerate) { Label("重新生成", systemImage: "arrow.clockwise") }
            Button { copyToPasteboard(copyText); model.toast("已复制") } label: { Label("复制", systemImage: "doc.on.doc") }
            Button { appendToNotes(copyText, title: noteTitle) } label: { Label("存入笔记", systemImage: "note.text.badge.plus") }
            Spacer()
            if let d = model.paper(paperId)?.summaryUpdatedAt {
                Text(d.relativeString).font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    func emptyState(icon: String, title: String, desc: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 32, weight: .light)).foregroundStyle(Palette.accent)
            Text(title).font(.title3.weight(.semibold))
            Text(desc).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button(action: action) { Label(button, systemImage: "wand.and.stars").padding(.horizontal, 6) }
                .buttonStyle(.borderedProminent)
                .disabled(!model.codexState.isReady)
            Text("模型：\(model.settings.summaryModel.isEmpty ? "Codex 默认" : model.settings.summaryModel) · 思考强度：\(EffortLabel.label(model.settings.summaryEffort))")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary)
        }
        .padding(24)
    }

    func appendToNotes(_ text: String, title: String) {
        let url = model.files(paperId).notes
        var notes = TextFile.read(url) ?? ""
        if !notes.isEmpty { notes += "\n\n---\n\n" }
        notes += "# \(title)\n\n" + text + "\n"
        try? TextFile.write(notes, to: url)
        NotificationCenter.default.post(name: .notesChanged, object: paperId)
        model.toast("已存入笔记")
    }
}

/// 精炼总结卡片
struct BriefCard: View {
    let brief: BriefSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 一句话
            VStack(alignment: .leading, spacing: 8) {
                Label("一句话", systemImage: "bolt.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.accent)
                Text(brief.tldr).font(.system(size: 15, weight: .semibold)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    HStack(spacing: 1) {
                        ForEach(1...5, id: \.self) { i in
                            Image(systemName: i <= brief.rating ? "star.fill" : "star")
                                .font(.system(size: 10))
                                .foregroundStyle(i <= brief.rating ? Color.orange : Color.secondary.opacity(0.4))
                        }
                    }
                    Text("推荐精读").font(.system(size: 10.5)).foregroundStyle(.secondary)
                    Chip(text: "难度 \(brief.difficulty)", color: difficultyColor)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: [Palette.accent.opacity(0.12), Color(hex: "#8E6CF0").opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            row(icon: "scope", title: "问题", text: brief.problem, color: Color(hex: "#E5609B"))
            row(icon: "gearshape.2", title: "方法", text: brief.method, color: Color(hex: "#2EA6B9"))

            section(icon: "lightbulb.fill", title: "创新点", color: Color(hex: "#E0A526")) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(brief.innovations.enumerated()), id: \.offset) { k, p in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(k + 1)")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 17, height: 17)
                                .background(Color(hex: "#E0A526"), in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.title).font(.system(size: 12.5, weight: .semibold))
                                Text(p.detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }

            section(icon: "chart.bar.fill", title: "关键结果", color: Color(hex: "#3FAF6C")) {
                bullets(brief.results)
            }
            section(icon: "exclamationmark.triangle.fill", title: "局限", color: Color(hex: "#F0805A")) {
                bullets(brief.limitations)
            }
            row(icon: "key.fill", title: "启发", text: brief.takeaway, color: Color(hex: "#8E6CF0"))

            if !brief.keywords.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(brief.keywords, id: \.self) { Chip(text: "#" + $0, color: Palette.accent) }
                }
            }
        }
        .textSelection(.enabled)
    }

    var difficultyColor: Color {
        switch brief.difficulty {
        case "入门": return .green
        case "困难": return .orange
        default: return Palette.accent
        }
    }

    func row(icon: String, title: String, text: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 52, alignment: .leading)
            Text(text).font(.system(size: 12.5)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
    }

    func section<Content: View>(icon: String, title: String, color: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    func bullets(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, t in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Circle().fill(.secondary.opacity(0.6)).frame(width: 4, height: 4).offset(y: -2)
                    Text(t).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
