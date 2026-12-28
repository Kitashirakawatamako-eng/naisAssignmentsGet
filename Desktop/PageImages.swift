import AppKit
import Foundation
import PDFKit

/// Turns attachments into page images so the model reads the page itself, not extracted text.
/// Long PDFs are split into batches that are sent as separate requests.
enum PageImages {
    static let maxPages = 40
    static let pagesPerBatch = 8
    static let maxEdge: CGFloat = 2000

    enum Item {
        case image(Data, String)
        case text(String)
    }

    struct Page {
        let file: Int
        let number: Int
        let item: Item
    }

    private static let tooMany = AssistantError.message("More than 40 pages. Select fewer files or split the document. Nothing was sent.")

    static func prepare(_ files: [URL]) throws -> [Page] {
        var pages: [Page] = []
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let room = maxPages - pages.count
            guard room > 0 else { throw tooMany }
            let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, (values.fileSize ?? Int.max) <= 60_000_000 else {
                throw AssistantError.message("Each attachment must be a regular file smaller than 60 MB.")
            }
            let ext = file.pathExtension.lowercased()
            let items: [Item]
            switch ext {
            case "pdf":
                items = try Self.pages(of: file, limit: room)
            case "png", "jpg", "jpeg", "webp", "heic", "gif", "tiff":
                guard let image = NSImage(contentsOf: file), let data = jpeg(image) else {
                    throw AssistantError.message("Could not read \(file.lastPathComponent).")
                }
                items = [.image(data, "image/jpeg")]
            case "pptx", "docx", "xlsx", "ppt", "doc", "xls":
                items = try officeItems(file, ext: ext, room: room)
            default:
                items = [.text(try DocumentText.extract(file))]
            }
            guard !items.isEmpty else { throw AssistantError.message("Could not read \(file.lastPathComponent).") }
            pages += items.enumerated().map { Page(file: index + 1, number: $0.offset + 1, item: $0.element) }
        }
        return pages
    }

    /// Office files become page images when LibreOffice is installed; slides otherwise fall back
    /// to their embedded pictures plus extracted text.
    private static func officeItems(_ file: URL, ext: String, room: Int) throws -> [Item] {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("sp-pages-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        if let pdf = try OfficeRender.pdf(from: file, in: temporary) {
            return try pages(of: pdf, limit: room)
        }
        if ext == "pptx" || ext == "ppt" {
            var result: [Item] = [.text(try DocumentText.extract(file))]
            for image in try OfficeRender.slideImages(file, in: temporary) {
                guard result.count < room else { throw tooMany }
                guard let source = NSImage(contentsOf: image), let data = jpeg(source) else {
                    throw AssistantError.message("Could not read \(file.lastPathComponent).")
                }
                result.append(.image(data, "image/jpeg"))
            }
            return result
        }
        return [.text(try DocumentText.extract(file))]
    }

    private static func pages(of file: URL, limit: Int) throws -> [Item] {
        guard let document = PDFDocument(url: file) else { return [] }
        guard document.pageCount <= limit else { throw tooMany }
        var result: [Item] = []
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index), let pageData = autoreleasepool(invoking: { render(page) }) else {
                throw AssistantError.message("Could not read \(file.lastPathComponent).")
            }
            result.append(.image(pageData, "image/jpeg"))
        }
        return result
    }

    /// Consecutive batches share one page, so a question that starts at the bottom of a page
    /// still has its options in the next request.
    static func batches<T>(_ items: [T]) -> [[T]] {
        var result: [[T]] = []
        var start = 0
        while start < items.count {
            let end = min(start + pagesPerBatch, items.count)
            result.append(Array(items[start..<end]))
            if end == items.count { break }
            start = end - 1
        }
        return result
    }

    static func parts(_ batch: [Page], header: String) -> [[String: Any]] {
        var parts: [[String: Any]] = [["type": "text", "text": header]]
        for page in batch {
            parts.append(["type": "text", "text": "File \(page.file) · page \(page.number)"])
            switch page.item {
            case let .image(data, mime):
                parts.append(["type": "image", "mime_type": mime, "data": data.base64EncodedString()])
            case let .text(text):
                parts.append(["type": "text", "text": text])
            }
        }
        return parts
    }

    private static func render(_ page: PDFPage) -> Data? {
        let bounds = page.bounds(for: .mediaBox)
        let scale = min(2.0, maxEdge / max(bounds.width, bounds.height))
        let size = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.scaleBy(x: scale, y: scale)
            page.draw(with: .mediaBox, to: context)
            context.restoreGState()
        }
        image.unlockFocus()
        return jpeg(image)
    }

    private static func jpeg(_ image: NSImage) -> Data? {
        let longest = max(image.size.width, image.size.height)
        let ratio = min(1, maxEdge / max(1, longest))
        let target = NSSize(width: max(1, image.size.width * ratio), height: max(1, image.size.height * ratio))
        let resized = NSImage(size: target)
        resized.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: target), from: .zero, operation: .copy, fraction: 1)
        resized.unlockFocus()
        guard let tiff = resized.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.72])
    }
}
