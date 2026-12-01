import Foundation
import UniformTypeIdentifiers

enum MarkdownFile {
    static let extensions = ["md", "markdown", "mdown", "mkd"]
    static let types = extensions.compactMap { UTType(filenameExtension: $0) }

    static func accepts(_ url: URL) -> Bool {
        url.isFileURL && extensions.contains(url.pathExtension.lowercased())
    }

    static func read(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            if let text = String(data: data, encoding: .utf16) { return text }
        } else if let text = String(data: data, encoding: .utf8) {
            return text.hasPrefix("\u{feff}") ? String(text.dropFirst()) : text
        }
        throw CocoaError(.fileReadInapplicableStringEncoding)
    }
}
