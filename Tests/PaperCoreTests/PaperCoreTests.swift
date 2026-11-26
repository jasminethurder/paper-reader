import Foundation
import Testing
@testable import PaperCore

/// 每个测试用一个独立的临时文献库
private func tempLibrary() throws -> (LibraryStore, URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("pr-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let store = LibraryStore(root: root)
    store.prepare()
    return (store, root)
}

@Suite("文献库存储")
struct LibraryStoreTests {
    @Test("异步保存与同步保存按调用顺序落盘")
    func writeOrdering() throws {
        let (store, root) = try tempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        var p = Paper(id: "local-a", origin: .local, title: "first")
        store.save(p)
        p.title = "second"
        try store.saveSync(p)
        store.flush()
        #expect(store.loadAllPapers().first?.title == "second")

        p.title = "third"
        try store.saveSync(p)
        p.title = "fourth"
        store.save(p)
        store.flush()
        #expect(store.loadAllPapers().first?.title == "fourth")
    }

    @Test("paper.json 损坏时从 .bak 恢复，并保留损坏文件")
    func recoverFromBackup() throws {
        let (store, root) = try tempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        var p = Paper(id: "local-b", origin: .local, title: "v1")
        try store.saveSync(p)
        p.title = "v2"
        try store.saveSync(p)   // 第二次保存时把 v1 备份为 .bak
        let meta = store.files(for: p.id).metadata
        try Data("{ not json".utf8).write(to: meta)

        let result = store.loadLibrary()
        #expect(result.recovered == ["local-b"])
        #expect(result.unreadable.isEmpty)
        #expect(result.papers.first?.title == "v1")
        let siblings = try FileManager.default.contentsOfDirectory(atPath: meta.deletingLastPathComponent().path)
        #expect(siblings.contains { $0.hasPrefix("paper.json.corrupt-") })
    }

    @Test("没有备份的损坏文件：列为无法读取，不删除")
    func unreadableWithoutBackup() throws {
        let (store, root) = try tempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let p = Paper(id: "local-c", origin: .local, title: "x")
        try store.saveSync(p)
        let meta = store.files(for: p.id).metadata
        try Data("garbage".utf8).write(to: meta)
        let result = store.loadLibrary()
        #expect(result.unreadable == ["local-c"])
        #expect(FileManager.default.fileExists(atPath: meta.path))
    }

    @Test("library.json 损坏且无备份：报告并移到一旁，避免被空数据覆盖")
    func corruptIndex() throws {
        let (store, root) = try tempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("{{{".utf8).write(to: store.indexURL)
        let result = store.loadLibrary()
        #expect(result.indexCorrupted)
        #expect(!FileManager.default.fileExists(atPath: store.indexURL.path))
    }
}

@Suite("标注解码")
struct AnnotationDecodingTests {
    @Test("单条坏数据不影响其它标注")
    func lenientList() throws {
        let json = """
        [{"id":"a","kind":"highlight","page":1,"rects":[],"colorHex":"#FFD84D","text":"ok","note":"","createdAt":"2026-01-01T00:00:00Z"},
         {"id":"b","kind":"some-new-kind","page":"oops"},
         42]
        """
        let list = try #require(PaperAnnotation.decodeList(Data(json.utf8)))
        #expect(list.map(\.id) == ["a", "b"])
        #expect(list[1].kind == .highlight)
        #expect(list[1].page == 0)
    }

    @Test("整体无法解析时返回 nil（调用方应保留原文件）")
    func notAList() {
        #expect(PaperAnnotation.decodeList(Data("{\"x\":1}".utf8)) == nil)
    }
}

@Suite("译文复用")
struct TranslationReuseTests {
    func unit(_ id: Int, _ source: String, _ translation: String? = nil) -> TransUnit {
        TransUnit(id: id, kind: .paragraph, source: source, translation: translation,
                  state: translation == nil ? .pending : .done, hash: StableHash.hex(source))
    }

    @Test("占位符重新编号后仍能复用，并换成新编号")
    func renumberedReuse() {
        let old = SegmentedDocument(mainName: "main.tex", template: "", placeholders: ["1": "$a$", "2": "$b$"],
                                    units: [unit(1, "Let [[M1]] and [[M2]] be numbers.", "设 [[M1]] 和 [[M2]] 为数。")])
        // 前文插入了一个新公式：同样的段落里编号变成了 M3、M4
        var new = SegmentedDocument(mainName: "main.tex", template: "", placeholders: ["1": "$z$", "3": "$a$", "4": "$b$"],
                                    units: [unit(1, "New [[M1]] here."), unit(2, "Let [[M3]] and [[M4]] be numbers.")])
        let reused = TranslationPipeline.reuseTranslations(from: old, into: &new, plain: false)
        #expect(reused == 1)
        #expect(new.units[1].translation == "设 [[M3]] 和 [[M4]] 为数。")
        #expect(new.units[0].state == .pending)
    }

    @Test("占位符内容变了（公式被修改）就不复用")
    func changedFormulaNotReused() {
        let old = SegmentedDocument(mainName: "main.tex", template: "", placeholders: ["1": "$a$"],
                                    units: [unit(1, "Let [[M1]] be a number.", "设 [[M1]] 为一个数。")])
        var new = SegmentedDocument(mainName: "main.tex", template: "", placeholders: ["5": "$a^2$"],
                                    units: [unit(1, "Let [[M5]] be a number.")])
        #expect(TranslationPipeline.reuseTranslations(from: old, into: &new, plain: false) == 0)
    }

    @Test("译文里出现映射之外的编号时放弃重编号")
    func renumberRejectsUnknown() {
        #expect(TranslationPipeline.renumber("[[M1]] 与 [[M9]]", map: [1: 3]) == nil)
        #expect(TranslationPipeline.renumber("[[M1]] 与 [[M2]]", map: [1: 3, 2: 4]) == "[[M3]] 与 [[M4]]")
    }
}

@Suite("其它")
struct MiscTests {
    @Test("稳定哈希跨进程一致")
    func stableHash() {
        #expect(StableHash.hex("abc", bytes: 4) == "ba7816bf")
    }

    @Test("Codex 错误分类：限流可重试，额度用尽不重试")
    func errorClassification() {
        #expect(CodexError.turnFailed("Rate limit reached, please retry").isRateLimited)
        #expect(!CodexError.turnFailed("Rate limit reached, please retry").isQuotaOrAuth)
        #expect(CodexError.turnFailed("You've hit your usage limit").isQuotaOrAuth)
        #expect(TranslationPipeline.isFatal(CodexError.turnFailed("You've hit your usage limit")))
        #expect(!TranslationPipeline.isFatal(CodexError.turnFailed("Rate limit reached")))
        #expect(!TranslationPipeline.isFatal(CodexError.stalled(240)))
    }
}
