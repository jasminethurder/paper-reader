import Foundation
import PaperCore

/// 应用设置（JSON 存在 UserDefaults 中）
struct AppSettings: Codable, Equatable {
    var libraryPath: String = AppPaths.defaultLibraryDirectory.path

    // 导入
    var autoTranslate: Bool = true
    var autoSummarize: Bool = true
    var autoSummaryKind: String = "brief"   // brief / detailed / both
    var watchClipboard: Bool = true

    // Codex
    var codexPath: String = ""
    var chatModel: String = ""        // 空 = 使用 Codex 默认模型
    var chatEffort: String = "medium"
    var chatWebSearch: Bool = false
    var translateModel: String = ""
    var translateEffort: String = "low"
    var summaryModel: String = ""
    var summaryEffort: String = "medium"
    var concurrency: Int = 5
    /// 同时翻译的论文篇数（其余排队）
    var maxConcurrentTranslations: Int = 2
    var useGlossary: Bool = true
    var translationStyle: String = ""

    // 排版
    var preferredEngine: TeXEngine = .xelatex
    var fontMain: String = ""
    var fontSans: String = ""
    var fontItalic: String = ""
    var lineSpread: Double = 1.0
    var extraPath: String = ""

    // 网络
    var proxyMode: ProxyMode = .automatic
    var customProxy: String = ""

    // 阅读
    var defaultReadingMode: ReadingMode = .translated
    var pdfDarkMode: Bool = false
    var syncScroll: Bool = true
    var bilingualFontSize: Double = 16
    var showInspector: Bool = true
    var showPDFNav: Bool = false
    /// 选中文字后自动翻译
    var translateOnSelect: Bool = false
    /// 对照模式：点击段落时高亮另一侧的对应段落
    var clickToLocate: Bool = true

    static let key = "PaperReader.settings.v1"

    static func load() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    init() {}

    // 宽松解码，新增字段不会导致旧设置丢失
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings.defaults
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decode(T.self, forKey: k)) ?? def }
        libraryPath = v(.libraryPath, d.libraryPath)
        autoTranslate = v(.autoTranslate, d.autoTranslate)
        autoSummarize = v(.autoSummarize, d.autoSummarize)
        autoSummaryKind = v(.autoSummaryKind, d.autoSummaryKind)
        watchClipboard = v(.watchClipboard, d.watchClipboard)
        codexPath = v(.codexPath, d.codexPath)
        chatModel = v(.chatModel, d.chatModel)
        chatEffort = v(.chatEffort, d.chatEffort)
        chatWebSearch = v(.chatWebSearch, d.chatWebSearch)
        translateModel = v(.translateModel, d.translateModel)
        translateEffort = v(.translateEffort, d.translateEffort)
        summaryModel = v(.summaryModel, d.summaryModel)
        summaryEffort = v(.summaryEffort, d.summaryEffort)
        concurrency = v(.concurrency, d.concurrency)
        maxConcurrentTranslations = v(.maxConcurrentTranslations, d.maxConcurrentTranslations)
        useGlossary = v(.useGlossary, d.useGlossary)
        translationStyle = v(.translationStyle, d.translationStyle)
        preferredEngine = v(.preferredEngine, d.preferredEngine)
        fontMain = v(.fontMain, d.fontMain)
        fontSans = v(.fontSans, d.fontSans)
        fontItalic = v(.fontItalic, d.fontItalic)
        lineSpread = v(.lineSpread, d.lineSpread)
        extraPath = v(.extraPath, d.extraPath)
        proxyMode = v(.proxyMode, d.proxyMode)
        customProxy = v(.customProxy, d.customProxy)
        defaultReadingMode = v(.defaultReadingMode, d.defaultReadingMode)
        pdfDarkMode = v(.pdfDarkMode, d.pdfDarkMode)
        syncScroll = v(.syncScroll, d.syncScroll)
        bilingualFontSize = v(.bilingualFontSize, d.bilingualFontSize)
        showInspector = v(.showInspector, d.showInspector)
        showPDFNav = v(.showPDFNav, d.showPDFNav)
        translateOnSelect = v(.translateOnSelect, d.translateOnSelect)
        clickToLocate = v(.clickToLocate, d.clickToLocate)
    }

    static let defaults = AppSettings()

    var libraryURL: URL { URL(fileURLWithPath: (libraryPath as NSString).expandingTildeInPath, isDirectory: true) }

    /// 根据设置生成字体配置（未设置的项使用自动检测结果）
    var fontSet: CJKFontSet {
        var f = CJKFontSet.detectDefault()
        if !fontMain.isEmpty { f.main = fontMain; f.mainBold = fontMain == "Songti SC" ? "Songti SC Bold" : nil }
        if !fontSans.isEmpty { f.sans = fontSans; f.sansBold = fontSans == "PingFang SC" ? "PingFang SC Semibold" : nil }
        if !fontItalic.isEmpty { f.italic = fontItalic }
        return f
    }
}

enum ReadingMode: String, Codable, CaseIterable, Identifiable {
    case original, translated, sideBySide, bilingual
    /// 网页导入的论文：在 app 内打开原网站（交互图表、视频都能用）
    case web
    /// 网页导入的论文：原网站，每段下面插入译文
    case webTranslated
    var id: String { rawValue }

    /// 所有论文都有的四种模式
    static let standard: [ReadingMode] = [.original, .translated, .sideBySide, .bilingual]
    /// 网页导入的论文多两种
    static let forWebPapers: [ReadingMode] = standard + [.web, .webTranslated]

    var isPDF: Bool { self == .original || self == .translated || self == .sideBySide }
    var isWeb: Bool { self == .web || self == .webTranslated }

    var label: String {
        switch self {
        case .original: return "原文"
        case .translated: return "中文"
        case .sideBySide: return "对照"
        case .bilingual: return "双语"
        case .web: return "网页"
        case .webTranslated: return "网页翻译"
        }
    }
    var symbol: String {
        switch self {
        case .original: return "doc.text"
        case .translated: return "character.book.closed.zh"
        case .sideBySide: return "rectangle.split.2x1"
        case .bilingual: return "text.justify.leading"
        case .web: return "globe"
        case .webTranslated: return "globe.asia.australia"
        }
    }
    var help: String {
        switch self {
        case .original: return "英文原版 PDF"
        case .translated: return "编译后的中文 PDF"
        case .sideBySide: return "左右对照：原文与中文 PDF 同步滚动"
        case .bilingual: return "逐段双语对照（网页排版，可调字号）"
        case .web: return "在 app 内打开原网页（交互图表、视频都能用，需要联网）"
        case .webTranslated: return "原网页，每段下面显示译文"
        }
    }
}

enum EffortLabel {
    static func label(_ e: String) -> String {
        switch e {
        case "minimal": return "极低"
        case "low": return "低"
        case "medium": return "中"
        case "high": return "高"
        case "xhigh": return "很高"
        case "max": return "最高"
        case "ultra": return "极致"
        default: return e
        }
    }
}
