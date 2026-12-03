import Foundation

/// 在文献库里查找一句话：正文、译文、精读、笔记、标注
public struct LibraryTextHit: Identifiable, Sendable, Hashable {
    public enum Source: String, Sendable, CaseIterable {
        case notes, annotation, chat, summary, translation, body
        public var label: String {
            switch self {
            case .body: return "正文"
            case .translation: return "译文"
            case .summary: return "精读"
            case .notes: return "笔记"
            case .annotation: return "标注"
            case .chat: return "对话"
            }
        }
    }
    public var paperId: String
    public var source: Source
    public var snippet: String
    /// 标注所在的文档与编号（source == .annotation）
    public var doc: String?
    public var annotationId: String?
    public var id: String { "\(paperId)|\(source.rawValue)|\(annotationId ?? snippet)" }
}

public enum LibraryTextSearch {
    /// 至少两个汉字或三个字母才值得查全文
    public static func isSearchable(_ phrase: String) -> Bool {
        let t = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count >= (hasCJK(t) ? 2 : 3)
    }

    static func hasCJK(_ s: String) -> Bool { s.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) } }

    /// 查一篇论文。只读本地已有的文件（iCloud 里没下载的不触发下载）
    public static func search(_ phrase: String, paperId: String, files: PaperFiles) -> [LibraryTextHit] {
        let q = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSearchable(q) else { return [] }
        var out: [LibraryTextHit] = []
        func scan(_ url: URL, _ source: LibraryTextHit.Source, limit: Int) {
            guard isLocal(url) else { return }
            // 片段里必须真的能看到查找的词（清理公式、命令后可能不剩什么）
            out += FastTextSearch.find(q, in: url, limit: limit).filter { contains($0.snippet, q) }
                .map { LibraryTextHit(paperId: paperId, source: source, snippet: $0.snippet) }
        }
        scan(files.notes, .notes, limit: 2)
        for doc in ["original", "translated", "bilingual"] {
            let url = files.annotations(for: doc)
            guard isLocal(url), let data = try? Data(contentsOf: url), let list = PaperAnnotation.decodeList(data) else { continue }
            for a in list where contains(a.text, q) || contains(a.note, q) {
                let text = contains(a.note, q) ? a.note : a.text
                out.append(LibraryTextHit(paperId: paperId, source: .annotation, snippet: excerpt(text, around: q), doc: doc, annotationId: a.id))
                if out.count > 6 { break }
            }
        }
        out += chats(q, files: files).map { LibraryTextHit(paperId: paperId, source: .chat, snippet: $0) }
        scan(files.summary, .summary, limit: 1)
        if hasCJK(q) {
            out += translations(q, files: files).map { LibraryTextHit(paperId: paperId, source: .translation, snippet: $0) }
        }
        // 目录里的点线、页码行排在后面，正文里找得到就不显示
        if isLocal(files.fulltext) {
            let hits = FastTextSearch.find(q, in: files.fulltext, limit: 10).map(\.snippet).filter { contains($0, q) }
            let prose = hits.filter { $0.range(of: #"(\. ?){6,}|…{2,}"#, options: .regularExpression) == nil }
            out += (prose.isEmpty ? hits : prose).prefix(2).map { LibraryTextHit(paperId: paperId, source: .body, snippet: $0) }
        }
        return out
    }

    /// 和 AI 聊过的内容
    static func chats(_ q: String, files: PaperFiles, limit: Int = 1) -> [String] {
        var messages: [ChatMessage] = []
        func read<T: Decodable>(_ url: URL, _ type: T.Type) -> T? {
            guard isLocal(url), !FastTextSearch.find(q, in: url, limit: 1).isEmpty, let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder.iso.decode(type, from: data)
        }
        if let h = read(files.chat, ChatHistory.self) { messages += h.messages }
        if let a = read(files.chatArchive, ChatArchive.self) { messages += a.conversations.flatMap(\.messages) }
        return messages.lazy.map { SourceQuotes.replace($0.text) { _ in "" } }.filter { contains($0, q) }.prefix(limit).map { excerpt($0, around: q) }
    }

    /// 译文：先按字节找，有命中才解码整个文件，片段取自译文本身
    static func translations(_ q: String, files: PaperFiles, limit: Int = 2) -> [String] {
        func excerpts(_ texts: some Sequence<String>) -> [String] {
            var out: [String] = []
            for t in texts where contains(t, q) {
                out.append(excerpt(t, around: q))
                if out.count == limit { break }
            }
            return out
        }
        if isLocal(files.segments), !FastTextSearch.find(q, in: files.segments, limit: 1).isEmpty,
           let data = try? Data(contentsOf: files.segments), let doc = try? JSONDecoder().decode(SegmentedDocument.self, from: data) {
            let hits = excerpts(doc.units.lazy.compactMap(\.translation).map { readable($0, placeholders: doc.placeholders) })
            if !hits.isEmpty { return hits }
        }
        struct Blocks: Decodable {
            struct Block: Decodable { var zh: String? }
            var blocks: [Block]
        }
        if isLocal(files.bilingual), !FastTextSearch.find(q, in: files.bilingual, limit: 1).isEmpty,
           let data = try? Data(contentsOf: files.bilingual), let doc = try? JSONDecoder().decode(Blocks.self, from: data) {
            return excerpts(doc.blocks.lazy.compactMap(\.zh).map { readable($0, placeholders: [:]) })
        }
        return []
    }

    /// 短的行内公式保留，其余占位符（引用、环境）去掉
    static func readable(_ latex: String, placeholders: [String: String]) -> String {
        var s = latex
        if !placeholders.isEmpty, s.contains("[[M") {
            var out = "", rest = Substring(s)
            while let r = rest.range(of: #"\[\[M\d+\]\]"#, options: .regularExpression) {
                out += rest[..<r.lowerBound]
                let value = placeholders[String(rest[r].dropFirst(3).dropLast(2))] ?? ""
                if value.hasPrefix("$"), value.count <= 40 { out += value }
                rest = rest[r.upperBound...]
            }
            s = out + rest
        }
        return FastTextSearch.clean(s)
    }

    /// 忽略大小写，空白长度不限
    static func contains(_ text: String, _ phrase: String) -> Bool { range(of: phrase, in: text) != nil }

    /// 命中的范围（界面上加粗用）
    public static func range(of phrase: String, in text: String) -> Range<String.Index>? {
        let words = phrase.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !words.isEmpty else { return nil }
        return text.range(of: words.joined(separator: #"\s+"#), options: [.regularExpression, .caseInsensitive])
    }

    static func excerpt(_ text: String, around phrase: String, context: Int = 40) -> String {
        let t = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        guard let r = range(of: phrase, in: t) else { return String(t.prefix(context * 3)) }
        let a = t.index(r.lowerBound, offsetBy: -context, limitedBy: t.startIndex) ?? t.startIndex
        let b = t.index(r.upperBound, offsetBy: context * 2, limitedBy: t.endIndex) ?? t.endIndex
        return (a > t.startIndex ? "…" : "") + t[a..<b] + (b < t.endIndex ? "…" : "")
    }

    /// 文件存在，而且内容在本地（不是 iCloud 占位文件）
    public static func isLocal(_ url: URL) -> Bool {
        var st = stat()
        guard stat(url.path, &st) == 0, st.st_size > 0 else { return false }
        return st.st_flags & 0x4000_0000 == 0   // SF_DATALESS
    }
}
