import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WidgetKit

private struct BackendEvent: Decodable {
    let event: String
    let data: AssignmentSnapshot?
    let operation: String?
    let error: String?
    let requiresLogin: Bool?
    let stage: String?
    let receipt: SubmissionReceipt?
    let unconfirmed: Bool?
}

enum GradeSyncPhase {
    case idle, queued, summary, records, projects

    mutating func request(busy: Bool) -> Bool {
        guard self == .idle else { return false }
        self = busy ? .queued : .summary
        return !busy
    }

    // A poll may finish as an assignment or timetable sync. Consume the queued
    // request regardless of which operation the backend reports.
    mutating func finish(operation: String?, requiresLogin: Bool) -> Bool {
        if operation == "grades" {
            self = .idle
        } else if self == .queued {
            self = .idle
            return !requiresLogin
        }
        return false
    }
}

@MainActor
final class AssignmentStore: ObservableObject {
    @Published private var prefersUrgency = UserDefaults.standard.object(forKey: "assignmentUrgencySort") as? Bool ?? true
    var sidebarSort: SidebarSort {
        get { filters.deadlineView ? .deadline : (prefersUrgency ? .urgency : .assigned) }
        set {
            cachedSections = nil
            if newValue != .deadline {
                prefersUrgency = newValue == .urgency
                defaults.set(prefersUrgency, forKey: "assignmentUrgencySort")
            }
            filters.deadlineView = newValue == .deadline
        }
    }

    @Published var filters: AssignmentFilters {
        didSet {
            let searchOnly = filters.withoutSearch == oldValue.withoutSearch
            if searchOnly {
                applySearch()
            } else {
                invalidateRows()
            }
            if let saved = try? JSONEncoder().encode(filters) { defaults.set(saved, forKey: "filters") }
            keepSelection()
            if !searchOnly || !filterPins.isEmpty { publishWidgets() }
        }
    }
    @Published var automatic: Bool {
        didSet {
            defaults.set(automatic, forKey: "automatic")
            if automatic { nextPoll = .distantPast }
            if timer != nil { pulse() }
        }
    }
    @Published var floatingTimetable: Bool {
        didSet { defaults.set(floatingTimetable, forKey: "floatingTimetable") }
    }
    enum PinScope: Equatable {
        case global, filtered
    }
    @Published private(set) var globalPins: Set<String> {
        didSet { cachedSections = nil; defaults.set(globalPins.sorted(), forKey: "pinnedAssignmentsGlobal") }
    }
    @Published private(set) var filterPins: Set<String> {
        didSet { cachedSections = nil; defaults.set(filterPins.sorted(), forKey: "pinnedAssignmentsFiltered") }
    }
    @Published private(set) var inProgressID: String? {
        didSet { defaults.set(inProgressID, forKey: "workInProgressID") }
    }
    @Published private(set) var submissionRevision = 0
    @Published private(set) var dropNotice: String?
    struct SubmitNotice: Equatable {
        let text: String
        let ok: Bool
    }
    @Published private(set) var submitting = false
    @Published private(set) var submitNotices: [String: SubmitNotice] = [:]
    @Published private(set) var dropNoticeTask: String?
    private var pendingPlan: SchoolSubmission?
    private var pendingSubmitID: String? { pendingPlan?.taskID }
    private var reviewID: String?
    @Published private var nextReviewID: String?
    @Published private var liveReceipts: [String: SubmissionReceipt] = [:]
    @Published private(set) var unconfirmedSubmissions: [String: SchoolSubmission] = [:]
    private var drafts: [String: SubmissionDraft] = [:]
    @Published var watchDownloads: Bool {
        didSet {
            defaults.set(watchDownloads, forKey: "watchDownloadsForAirDrop")
            configureInbox()
        }
    }
    private let inbox = DropInbox()
    @Published var selectedID: String?
    private(set) var scrollRequest = 0

    // A pointer selection already lies in the viewport. Repositioning the
    // scroll view for it interrupts inertial scrolling and remeasures rows.
    func selectAndReveal(_ id: String?) {
        scrollRequest &+= 1
        selectedID = id
    }
    @Published var settingsOpen = false
    @Published var schoolLoginOpen = false
    let navigation = DeskNavigation()
    private var focusRefresh: Task<Void, Never>?
    var page: DeskPage {
        get { navigation.current }
        set {
            guard navigation.current != newValue else { return }
            navigation.select(newValue)
            focusRefresh?.cancel()
            pendingFocus = nil
            // Coalesce rapid navigation. Switching a view is not a deadline or widget change.
            guard timer != nil, newValue == .grades || newValue == .timetable else { return }
            focusRefresh = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, let self else { return }
                self.refreshVisiblePage()
            }
        }
    }
    @Published private(set) var loading = true
    @Published private(set) var working: String?
    // A poll is an internal pipe request. Actual sync work is announced by
    // the backend's "working" event and still updates the UI immediately.
    private(set) var requesting = false {
        willSet {
            if newValue != requesting && (requestedAction != "poll" || settingsOpen || schoolLoginOpen) {
                objectWillChange.send()
            }
        }
    }
    var foregroundBusy: Bool { working != nil || (requesting && requestedAction != "poll") }
    private(set) var gradeRevision: UInt64 = 0
    @Published private(set) var snapshot = AssignmentSnapshot() {
        didSet {
            nextClockCheck = snapshot.nextClockChange(after: now)
            let tasksChanged = snapshot.tasks != oldValue.tasks
            if tasksChanged || snapshot.gradeBook != oldValue.gradeBook { gradeRevision &+= 1 }
            if tasksChanged {
                invalidateRows()
                cachedCourses = nil
                cachedSemester = nil
            }
        }
    }
    private var cachedSemester: SemesterIndex?
    var semesterIndex: SemesterIndex {
        if let cachedSemester { return cachedSemester }
        let index = SemesterIndex(snapshot.tasks)
        cachedSemester = index
        return index
    }
    @Published private(set) var now = Date() {
        didSet { invalidateRows() }
    }
    @Published private(set) var syncIssue: String?
    @Published private(set) var needsLogin = false
    @Published private(set) var settingsIssue: String?
    @Published private(set) var settingsNotice: String?
    @Published private(set) var timetableIssue: String?
    @Published private(set) var timetableNeedsLogin = false
    @Published private(set) var gradeIssue: String?
    @Published private(set) var gradePhase: GradeSyncPhase = .idle
    @Published private(set) var importedGrades: GradeImportStorage {
        didSet { gradeRevision &+= 1 }
    }
    @Published private(set) var attachmentFolder = AttachmentLibrary.defaultFolder
    @Published private(set) var attachmentIssue: String?

    let assistant: HomeworkAssistant
    let root: URL
    private let resources: URL?
    private var schoolTasks: [Assignment] = []
    private var completionOverrides = UserDefaults.standard.dictionary(forKey: "homeworkFinishedOverrides") as? [String: Bool] ?? [:]
    private let defaults = UserDefaults.standard
    private var process: Process?
    private var input: FileHandle?
    private var timer: Timer?
    private var nextPoll = Date.distantPast
    private var nextClockCheck = Date.distantPast
    private var requestedAction: String?
    private var reconnectAt = Date.distantPast
    private var publishedWidgetData: Data?
    private var nextMirrorCheck = Date.distantPast
    private var pendingFocus: String?
    private var pendingAssignmentID: String?
    private var linkedAssignmentID: String?
    private var attachmentCopyJob: Task<Void, Never>?
    private var attachmentGeneration = 0
    private var plannedAttachmentCopies: Set<AttachmentCopy> = []
    private var refreshAfterRequest = false
    private var timetableAfterRequest = false

    init(root: URL, resources: URL? = nil) {
        self.importedGrades = GradeImportStorage.read(in: root)
        self.assistant = HomeworkAssistant(root: root)
        self.root = root
        self.resources = resources
        if let path = UserDefaults.standard.string(forKey: "attachmentFolder"), path.hasPrefix("/") {
            attachmentFolder = URL(fileURLWithPath: path, isDirectory: true)
        }
        let data = UserDefaults.standard.data(forKey: "filters")
        filters = data.flatMap { try? JSONDecoder().decode(AssignmentFilters.self, from: $0) } ?? AssignmentFilters()
        automatic = UserDefaults.standard.object(forKey: "automatic") as? Bool ?? true
        floatingTimetable = UserDefaults.standard.object(forKey: "floatingTimetable") as? Bool ?? (resources == nil)
        var globals = Set(UserDefaults.standard.stringArray(forKey: "pinnedAssignmentsGlobal") ?? [])
        filterPins = Set(UserDefaults.standard.stringArray(forKey: "pinnedAssignmentsFiltered") ?? [])
        if let legacy = UserDefaults.standard.stringArray(forKey: "pinnedAssignments"), !legacy.isEmpty {
            globals.formUnion(legacy)
            UserDefaults.standard.set(globals.sorted(), forKey: "pinnedAssignmentsGlobal")
            UserDefaults.standard.removeObject(forKey: "pinnedAssignments")
        }
        globalPins = globals
        inProgressID = UserDefaults.standard.string(forKey: "workInProgressID")
        watchDownloads = UserDefaults.standard.object(forKey: "watchDownloadsForAirDrop") as? Bool ?? false
        if let cached = try? Data(contentsOf: root.appendingPathComponent("data/timetable.json")) {
            snapshot.timetable = try? Self.backendDecoder().decode(Timetable.self, from: cached)
            snapshot.timetable?.courses.removeAll { !CourseVisibility.includes($0.title) }
        }
        syncWidgetMirror()
        configureInbox()
    }

    private var candidates: [Assignment]?
    private var searchText: [String]?
    private var cachedRows: [Assignment]?

    private func invalidateRows() {
        candidates = nil
        searchText = nil
        cachedRows = nil
        cachedSections = nil
    }

    // Search is a stable subset of the filtered, sorted rows. Keep both the
    // order and the joined strings while the user types or clears the query.
    private func applySearch() {
        guard let candidates else { return }
        let query = filters.search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched: [Assignment]
        if query.isEmpty {
            matched = candidates
        } else {
            if searchText == nil { searchText = candidates.map(\.searchable) }
            matched = zip(candidates, searchText ?? []).compactMap { task, text in
                text.localizedStandardContains(query) ? task : nil
            }
        }
        if cachedRows != matched {
            cachedRows = matched
            cachedSections = nil
        }
    }
    private var cachedSections: [TaskDay]?
    var sidebarSections: [TaskDay] {
        if let cachedSections { return cachedSections }
        let result = sidebarSort.sections(rows: rows, pins: pinnedTasks, now: now)
        cachedSections = result
        return result
    }
    var rows: [Assignment] {
        if let cachedRows { return cachedRows }
        candidates = filters.withoutSearch.apply(to: snapshot.tasks, now: now)
        applySearch()
        return cachedRows ?? []
    }
    var pendingCount: Int { rows.reduce(0) { $0 + ($1.pending ? 1 : 0) } }
    var selectedTask: Assignment? { snapshot.tasks.first { $0.id == selectedID } }
    var globalPinnedTasks: [Assignment] {
        guard !globalPins.isEmpty else { return [] }
        return Self.pinnedOrder(snapshot.tasks.filter { globalPins.contains($0.id) && filters.completion.includes($0) })
    }
    var pinnedTasks: [Assignment] {
        guard !filterPins.isEmpty else { return globalPinnedTasks }
        return globalPinnedTasks + rows.filter { filterPins.contains($0.id) && !globalPins.contains($0.id) }
    }

    private static func pinnedOrder(_ tasks: [Assignment]) -> [Assignment] {
        tasks.sorted { left, right in
            if left.assignedDay != right.assignedDay { return (left.assignedDay ?? "") > (right.assignedDay ?? "") }
            let leftDue = Beijing.parse(left.due) ?? .distantFuture
            let rightDue = Beijing.parse(right.due) ?? .distantFuture
            if leftDue != rightDue { return leftDue < rightDue }
            return left.id < right.id
        }
    }

    func pinState(_ id: String) -> PinScope? {
        if globalPins.contains(id) { return .global }
        if filterPins.contains(id) { return .filtered }
        return nil
    }

    func setPin(_ id: String, scope: PinScope) {
        globalPins.remove(id)
        filterPins.remove(id)
        switch scope {
        case .global: globalPins.insert(id)
        case .filtered: filterPins.insert(id)
        }
        keepSelection()
        publishWidgets()
    }

    func unpin(_ id: String) {
        globalPins.remove(id)
        filterPins.remove(id)
        keepSelection()
        publishWidgets()
    }

    var needsSetup: Bool { !loading && !snapshot.hasSession && !snapshot.autoLogin }
    var currentLesson: SchoolLesson? { snapshot.timetable?.current(at: now) }
    var nextLesson: SchoolLesson? { snapshot.timetable?.next(after: now) }
    var timetableCoversToday: Bool { snapshot.timetable?.covers(now) == true }
    private var cachedCourses: [(id: String, label: String)]?
    var courses: [(id: String, label: String)] {
        if let cachedCourses { return cachedCourses }
        var values = [String: String]()
        for task in snapshot.tasks { values[task.course] = task.subject }
        let result = values.map { (id: $0.key, label: $0.value) }.sorted {
            $0.label.localizedStandardCompare($1.label) == .orderedAscending
        }
        cachedCourses = result
        return result
    }

    var inSchedule: Bool { Self.inSchedule(at: now) }

    private static func inSchedule(at date: Date) -> Bool {
        let parts = Beijing.calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let weekday = parts.weekday, let hour = parts.hour, let minute = parts.minute else { return false }
        return (2...6).contains(weekday) && ((8..<20).contains(hour) || (hour == 20 && minute == 0))
    }

    var syncRecoveryHint: String? {
        guard !needsLogin, let retry = Beijing.parse(snapshot.retryAt) else { return nil }
        let chinese = defaults.string(forKey: "interfaceLanguage") != "en"
        if working == "sync" { return chinese ? "正在重试…" : "Retrying…" }
        if !automatic { return chinese ? "自动重试已暂停" : "Automatic retry paused" }
        if !inSchedule || !Self.inSchedule(at: max(now, retry)) {
            return chinese ? "将在同步时段重试" : "Will retry during sync hours"
        }
        let seconds = retry.timeIntervalSince(now)
        if seconds <= 0 { return chinese ? "等待自动重试" : "Waiting to retry" }
        if seconds < 60 {
            let remaining = Int(seconds.rounded(.up))
            return chinese ? "约 \(remaining) 秒后自动重试" : "Retrying in about \(remaining) seconds"
        }
        let time = Beijing.clock(retry)
        return chinese ? "预计 \(time) 自动重试" : "Retry scheduled for \(time)"
    }

    func start() {
        if timer == nil {
            Task { _ = await WidgetRegistration.shared.ensureRegistered() }
            schedulePulse()
        }
        guard process == nil else { return }
        do {
            try connect()
            nextPoll = .distantPast
            pulse()
        } catch {
            loading = false
            syncIssue = error.localizedDescription
            reconnectAt = Date().addingTimeInterval(30)
            nextPoll = reconnectAt
            schedulePulse()
        }
    }

    func stop() {
        focusRefresh?.cancel()
        inbox.stop()
        timer?.invalidate()
        timer = nil
        attachmentCopyJob?.cancel()
        stopBackend()
    }

    private func stopBackend() {
        try? input?.close()
        if let process, process.isRunning { process.interrupt() }
        process = nil
        input = nil
    }

    func languageChanged() {
        cachedCourses = nil
        publishWidgets()
        nextPoll = .distantPast
        if timer != nil { pulse() }
    }

    func refreshVisiblePage(woke: Bool = false) {
        guard timer != nil else { return }
        if woke {
            nextMirrorCheck = .distantPast
            nextPoll = .distantPast
            WidgetCenter.shared.reloadAllTimelines()
        }
        switch page {
        case .grades: pendingFocus = "grades"
        case .timetable: pendingFocus = "timetable"
        case .assignments, .planner: pendingFocus = nil
        }
        pulse()
    }

    // The service still decides which school requests are due. Wake earlier for
    // a lesson, a deadline, a retry, or deferred foreground work.
    private func schedulePulse() {
        let current = Date()
        var due = nextClockCheck
        if !requesting && !settingsOpen && !schoolLoginOpen {
            due = min(due, nextPoll)
        }
        let fire = max(current.addingTimeInterval(0.1), due)
        if let timer, timer.isValid, abs(timer.fireDate.timeIntervalSince(fire)) < 0.05 { return }
        timer?.invalidate()
        let ticker = Timer(fire: fire, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.timer != nil else { return }
                self.pulse()
            }
        }
        ticker.tolerance = 0.15
        timer = ticker
        RunLoop.main.add(ticker, forMode: .common)
    }

    func pulse() {
        let current = Date()
        defer { if timer != nil { schedulePulse() } }
        let clockChanged = current < now || current >= nextClockCheck
        if clockChanged {
            if current < now { nextPoll = current }
            now = current
            nextClockCheck = snapshot.nextClockChange(after: current)
            keepSelection()
            if !loading { assistant.update(snapshot.tasks) }
        }
        if clockChanged || current >= nextMirrorCheck { publishWidgets() }
        guard !requesting, !settingsOpen, !schoolLoginOpen, current >= nextPoll || pendingFocus != nil else { return }
        if process == nil, automatic, current >= reconnectAt {
            do { try connect() }
            catch {
                syncIssue = error.localizedDescription
                reconnectAt = current.addingTimeInterval(30)
            }
        }
        let canRefresh = automatic && !loading && !needsSetup
        // A local poll checks for changes on disk. Completed syncs get a short
        // follow-up so pending grades and timetable work need not wait a minute.
        nextPoll = current.addingTimeInterval(canRefresh ? (inSchedule ? 15 : 30) : 60)
        if let retry = Beijing.parse(snapshot.retryAt), retry > current, canRefresh {
            nextPoll = min(nextPoll, retry)
        }
        if process == nil, automatic { nextPoll = max(current.addingTimeInterval(1), reconnectAt) }
        if send(["action": "poll", "automatic": canRefresh, "focus": pendingFocus ?? "",
                 "language": defaults.string(forKey: "interfaceLanguage") ?? "zh-Hans"]) {
            if canRefresh || !automatic || needsSetup { pendingFocus = nil }
        }
    }

    func sync() {
        if needsSetup {
            settingsOpen = true
            return
        }
        guard !requesting else {
            if working != "sync" { refreshAfterRequest = true }
            return
        }
        if process == nil { start() }
        if requesting {
            refreshAfterRequest = true
        } else {
            send(["action": "sync"])
        }
    }

    func refreshTimetable() {
        if needsSetup {
            settingsOpen = true
            return
        }
        if process == nil { start() }
        guard process != nil else {
            timetableIssue = syncIssue
            return
        }
        if requesting {
            if working != "timetable" { timetableAfterRequest = true }
        } else {
            send(["action": "timetable"])
        }
    }

    func syncSemesterGrades() {
        guard gradePhase == .idle else { return }
        if needsSetup { settingsOpen = true; return }
        gradeIssue = nil
        guard gradePhase.request(busy: requesting) else { return }
        do {
            if process == nil { try connect() }
            if !send(["action": "grades"]) {
                gradePhase = .idle
                gradeIssue = "The grade sync service stopped. Try again."
            }
        } catch {
            gradePhase = .idle
            gradeIssue = error.localizedDescription
        }
    }

    func importGradeDump(_ folder: URL) {
        guard !requesting else { return }
        do {
            if process == nil { try connect() }
            gradeIssue = nil
            if !send(["action": "import-grade-dump", "path": folder.path]) {
                gradeIssue = "The grade sync service stopped. Try again."
            }
        } catch { gradeIssue = error.localizedDescription }
    }
    func saveGradeImport(_ records: [ImportedGrade], term: String) throws {
        var next = importedGrades
        next.terms[term] = records
        try next.save(in: root)
        importedGrades = next
    }

    func copyGradeDiagnostics() {
        let book = snapshot.gradeBook
        let rows = book?.records ?? []
        let categoryGroups = Dictionary(grouping: rows, by: \.course).values.reduce(0) {
            $0 + Set($1.map(\.group)).count
        }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let status = gradeIssue ?? book?.syncIssue ?? "—"
        let lines = ["作业速览 \(version) · 成绩同步诊断", "学期：\(book?.startDay ?? "—") 至 \(book?.endDay ?? "—")",
                     "最近尝试：\(book?.lastAttemptAt ?? "—")", "上次成功：\(book?.checkedAt ?? "—")",
                     "学校返回条数：\(book?.sourcePublishedCount.map(String.init) ?? "—")",
                     "当前可读：\(rows.count) 项，\(Set(rows.map(\.course)).count) 科，\(categoryGroups) 个科目与类别组合",
                     "同步状态：\(status)"]
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    func configure(name: String, password: String) -> Bool {
        guard !requesting else { return false }
        settingsIssue = nil
        settingsNotice = nil
        return sendLoginRequest(["action": "configure", "name": name, "password": password])
    }

    func verifyLogin() {
        settingsIssue = nil
        settingsNotice = nil
        schoolLoginOpen = true
    }

    func saveBrowserSession(_ cookies: [[String: Any]]) {
        guard !requesting, !cookies.isEmpty else { return }
        settingsIssue = nil
        sendLoginRequest(["action": "verify", "cookies": cookies])
    }

    @discardableResult
    private func sendLoginRequest(_ request: [String: Any]) -> Bool {
        do {
            if process == nil { try connect() }
            if send(request) { return true }
            settingsIssue = "The sync service stopped. Try verifying again."
        } catch {
            settingsIssue = error.localizedDescription
        }
        return false
    }

    func resetFilters() {
        var defaults = AssignmentFilters()
        defaults.range = filters.range
        filters = defaults
    }

    func exportChecklist() {
        let tasks = rows
        guard tasks.contains(where: \.pending) else { return }
        let chinese = defaults.string(forKey: "interfaceLanguage") != "en"
        let text = MarkdownChecklist.text(tasks: tasks, range: filters.effectiveRange, now: now, inChinese: chinese)
        let panel = NSSavePanel()
        panel.title = chinese ? "导出作业待办" : "Export Assignment To-Do List"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = (chinese ? "作业待办-" : "Assignment-To-Do-") + "\(Beijing.day(now)).md"
        panel.canCreateDirectories = true
        let write: (NSApplication.ModalResponse) -> Void = { [weak self] result in
            guard result == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                self?.showError("Could not save the to-do list.", detail: error.localizedDescription)
            }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: write)
        } else {
            panel.begin(completionHandler: write)
        }
    }

    func localURL(for attachment: Attachment, in task: Assignment) -> URL? {
        guard let source = AttachmentLibrary.source(for: attachment, in: root) else { return nil }
        let copy = AttachmentLibrary.copies(for: task, in: root, to: attachmentFolder).first { $0.source == source }
        return copy.flatMap { AttachmentLibrary.readableCopy($0, in: attachmentFolder) } ?? source
    }

    func chooseAttachmentFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = attachmentFolder
        panel.begin { [weak self] response in
            guard response == .OK, let folder = panel.url else { return }
            self?.setAttachmentFolder(folder)
        }
    }

    func resetAttachmentFolder() { setAttachmentFolder(nil) }

    private func setAttachmentFolder(_ folder: URL?) {
        defaults.set(folder?.path, forKey: "attachmentFolder")
        attachmentFolder = folder ?? AttachmentLibrary.defaultFolder
        attachmentIssue = nil
        updateAttachmentLibrary(force: true)
    }

    func openAttachmentFolder() {
        do {
            try FileManager.default.createDirectory(at: attachmentFolder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            updateAttachmentLibrary(force: true)
            open(attachmentFolder)
        } catch { attachmentIssue = error.localizedDescription }
    }

    func revealAttachment(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    private func updateAttachmentLibrary(force: Bool = false) {
        let folder = attachmentFolder
        let root = self.root
        let tasks = snapshot.tasks
        let previous = plannedAttachmentCopies
        attachmentGeneration += 1
        let generation = attachmentGeneration
        attachmentCopyJob?.cancel()
        attachmentCopyJob = Task.detached(priority: .utility) { [weak self] in
            var copies = Set<AttachmentCopy>()
            for task in tasks where !task.attachments.isEmpty {
                guard !Task.isCancelled else { return }
                copies.formUnion(AttachmentLibrary.copies(for: task, in: root, to: folder))
            }
            guard force || copies != previous else { return }
            var failed: String?
            for copy in copies {
                guard !Task.isCancelled else { return }
                do { try AttachmentLibrary.makeCopy(copy, in: folder) }
                catch { failed = error.localizedDescription }
            }
            guard !Task.isCancelled else { return }
            await self?.finishAttachmentCopies(generation: generation, copies: copies, issue: failed)
        }
    }

    private func finishAttachmentCopies(generation: Int, copies: Set<AttachmentCopy>, issue: String?) {
        guard attachmentGeneration == generation else { return }
        if issue == nil { plannedAttachmentCopies = copies }
        attachmentIssue = issue
    }

    func open(_ url: URL) {
        if MarkdownFile.accepts(url) { MarkdownReader.shared.open(url); return }
        if !NSWorkspace.shared.open(url) { showError("Could not open the file or link.", detail: nil) }
    }

    func copy(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    private func keepSelection() {
        let visible = rows
        if let selectedID,
           visible.contains(where: { $0.id == selectedID }) ||
            globalPinnedTasks.contains(where: { $0.id == selectedID }) ||
            (linkedAssignmentID == selectedID && selectedTask != nil) { return }
        let next = sidebarSections.first?.tasks.first?.id
        if selectedID != next { selectAndReveal(next) }
    }

    func openAssignment(_ id: String?) {
        page = .assignments
        guard let id, !id.isEmpty else { return }
        pendingAssignmentID = id
        selectPendingAssignment()
    }

    private func selectPendingAssignment() {
        guard let id = pendingAssignmentID, snapshot.tasks.contains(where: { $0.id == id }) else { return }
        pendingAssignmentID = nil
        linkedAssignmentID = id
        selectAndReveal(id)
    }

    private func canEdit(_ id: String) -> Bool {
        snapshot.tasks.first { $0.id == id }?.isGraded == false
    }

    func setCompletion(_ finished: Bool?, for id: String) {
        guard canEdit(id) else { return }
        completionOverrides[id] = finished
        defaults.set(completionOverrides, forKey: "homeworkFinishedOverrides")
        snapshot.tasks = resolvedTasks()
        keepSelection()
        publishWidgets()
        assistant.update(snapshot.tasks)
    }

    private func resolvedTasks() -> [Assignment] {
        schoolTasks.map { $0.resolvingCompletion(completionOverrides[$0.id]) }
    }

    func publishWidgets(force: Bool = false) {
        guard !loading else { return }
        let pins = pinnedTasks
        var data = WidgetSnapshot(theme: DeskTheme.current.rawValue,
            language: defaults.string(forKey: "interfaceLanguage") ?? "zh-Hans",
            timetable: snapshot.timetable,
            pins: pins.prefix(3).map { WidgetAssignment(id: $0.id, title: $0.title,
                subject: $0.subject, due: Beijing.parse($0.due), pending: $0.pending) },
            pinCount: pins.count)
        // Keep dated, unfinished work independently of the assignments screen's filters.
        // Pins take priority, with the closest upcoming due time first within each group.
        let pinnedIDs = globalPins.union(filterPins)
        data.deadlines = snapshot.tasks.compactMap { task -> WidgetAssignment? in
            guard task.pending, let due = Beijing.parse(task.due), due > now else { return nil }
            return WidgetAssignment(id: task.id, title: task.title, subject: task.subject, due: due, pending: true)
        }.sorted { left, right in
            if pinnedIDs.contains(left.id) != pinnedIDs.contains(right.id) { return pinnedIDs.contains(left.id) }
            if left.due != right.due { return left.due! < right.due! }
            return left.id < right.id
        }.prefix(32).map { $0 }
        data.preferredContent = defaults.string(forKey: "widgetContent") ?? "deadlines"
        data.secondContent = defaults.string(forKey: "secondWidgetContent") ?? "gpa"
        data.slots = [:]
        for slot in ["1", "2"] {
            let scope = defaults.string(forKey: "widgetPinScope" + slot)
            let chosen: [Assignment]
            switch scope {
            case "global": chosen = globalPinnedTasks
            case "filtered": chosen = rows.filter { filterPins.contains($0.id) }
            case "single":
                let id = defaults.string(forKey: "widgetTask" + slot)
                chosen = snapshot.tasks.filter { $0.id == id }
            default: chosen = pins
            }
            data.slots?[slot] = WidgetSlotAppearance(
                color: defaults.string(forKey: "widgetColor" + slot) ?? "theme",
                pins: chosen.prefix(3).map {
                    WidgetAssignment(id: $0.id, title: $0.title, subject: $0.subject, due: Beijing.parse($0.due), pending: $0.pending)
                }, count: chosen.count)
        }
        data.gpa = widgetGPA()
        let path = WidgetSnapshot.file(in: root)
        guard let encoded = try? data.encoded() else { return }
        let changed = encoded != publishedWidgetData
        let current = Date()
        guard force || changed || current >= nextMirrorCheck else { return }
        do {
            let mirror = Self.widgetMirror
            let repaired = try WidgetSnapshot.publish(encoded, account: path, mirror: mirror)
            if !force, let previous = publishedWidgetData, !repaired,
               let old = try? WidgetSnapshot.decode(from: previous) {
                for kind in data.changedKinds(since: old) {
                    WidgetCenter.shared.reloadTimelines(ofKind: kind)
                }
            } else {
                WidgetCenter.shared.reloadAllTimelines()
            }
            publishedWidgetData = encoded
            nextMirrorCheck = current.addingTimeInterval(60)
        } catch {
            // Keep the last readable widget snapshot and retry on the next pulse.
        }
    }

    static var widgetMirror: URL {
        Accounts.base.appendingPathComponent("data/widgets.json")
    }

    /// Keep the sandbox-readable mirror in step with the active account at launch.
    private func syncWidgetMirror() {
        let files = FileManager.default
        let source = WidgetSnapshot.file(in: root)
        let mirror = Self.widgetMirror
        if let data = try? Data(contentsOf: source) {
            try? files.createDirectory(at: mirror.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: mirror, options: .atomic)
        } else if files.fileExists(atPath: mirror.path) {
            try? files.removeItem(at: mirror)
        }
    }

    var downloadsFolder: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    var inProgressTask: Assignment? { snapshot.tasks.first { $0.id == inProgressID } }

    func isInProgress(_ id: String) -> Bool { inProgressID == id }

    func setInProgress(_ id: String?) {
        if let id, !canEdit(id) { return }
        inProgressID = id
        if id == nil { dropNotice = nil }
        // Marking work turns collection on unless the user has turned it off before.
        if id != nil, defaults.object(forKey: "watchDownloadsForAirDrop") == nil {
            watchDownloads = true
            dropNoticeTask = id
            dropNotice = "AirDropped files in Downloads will join this assignment."
        }
    }

    func submissionFolder(_ id: String) -> URL {
        root.appendingPathComponent("data/submissions/\(id)", isDirectory: true)
    }

    func submissionFiles(_ id: String) -> [URL] {
        let folder = submissionFolder(id)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map { folder.appendingPathComponent($0) }
    }

    @discardableResult
    func addSubmissionFiles(_ urls: [URL], to id: String) -> (added: Int, skipped: Int) {
        guard canEdit(id) else { return (0, urls.count) }
        let folder = submissionFolder(id)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var added = 0, skipped = 0
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize, size > 0, size <= 100_000_000 else { skipped += 1; continue }
            let raw = url.lastPathComponent.replacingOccurrences(of: "/", with: "-")
            let name = raw.isEmpty ? "File" : raw
            var target = folder.appendingPathComponent(name)
            var index = 2
            while FileManager.default.fileExists(atPath: target.path) {
                let base = (name as NSString).deletingPathExtension
                let ext = (name as NSString).pathExtension
                target = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)")
                index += 1
            }
            do {
                try FileManager.default.copyItem(at: url, to: target)
                submissionDraft(id).select(target, true)
                added += 1
            } catch { skipped += 1 }
        }
        if added > 0 {
            clearSubmitNotice(id)
            submissionRevision += 1
        }
        return (added, skipped)
    }

    func removeSubmissionFile(_ url: URL, from id: String) {
        guard canEdit(id), pendingSubmitID != id else { return }
        try? FileManager.default.removeItem(at: url)
        clearSubmitNotice(id)
        submissionRevision += 1
    }

    func revealSubmissionFolder(_ id: String) {
        let folder = submissionFolder(id)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    func chooseSubmissionFiles(for id: String) {
        guard canEdit(id) else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "Choose files to stage for this assignment"
        panel.begin { [weak self] response in
            guard response == .OK, let self else { return }
            let result = self.addSubmissionFiles(panel.urls, to: id)
            if result.skipped > 0 {
                self.dropNotice = "Added \(result.added), skipped \(result.skipped) unsupported files."
            }
        }
    }

    func submissionDraft(_ id: String) -> SubmissionDraft {
        if let draft = drafts[id] { return draft }
        let draft = SubmissionDraft()
        drafts[id] = draft
        return draft
    }

    func receipt(for id: String) -> SubmissionReceipt? {
        let cached = snapshot.submissionRecords?[id]
        guard let live = liveReceipts[id] else { return cached }
        if let cached, cached.checkedAt > live.checkedAt { return cached }
        return live
    }

    func reviewing(_ id: String) -> Bool { reviewID == id || nextReviewID == id }

    func clearSubmitNotice(_ id: String) {
        if submitNotices[id] != nil && unconfirmedSubmissions[id] == nil { submitNotices[id] = nil }
    }

    func reviewSubmission(_ id: String) {
        guard canEdit(id), !submitting, !reviewing(id) else { return }
        nextReviewID = id
        startReviewIfIdle()
    }

    private func startReviewIfIdle() {
        guard !requesting, let id = nextReviewID else { return }
        nextReviewID = nil
        guard selectedID == id, canEdit(id) else { return }
        if process == nil {
            do { try connect() } catch {
                submitNotices[id] = SubmitNotice(text: error.localizedDescription, ok: false)
                return
            }
        }
        reviewID = id
        if !send(["action": "review-submission", "task": id]) {
            reviewID = nil
            submitNotices[id] = SubmitNotice(text: "The sync service stopped. Try again.", ok: false)
        }
    }

    func submitToSchool(_ submission: SchoolSubmission) {
        let id = submission.taskID
        guard !submitting, selectedID == id,
              let task = snapshot.tasks.first(where: { $0.id == id }), !task.isGraded else { return }
        let draft = submissionDraft(id)
        let latest = receipt(for: id)
        guard submission.valid, !reviewing(id), unconfirmedSubmissions[id] == nil, !draft.needsChoice(latest),
              submission == draft.plan(task: task, staged: submissionFiles(id), receipt: latest) else {
            submitNotices[id] = SubmitNotice(text: "Submission changed. Review the answer and files, then confirm again.", ok: false)
            return
        }
        guard !requesting else {
            submitNotices[id] = SubmitNotice(text: "Sync in progress. Confirm again when it finishes.", ok: false)
            return
        }
        if process == nil {
            do { try connect() } catch {
                submitNotices[id] = SubmitNotice(text: error.localizedDescription, ok: false)
                return
            }
        }
        submitting = true
        pendingPlan = submission
        submitNotices[id] = nil
        if !send(submission.request(root: root)) {
            submitting = false
            pendingPlan = nil
            if submitNotices[id] == nil {
                submitNotices[id] = SubmitNotice(text: "The sync service stopped. Try again.", ok: false)
            }
        }
    }

    private func finishSubmission(_ event: BackendEvent) {
        guard let plan = pendingPlan else { return }
        let id = plan.taskID
        pendingPlan = nil
        submitting = false
        if let receipt = event.receipt { liveReceipts[id] = receipt }
        if let error = event.error {
            if event.unconfirmed == true { unconfirmedSubmissions[id] = plan }
            submitNotices[id] = SubmitNotice(text: error, ok: false)
            return
        }
        if plan.matches(event.receipt) {
            submissionDraft(id).saved(plan)
            submitNotices[id] = SubmitNotice(text: "Submitted to the school.", ok: true)
        } else {
            unconfirmedSubmissions[id] = plan
            submitNotices[id] = SubmitNotice(text: "Schoolis accepted the request. Refresh and check the saved answer and files before resubmitting.", ok: false)
        }
        submissionRevision += 1
        // Refresh task status after displaying the receipt. A refresh failure must never replay Save.
        refreshAfterRequest = true
    }

    func dropFiles(_ providers: [NSItemProvider], for id: String) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in providers {
            guard provider.canLoadObject(ofClass: URL.self) else { continue }
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    lock.lock(); urls.append(url); lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self, !urls.isEmpty else { return }
            let result = self.addSubmissionFiles(urls, to: id)
            if result.skipped > 0 {
                self.dropNotice = "Added \(result.added), skipped \(result.skipped) unsupported files."
            }
        }
    }

    private func configureInbox() {
        inbox.onAccessFailure = { [weak self] in
            self?.dropNotice = "Cannot read the Downloads folder. Allow 作业速览 in System Settings → Privacy & Security → Files and Folders, then switch this on again."
        }
        inbox.onNewFiles = { [weak self] urls in
            guard let self else { return }
            guard let id = self.inProgressID else {
                self.dropNotice = "Received \(urls.count) file(s). Mark an assignment as in progress to collect them."
                self.dropNoticeTask = nil
                return
            }
            let result = self.addSubmissionFiles(urls, to: id)
            self.dropNoticeTask = id
            self.dropNotice = result.skipped > 0
                ? "Added \(result.added) file(s), skipped \(result.skipped)."
                : "Added \(result.added) file(s) to the assignment you are writing."
        }
        inbox.setEnabled(watchDownloads, folder: downloadsFolder)
    }

    private func widgetGPA() -> WidgetGPA {
        let book = snapshot.gradeBook
        return WidgetGPA(schoolValue: book?.schoolGpa,
                         checkedAt: Beijing.parse(book?.dynamic?.checkedAt ?? book?.checkedAt))
    }

    private func showError(_ text: String, detail: String?) {
        let alert = NSAlert()
        alert.messageText = text
        alert.informativeText = detail ?? ""
        alert.alertStyle = .warning
        if let window = NSApp.keyWindow { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    private func connect() throws {
        guard let resources else {
            throw NSError(domain: "AssignmentStore", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The app is incomplete. Run the installer again."
            ])
        }
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        let files = FileManager.default
        let backend = resources.appendingPathComponent("Backend/desktop_bridge.py")
        let runtime = resources.appendingPathComponent("Python/\(architecture)")
        let python = runtime.appendingPathComponent("bin/python3.13")
        guard files.fileExists(atPath: backend.path), files.isExecutableFile(atPath: python.path) else {
            throw NSError(domain: "AssignmentStore", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "The sync module is incomplete. Run the installer again."
            ])
        }
        try files.createDirectory(at: root, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        var environment = ProcessInfo.processInfo.environment
        environment["SP_ASSIGNMENTS_HOME"] = root.path
        environment["SP_ASSIGNMENTS_ACCOUNT"] = Accounts.activeID
        environment["SP_ASSIGNMENTS_MODEL_DIR"] = resources.appendingPathComponent("Models/en-zh").path
        environment["SSL_CERT_FILE"] = runtime.appendingPathComponent("lib/python3.13/site-packages/certifi/cacert.pem").path
        let child = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        child.executableURL = python
        child.arguments = ["-E", "-s", "-B", "-u", backend.path]
        child.currentDirectoryURL = root
        child.environment = environment
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = FileHandle.nullDevice
        try child.run()
        process = child
        input = stdin.fileHandleForWriting
        let reader = stdout.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak child] in
            let decoder = Self.backendDecoder()
            var buffer = Data()
            while true {
                let data = reader.availableData
                if data.isEmpty { break }
                buffer.append(data)
                while let end = buffer.firstIndex(of: 0x0a) {
                    let line = Data(buffer[..<end])
                    buffer.removeSubrange(...end)
                    guard let event = try? decoder.decode(BackendEvent.self, from: line) else { continue }
                    DispatchQueue.main.async {
                        guard let self, let child, self.process === child else { return }
                        self.receive(event)
                    }
                }
            }
            DispatchQueue.main.async {
                guard let self, let child, self.process === child else { return }
                self.disconnected()
            }
        }
    }

    private nonisolated static func backendDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    @discardableResult
    private func send(_ request: [String: Any]) -> Bool {
        guard let input else { return false }
        do {
            var data = try JSONSerialization.data(withJSONObject: request)
            data.append(0x0a)
            try input.write(contentsOf: data)
            requestedAction = request["action"] as? String
            requesting = true
            return true
        } catch {
            disconnected()
            return false
        }
    }

    private func disconnected() {
        guard process != nil else { return }
        if let id = pendingSubmitID {
            submitting = false
            unconfirmedSubmissions[id] = pendingPlan
            pendingPlan = nil
            submitNotices[id] = SubmitNotice(text: "Submission status unknown. Check the school site before resubmitting.", ok: false)
        }
        for id in [reviewID, nextReviewID].compactMap({ $0 }) {
            submitNotices[id] = SubmitNotice(text: "The sync service stopped. Try again.", ok: false)
        }
        reviewID = nil
        nextReviewID = nil
        if requestedAction == "configure" || requestedAction == "verify" {
            settingsIssue = "The sync service stopped. Try verifying again."
        }
        if gradePhase != .idle || requestedAction == "import-grade-dump" {
            gradeIssue = "The grade sync service stopped. Try again."
        }
        gradePhase = .idle
        requestedAction = nil
        reconnectAt = Date().addingTimeInterval(15)
        stopBackend()
        nextPoll = reconnectAt
        requesting = false
        if timer != nil { schedulePulse() }
        loading = false
        working = nil
        refreshAfterRequest = false
        timetableAfterRequest = false
        timetableIssue = "The timetable sync service stopped. Click Refresh Timetable to try again."
        syncIssue = "The sync service stopped. Click Sync Now to try again."
    }

    private func receive(_ event: BackendEvent) {
        switch event.event {
        case "snapshot":
            guard let data = event.data else { return }
            let visibility = CourseVisibility()
            schoolTasks = data.tasks.filter { visibility.allows($0.course, $0.subject) }
            var resolved = data
            resolved.timetable?.courses.removeAll { !visibility.allows($0.title) }
            resolved.gradeBook?.schoolScores?.removeAll { !visibility.allows($0.course, $0.subject) }
            resolved.gradeBook?.records.removeAll { !visibility.allows($0.course, $0.subject) }
            resolved.tasks = resolvedTasks()
            let current = Date()
            let tasksChanged = resolved.tasks != snapshot.tasks
            let initial = loading
            if tasksChanged || resolved.needsClockUpdate(from: now, to: current) {
                now = current
            }
            snapshot = resolved
            if inProgressTask?.isGraded == true { setInProgress(nil) }
            if syncIssue != data.syncError { syncIssue = data.syncError }
            if needsLogin != data.requiresLogin { needsLogin = data.requiresLogin }
            if loading { loading = false }
            selectPendingAssignment()
            keepSelection()
            publishWidgets()
            if tasksChanged || initial {
                updateAttachmentLibrary()
                assistant.update(snapshot.tasks)
            }
            if initial && automatic { nextPoll = current }
            if timer != nil { schedulePulse() }
        case "working":
            working = event.operation
            if working == "grades" {
                gradeIssue = nil
                gradePhase = .summary
            }
        case "grade-progress":
            guard working == "grades" else { return }
            switch event.stage {
            case "records": gradePhase = .records
            case "projects": gradePhase = .projects
            default: break
            }
        case "finished":
            defer { if timer != nil { schedulePulse() } }
            if automatic && (loading || pendingFocus != nil || ["grades", "timetable", "sync"].contains(event.operation ?? "")) {
                nextPoll = min(nextPoll, Date().addingTimeInterval(pendingFocus != nil ? 0.1 : 4))
            }
            requesting = false
            requestedAction = nil
            if working != nil { working = nil }
            if loading { loading = false }
            if event.operation == "configure" || event.operation == "verify" {
                settingsIssue = event.error
                if event.error == nil {
                    if event.operation == "verify" { schoolLoginOpen = false }
                    settingsNotice = event.operation == "configure" ? "Automatic login is enabled." : "School session updated."
                    syncIssue = nil
                    needsLogin = false
                    refreshAfterRequest = true
                }
            } else if event.operation == "review-submission" {
                if let id = reviewID {
                    if let receipt = event.receipt {
                        liveReceipts[id] = receipt
                        if let previous = unconfirmedSubmissions.removeValue(forKey: id), previous.matches(receipt) {
                            submissionDraft(id).saved(previous)
                            submitNotices[id] = SubmitNotice(text: "Submitted to the school.", ok: true)
                        } else {
                            submitNotices[id] = nil
                        }
                    } else {
                        submitNotices[id] = SubmitNotice(text: event.error ?? "Could not read the Schoolis submission.", ok: false)
                    }
                }
                reviewID = nil
            } else if event.operation == "submit" {
                finishSubmission(event)
            } else if event.operation == "grades" || event.operation == "import-grade-dump" {
                gradeIssue = event.error
            } else if let error = event.error {
                if event.operation != "timetable" {
                    syncIssue = error
                    needsLogin = event.requiresLogin == true
                }
            }
            if event.operation == "timetable" {
                timetableIssue = event.error
                timetableNeedsLogin = event.requiresLogin == true
                timetableAfterRequest = false
            }
            let wasQueued = gradePhase == .queued
            let startGrades = (wasQueued || event.operation == "grades") &&
                gradePhase.finish(operation: event.operation, requiresLogin: event.requiresLogin == true)
            if wasQueued && event.requiresLogin == true { gradeIssue = event.error }
            if startGrades {
                syncSemesterGrades()
            }
            if requesting { return }
            startReviewIfIdle()
            if requesting { return }
            if timetableAfterRequest {
                timetableAfterRequest = false
                refreshTimetable()
            } else if refreshAfterRequest {
                refreshAfterRequest = false
                sync()
            }
        default:
            break
        }
    }
}
