import Foundation

/// Keep only the information needed to revise this particular answer. Never
/// reconstruct a conversation from a shared title, subject or modification date.
struct AnswerSource: Codable, Equatable {
    let assignmentID: String
    let title: String
    let subject: String
    let instructions: String
    let filenames: [String]

    init(_ task: Assignment, files: [URL]) {
        assignmentID = task.id
        title = task.originalTitle
        subject = task.subject
        instructions = task.original
        filenames = files.map { $0.lastPathComponent.components(separatedBy: .newlines).joined(separator: " ") }
    }
}

extension HomeworkDraft {
    var recordID: String { url.pathComponents.suffix(3).joined(separator: "/") }
}

struct AnswerTurn: Codable, Identifiable {
    let id: String
    let parent: String?
    let created: Date
    let source: AnswerSource
    let prompt: String

    var expires: Date { created.addingTimeInterval(3600) }
    func active(at now: Date) -> Bool { created <= now && now < expires }
}

struct AnswerMemory: Codable {
    private(set) var turns: [String: AnswerTurn] = [:]
    private(set) var savedPrompts: [String] = []

    mutating func remember(_ turn: AnswerTurn) {
        turns[turn.id] = turn
    }

    mutating func savePrompt(_ text: String) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        removePrompt(value)
        savedPrompts.insert(value, at: 0)
    }

    mutating func removePrompt(_ text: String) {
        savedPrompts.removeAll { $0 == text }
    }

    @discardableResult
    mutating func expire(at now: Date) -> Bool {
        let original = turns.count
        turns = turns.filter { $0.value.active(at: now) }
        return original != turns.count
    }

    func thread(for id: String, at now: Date = Date()) -> [AnswerTurn] {
        var result: [AnswerTurn] = []
        var next: String? = id
        var seen = Set<String>()
        while let key = next, seen.insert(key).inserted, let turn = turns[key],
              turn.active(at: now), turn.source == turns[id]?.source {
            result.append(turn)
            next = turn.parent
        }
        return result.reversed()
    }

    private static func file(in root: URL) -> URL {
        root.appendingPathComponent(".private/assistant-memory.json")
    }

    static func load(in root: URL, at now: Date = Date()) throws -> Self {
        let url = file(in: root)
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        var memory = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        if memory.expire(at: now) { try memory.write(in: root) }
        return memory
    }

    func write(in root: URL) throws {
        let url = Self.file(in: root)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
