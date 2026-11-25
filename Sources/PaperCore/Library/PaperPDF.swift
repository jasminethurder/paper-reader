import Foundation
import PDFKit

enum PaperPDFError: LocalizedError {
    case missingOriginal
    case alreadyAttached
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .missingOriginal: return "论文的原文 PDF 尚未就绪"
        case .alreadyAttached: return "这份 PDF 已在论文中"
        case .unreadable(let name): return "无法读取 PDF「\(name)」，请检查文件是否损坏或需要密码"
        }
    }
}

public enum PaperPDF {
    static func read(_ url: URL, name: String? = nil) throws -> PDFDocument {
        guard let document = PDFDocument(url: url), !document.isLocked, document.pageCount > 0 else {
            throw PaperPDFError.unreadable(name ?? url.lastPathComponent)
        }
        return document
    }

    public static func document(at body: URL, appending supplements: [URL]) throws -> PDFDocument {
        let document = try read(body)
        for url in supplements {
            let supplement = try read(url)
            let firstPage = document.pageCount
            for index in 0..<supplement.pageCount {
                guard let page = supplement.page(at: index)?.copy() as? PDFPage else {
                    throw PaperPDFError.unreadable(url.lastPathComponent)
                }
                document.insert(page, at: document.pageCount)
            }
            // PDFKit leaves copied links pointing at the original PDF's page objects.
            for index in 0..<supplement.pageCount {
                guard let sourcePage = supplement.page(at: index), let appendedPage = document.page(at: firstPage + index) else { continue }
                for (source, appended) in zip(sourcePage.annotations, appendedPage.annotations) {
                    let destination = (source.action as? PDFActionGoTo)?.destination ?? source.destination
                    guard let destination, let page = destination.page else { continue }
                    let targetIndex = supplement.index(for: page)
                    guard (0..<supplement.pageCount).contains(targetIndex),
                          let target = document.page(at: firstPage + targetIndex) else { continue }
                    let link = PDFDestination(page: target, at: destination.point)
                    link.zoom = destination.zoom
                    appended.action = PDFActionGoTo(destination: link)
                }
            }
        }
        return document
    }
}
