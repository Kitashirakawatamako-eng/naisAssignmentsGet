import Foundation

/// Index the original Markdown documents in place. No migration or network access.
struct HomeworkDraft: Identifiable, Sendable {
    let url: URL
    var id: URL { url }
    let subject: String
    let title: String
    let modified: Date
    let day: String
    let time: String
    let body: String
    let unreadable: Bool
    var version = 1
    var total = 1

    private static let notices = ["AI 生成草稿，请核对后再提交。", "AI-generated draft • Review before submitting"]

    init(file: URL, base: URL, modified: Date, document: String?) {
        url = file
        self.modified = modified
        day = Beijing.day(modified)
        time = Beijing.clock(modified)
        let path = file.pathComponents.dropFirst(base.pathComponents.count)
        subject = path.count >= 3 ? (path.first ?? "") : ""
        let fallback = path.count >= 3 ? file.deletingLastPathComponent().lastPathComponent :
            file.deletingPathExtension().lastPathComponent
        unreadable = document == nil
        var text = (document ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var heading = ""
        if text.hasPrefix("# ") {
            let first = text.prefix { !$0.isNewline }
            heading = first.dropFirst(2).trimmingCharacters(in: .whitespaces)
            text = text.dropFirst(first.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        title = heading.isEmpty ? fallback : heading
        for notice in Self.notices where text.hasPrefix(notice) {
            text = text.dropFirst(notice.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        body = text
    }

    static func folderName(_ value: String, fallback: String) -> String {
        let cleaned = value.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|").union(.newlines))
            .joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let trimmed = String(cleaned.prefix(60))
        return trimmed.isEmpty || trimmed == "." || trimmed == ".." ? fallback : trimmed
    }

    // Legacy files carry no school identifier. Match the saved subject folder
    // and heading, allowing translated labels and older shortened folder names.
    struct AssignmentKey {
        let subjects: Set<String>
        let titles: Set<String>

        init(_ task: Assignment) {
            subjects = Set([task.subject, task.course, task.courseEnglish].compactMap { value in
                value.map { HomeworkDraft.folderName($0, fallback: "Other") }
            })
            titles = [task.originalTitle, task.title, HomeworkDraft.folderName(task.originalTitle, fallback: task.id)]
        }

        func matches(_ draft: HomeworkDraft) -> Bool {
            subjects.contains(draft.subject) && titles.contains(draft.title)
        }
    }

    var readerTitle: String {
        let versionLabel = total > 1 ? " · v\(version)" : ""
        let name = [subject, title].filter { !$0.isEmpty }.joined(separator: " · ")
        return "\(name)\(versionLabel) · \(day) \(time)"
    }

    var exportName: String {
        let name = [subject, title].filter { !$0.isEmpty }.joined(separator: " - ")
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.newlines)).joined(separator: " ")
        let suffix = total > 1 ? " v\(version)" : ""
        return "\(String(cleaned.prefix(45))) \(day) \(time.replacingOccurrences(of: ":", with: "."))\(suffix).md"
    }

    /// Put the matched passage in the preview, even when it is near the end.
    func excerpt(matching query: String) -> String? {
        // The reader needs the linked contents, but a card should show an
        // actual answer. A file's name also appears inside its section.
        var content = body[...]
        if (body.hasPrefix("## 目录\n\n- [文件 1 · ") || body.hasPrefix("## Contents\n\n- [File 1 · ")),
           let section = body.range(of: "\n\n## ") {
            content = body[section.upperBound...]
            if let line = content.firstIndex(of: "\n") { content = content[line...] }
        }
        let hit = query.isEmpty ? nil : content.localizedStandardRange(of: query)
        guard query.isEmpty || hit != nil || title.localizedStandardContains(query) ||
                subject.localizedStandardContains(query) || day.contains(query) else { return nil }
        let start = hit.flatMap { content.index($0.lowerBound, offsetBy: -24, limitedBy: content.startIndex) } ?? content.startIndex
        let fragment = String(content[start...].prefix(220))
            .replacingOccurrences(of: #"(?m)^## (?:文件|File) \d+$"#, with: " · ", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^\s*(?:#{1,6}\s+|[-*>]\s+|---$|\x60{3}[^\n]*)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return start == content.startIndex ? fragment : "…" + fragment
    }
}

struct DraftArchive: Sendable {
    let revision = UUID()
    var entries: [HomeworkDraft] = []
    var subjects: [String] = []
    var incomplete = false

    static func scan(root: URL) -> Self {
        let manager = FileManager.default
        let base = root.appendingPathComponent("AI Homework", isDirectory: true)
        guard manager.fileExists(atPath: base.path) else { return Self() }
        guard (try? base.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else {
            return Self(incomplete: true)
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        var result = Self()
        guard let files = manager.enumerator(at: base, includingPropertiesForKeys: Array(keys),
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                             errorHandler: { _, _ in result.incomplete = true; return true }) else {
            return Self(incomplete: true)
        }
        // macOS may enumerate /var as /private/var. Compare canonical paths
        // before extracting the subject relative to the archive root.
        let canonicalBase = base.resolvingSymlinksInPath()
        let prefix = canonicalBase.path + "/"
        while let url = files.nextObject() as? URL {
            if Task.isCancelled { return Self() }
            guard MarkdownFile.accepts(url) else { continue }
            guard let info = try? url.resourceValues(forKeys: keys), info.isRegularFile == true,
                  info.isSymbolicLink != true else { continue }
            let file = url.resolvingSymlinksInPath()
            guard file.path.hasPrefix(prefix) else { continue }
            result.entries.append(HomeworkDraft(file: file, base: canonicalBase, modified: info.contentModificationDate ?? .distantPast,
                                                 document: try? MarkdownFile.read(url)))
        }
        result.entries.sort { ($0.modified, $0.url.path) > ($1.modified, $1.url.path) }
        let keysByTitle = result.entries.map { [$0.subject, $0.title] }
        let groups = Dictionary(grouping: result.entries.indices) { keysByTitle[$0] }
        for indices in groups.values where indices.count > 1 {
            for (offset, index) in indices.enumerated() {
                result.entries[index].version = indices.count - offset
                result.entries[index].total = indices.count
            }
        }
        result.subjects = Set(result.entries.map(\.subject).filter { !$0.isEmpty })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return result
    }

    func count(for task: Assignment) -> Int {
        let key = HomeworkDraft.AssignmentKey(task)
        return entries.reduce(0) { $0 + (key.matches($1) ? 1 : 0) }
    }

    struct Match: Identifiable, Sendable {
        let draft: HomeworkDraft
        let preview: String
        var id: URL { draft.id }
    }

    func search(_ text: String, subject: String = "", assignment: Assignment? = nil) -> [Match] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = assignment.map(HomeworkDraft.AssignmentKey.init)
        var matches: [Match] = []
        for draft in entries {
            if Task.isCancelled { return [] }
            guard subject.isEmpty || draft.subject == subject,
                  key?.matches(draft) ?? true,
                  let preview = draft.excerpt(matching: query) else { continue }
            matches.append(Match(draft: draft, preview: preview))
        }
        return matches
    }
}
