import Foundation
import Combine

// One draft per task. Edits stay local and deselections only apply to the reviewed revision.
final class SubmissionDraft: ObservableObject {
    @Published private(set) var editedAnswer: String?
    @Published private var localChoices: [URL: Bool] = [:]
    @Published private var removedIDs: Set<String> = []
    private var answerBase: String?
    private var removalRevision: String?

    func answer(_ receipt: SubmissionReceipt?) -> String {
        editedAnswer ?? receipt?.answer ?? ""
    }

    func edit(_ text: String, against receipt: SubmissionReceipt?) {
        answerBase = receipt?.answer ?? ""
        editedAnswer = text == answerBase ? nil : text
    }

    func needsChoice(_ receipt: SubmissionReceipt?) -> Bool {
        editedAnswer != nil && answerBase != (receipt?.answer ?? "") && editedAnswer != receipt?.answer
    }

    func excluded(_ receipt: SubmissionReceipt?) -> Set<String> {
        removalRevision == receipt?.revision ? removedIDs : []
    }

    func keep(_ value: Bool, document: String, in receipt: SubmissionReceipt) {
        if receipt.revision != removalRevision {
            removedIDs = []
            removalRevision = receipt.revision
        }
        if value { removedIDs.remove(document) } else { removedIDs.insert(document) }
    }

    func select(_ url: URL, _ value: Bool) { localChoices[url] = value }

    func plan(task: Assignment, staged: [URL], receipt: SubmissionReceipt?) -> SchoolSubmission {
        // Old versions left copies in the staging folder after Save, including HEIC originals.
        // Reuse only Schoolis references by default. Files added in this session opt in explicitly.
        let first = task.submissionBucket != "submitted" && receipt?.submitted != true
        return SchoolSubmission(task: task, files: staged.filter { localChoices[$0] ?? first },
                                text: answer(receipt), receipt: receipt, removedIDs: excluded(receipt))
    }

    func saved(_ plan: SchoolSubmission) {
        for url in plan.files { localChoices[url] = false }
        editedAnswer = nil
        answerBase = nil
        removedIDs = []
        removalRevision = nil
    }
}

struct SchoolSubmission: Equatable, Identifiable {
    static let limit = 1000
    let taskID: String
    let revision: String?
    let requiresReview: Bool
    let files: [URL]
    private let fileVersions: [FileVersion]
    let kept, removed: [SubmissionReceipt.Document]
    let answer: String
    let original: String
    var id: String { taskID }

    private struct FileVersion: Equatable {
        let size: Int?
        let modified: Date?

        init(_ file: URL) {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            size = values?.fileSize
            modified = values?.contentModificationDate
        }
    }

    init(task: Assignment, files: [URL], text: String, receipt: SubmissionReceipt? = nil, removedIDs: Set<String> = []) {
        taskID = task.id
        revision = receipt?.submitted == true ? receipt?.revision : nil
        requiresReview = (task.submissionBucket == "submitted" && revision == nil) || task.isGraded || receipt?.graded == true
        self.files = files
        fileVersions = files.map(FileVersion.init)
        kept = (receipt?.files ?? []).filter { !removedIDs.contains($0.id) }
        removed = (receipt?.files ?? []).filter { removedIDs.contains($0.id) }
        original = receipt?.answer ?? ""
        answer = text == original ? original : text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    var resubmitting: Bool { revision != nil }
    var count: Int { answer.utf16.count }
    var fileCount: Int { kept.count + files.count }
    var hasText: Bool { !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var changesText: Bool { (hasText ? answer : "") != original }
    var changes: Bool { changesText || !removed.isEmpty || !files.isEmpty }
    var valid: Bool {
        !requiresReview && changes && count <= Self.limit && fileCount <= 10 && (hasText || fileCount > 0)
    }

    func request(root: URL) -> [String: Any] {
        let relative = files.map { $0.path.replacingOccurrences(of: root.path + "/", with: "", options: .anchored) }
        var result: [String: Any] = ["action": "submit", "task": taskID, "files": relative,
                                     "remark": hasText ? answer : ""]
        if let revision {
            result["revision"] = revision
            result["keep_ids"] = kept.map(\.id)
        }
        return result
    }

    static func uploadName(_ file: URL) -> String {
        let converted = ["heic", "heif", "tiff", "webp", "bmp", "gif"]
        return converted.contains(file.pathExtension.lowercased())
            ? file.deletingPathExtension().lastPathComponent + ".jpg" : file.lastPathComponent
    }

    func matches(_ receipt: SubmissionReceipt?) -> Bool {
        guard let receipt, receipt.submitted, receipt.revision != revision else { return false }
        let oldIDs = Set(removed.map(\.id))
        guard !receipt.files.contains(where: { oldIDs.contains($0.id) }) else { return false }
        let expected = kept.map(\.name) + files.map(Self.uploadName)
        return receipt.answer == (hasText ? answer : "") && receipt.files.map(\.name).sorted() == expected.sorted()
    }
}
