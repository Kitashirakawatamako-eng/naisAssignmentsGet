import Foundation

enum DateRange: String, CaseIterable, Codable, Identifiable {
    case today = "Today", yesterday = "Yesterday", three = "Last 3 Days", seven = "Last 7 Days", month = "This Month", all = "All Dates"
    var id: Self { self }

    func contains(_ day: String?, relativeTo now: Date) -> Bool {
        predicate(relativeTo: now)(day)
    }

    // Construct the Beijing day bounds once for the whole list.
    func predicate(relativeTo now: Date) -> (String?) -> Bool {
        if self == .all { return { _ in true } }
        let today = Beijing.day(now)
        if self == .month {
            let month = String(today.prefix(7))
            return { $0?.hasPrefix(month) ?? true }
        }
        let startOffset = self == .seven ? -6 : self == .three ? -2 : self == .yesterday ? -1 : 0
        let start = Beijing.day(Beijing.calendar.date(byAdding: .day, value: startOffset, to: now) ?? now)
        let end = self == .yesterday ? start : today
        return { day in
            guard let day else { return false }
            return day >= start && day <= end
        }
    }
}

enum TaskType: String, CaseIterable, Codable, Identifiable {
    case homework = "Homework", pending = "To Do", grades = "Grades", records = "Records", uncertain = "Needs Review"
    var id: Self { self }

    func includes(_ task: Assignment) -> Bool {
        switch self {
        case .homework: task.kind == "assignment" || task.kind == "confirm"
        case .pending: task.pending
        case .grades: task.isGraded
        case .records: task.kind == "record"
        case .uncertain: task.kind == "uncertain"
        }
    }
}

enum Submission: String, CaseIterable, Codable, Identifiable {
    case unsubmitted, submitted
    var id: Self { self }
    var label: String { self == .unsubmitted ? "Not Submitted" : "Submitted" }
}

enum AssignmentQuickFilter: String, CaseIterable, Codable, Identifiable {
    case overdue = "Overdue"
    case dueToday = "Due Today"
    case hasAttachments = "Has Attachments"
    var id: Self { self }
}

enum CompletionFilter: String, Codable, CaseIterable {
    case all = "All", unfinished = "Unfinished", finished = "Finished", local = "Done locally"

    var label: String { self == .local ? "Marked complete" : rawValue }

    func includes(_ task: Assignment) -> Bool {
        switch self {
        case .all: true
        case .unfinished: task.pending
        case .finished: !task.pending
        case .local: task.localCompletion == true
        }
    }
}

struct AssignmentFilters: Codable, Equatable {
    var completion: CompletionFilter = .all
    var range: DateRange = .today
    var types: Set<TaskType> = [.homework]
    var courses: Set<String> = []
    var submissions: Set<Submission> = []
    var quickFilters: Set<AssignmentQuickFilter> = []
    var deadlineView = false
    var search = ""

    private enum CodingKeys: String, CodingKey { case completion, range, types, courses, submissions, quickFilters, search, deadlineView }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let oldDates: [String: DateRange] = ["今天": .today, "昨天": .yesterday, "近 3 天": .three,
                                             "近 7 天": .seven, "本月": .month]
        let oldTypes: [String: TaskType] = ["作业": .homework, "待办": .pending, "成绩": .grades,
                                            "仅记录": .records, "待确认": .uncertain]
        let savedRange = try values.decodeIfPresent(String.self, forKey: .range) ?? ""
        completion = try values.decodeIfPresent(CompletionFilter.self, forKey: .completion) ?? .all
        range = DateRange(rawValue: savedRange) ?? oldDates[savedRange] ?? .today
        if let savedTypes = try values.decodeIfPresent([String].self, forKey: .types) {
            types = Set(savedTypes.compactMap { TaskType(rawValue: $0) ?? oldTypes[$0] })
        }
        courses = try values.decodeIfPresent(Set<String>.self, forKey: .courses) ?? []
        submissions = try values.decodeIfPresent(Set<Submission>.self, forKey: .submissions) ?? []
        quickFilters = try values.decodeIfPresent(Set<AssignmentQuickFilter>.self, forKey: .quickFilters) ?? []
        deadlineView = try values.decodeIfPresent(Bool.self, forKey: .deadlineView) ?? false
        search = try values.decodeIfPresent(String.self, forKey: .search) ?? ""
    }

    var semesterSearch: Self {
        var result = Self()
        result.range = .all
        result.types = []
        result.search = search
        return result
    }

    var activeCount: Int {
        (types == [.homework] ? 0 : types.count) + courses.count + submissions.count + quickFilters.count + (completion == .all ? 0 : 1)
    }

    var usesAllAssignedDates: Bool {
        deadlineView || !quickFilters.isDisjoint(with: [.overdue, .dueToday])
    }

    var effectiveRange: DateRange { usesAllAssignedDates ? .all : range }

    var withoutSearch: Self {
        var copy = self
        copy.search = ""
        return copy
    }

    func apply(to tasks: [Assignment], now: Date) -> [Assignment] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let dueFilters = quickFilters.intersection([.overdue, .dueToday])
        let inRange = effectiveRange.predicate(relativeTo: now)
        return tasks.filter { task in
            completion.includes(task)
                && inRange(task.assignedDay)
                && (types.isEmpty || types.contains { $0.includes(task) })
                && (courses.isEmpty || courses.contains(task.course))
                && (submissions.isEmpty || submissions.contains { $0.rawValue == task.submissionBucket })
                && (dueFilters.isEmpty || dueFilters.contains { filter in
                    filter == .overdue ? task.overdue(at: now) : task.dueToday(at: now)
                })
                && (!quickFilters.contains(.hasAttachments) || !task.attachments.isEmpty)
                && (query.isEmpty || task.searchable.localizedStandardContains(query))
        }.sorted { left, right in
            if deadlineView {
                if left.pending != right.pending { return left.pending }
                let a = Beijing.parse(left.due) ?? .distantFuture
                let b = Beijing.parse(right.due) ?? .distantFuture
                return a == b ? left.id < right.id : a < b
            }
            if left.assignedDay != right.assignedDay { return (left.assignedDay ?? "") > (right.assignedDay ?? "") }
            if left.pending != right.pending { return left.pending }
            let leftDue = Beijing.parse(left.due) ?? .distantFuture
            let rightDue = Beijing.parse(right.due) ?? .distantFuture
            if (leftDue < now) != (rightDue < now) { return rightDue < now }
            if leftDue != rightDue { return leftDue < rightDue }
            return left.id < right.id
        }
    }
}

enum DeadlinePriority: String, CaseIterable {
    case overdue = "Overdue", today = "Due Today", soon = "Within 72 hours", later = "Later"
    static let warningInterval: TimeInterval = 72 * 3600

    init(deadline: Date, now: Date) {
        if deadline < now { self = .overdue }
        else if deadline.timeIntervalSince(now) > Self.warningInterval { self = .later }
        else { self = Beijing.calendar.isDate(deadline, inSameDayAs: now) ? .today : .soon }
    }
}

/// The sidebar and planner share one classification. The order also fixes
/// the order of bands on a mixed day, with actionable work on the left.
enum AssignmentMarker: Int, CaseIterable {
    case overdue, today, soon, pending, submitted, completed, graded, other

    var urgent: Bool { self == .overdue || self == .today || self == .soon }

    init(_ task: Assignment, priority: DeadlinePriority?) {
        if task.isGraded { self = .graded }
        else if task.localCompletion == true { self = .completed }
        else if task.kind == "record" { self = .other }
        else if task.pending {
            switch priority {
            case .overdue: self = .overdue
            case .today: self = .today
            case .soon: self = .soon
            case .later, nil: self = .pending
            }
        } else if task.submissionBucket == "submitted" && task.status != "已归档" {
            self = .submitted
        } else {
            self = .other
        }
    }
}

struct Assignment: Decodable, Identifiable, Equatable {
    let id, course, subject, title, brief: String
    let kind, status, submissionBucket, originalTitle, original, taskType: String
    let submission, grade, assignedDay, due: String?
    let actions: [String]
    let attachments: [Attachment]
    var pending: Bool
    var localCompletion: Bool? = nil
    var courseEnglish: String? = nil
    var indexedOnly: Bool? = nil
    let translated, detailPending: Bool

    var isGraded: Bool { grade != nil || status == "已批改" }

    func resolvingCompletion(_ override: Bool?) -> Self {
        var task = self
        task.localCompletion = isGraded ? nil : override
        if isGraded { task.pending = false }
        else if let override { task.pending = !override }
        return task
    }

    var statusLabel: String {
        if isGraded { return "Graded" }
        return ["免交": "Exempt", "仅记录": "Record Only", "待确认": "Needs Review",
         "待确认完成": "Confirm Completion", "未提交（已关闭）": "Not Submitted (Closed)",
         "未提交": "Not Submitted", "批改中": "Being Graded",
         "延迟完成": "Submitted Late", "抄袭": "Flagged for Plagiarism", "已提交": "Submitted",
         "提交已关闭": "Submission Closed", "已归档": "Archived", "按时完成": "Completed On Time",
         "未完成": "Incomplete", "待提交": "Not Submitted", "状态未知": "Status Unknown"][status] ?? status
    }

    var searchable: String {
        [brief, title, originalTitle, original, subject, course, courseEnglish ?? "", taskType,
         attachments.map(\.name).joined(separator: " ")].joined(separator: "\n")
    }

    var deadlineDate: Date? {
        guard let due, !due.hasPrefix("0001-") else { return nil }
        return Beijing.parse(due)
    }

    func deadlinePriority(at now: Date) -> DeadlinePriority? {
        guard !isGraded, pending, kind != "record", let deadlineDate else { return nil }
        return DeadlinePriority(deadline: deadlineDate, now: now)
    }

    func overdue(at now: Date) -> Bool {
        !isGraded && pending && (Beijing.parse(due) ?? .distantFuture) < now
    }

    func dueToday(at now: Date) -> Bool {
        !isGraded && Beijing.parse(due).map { Beijing.calendar.isDate($0, inSameDayAs: now) } == true
    }
}

struct Attachment: Decodable, Equatable {
    let name: String
    let url, localPath, downloadStatus: String?

    var originalURL: URL? {
        guard let url, let parts = URLComponents(string: url),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil
        else { return nil }
        return parts.url
    }
}

// The desktop receives only a review copy. Reusable URLs remain in the school client.
struct SubmissionReceipt: Decodable, Equatable {
    struct Document: Decodable, Equatable, Identifiable {
        let id, name: String
        let size: Int64
    }

    let submitted, graded: Bool
    let revision, answer: String
    let files: [Document]
    let checkedAt: Double
}

struct AssignmentSnapshot: Decodable {
    var submissionRecords: [String: SubmissionReceipt]? = nil
    var checkedAt: String? = nil
    var tasks: [Assignment] = []
    var warningCount = 0
    var autoLogin = false
    var hasSession = false
    var syncError: String? = nil
    var retryAt: String? = nil
    var requiresLogin = false
    var timetable: Timetable? = nil
    var gradeBook: SemesterGradeBook? = nil

    // Compute this once per snapshot or clock change, not on every activation.
    // Deadlines and lessons may fall between minute ticks.
    func nextClockChange(after time: Date) -> Date {
        var next = Beijing.calendar.dateInterval(of: .minute, for: time)?.end ?? time.addingTimeInterval(60)
        func consider(_ date: Date) {
            if date > time && date < next { next = date }
        }
        if let retry = Beijing.parse(retryAt), retry > time {
            consider(retry)
            consider(retry.timeIntervalSince(time) > 60 ? retry.addingTimeInterval(-59) : time.addingTimeInterval(4))
        }
        for lesson in timetable?.courses ?? [] {
            consider(lesson.startAt)
            consider(lesson.endAt)
        }
        for task in tasks where task.pending {
            guard let due = Beijing.parse(task.due), due >= time else { continue }
            consider(due == time ? due.addingTimeInterval(0.1) : due)
            consider(due.addingTimeInterval(-DeadlinePriority.warningInterval))
        }
        return next
    }

    func needsClockUpdate(from previous: Date, to current: Date) -> Bool {
        if current < previous || !Beijing.calendar.isDate(previous, equalTo: current, toGranularity: .minute) {
            return true
        }
        if let retry = Beijing.parse(retryAt), retry > previous, retry.timeIntervalSince(current) < 60 { return true }
        if timetable?.courses.contains(where: { $0.contains(previous) != $0.contains(current) }) == true { return true }
        return tasks.contains { task in
            guard task.pending, let due = Beijing.parse(task.due) else { return false }
            let soon = due.addingTimeInterval(-DeadlinePriority.warningInterval)
            return (previous <= due && current >= due) || (previous < soon && current >= soon)
        }
    }
}

struct TaskDay: Identifiable, Equatable {
    let id: String
    let tasks: [Assignment]

    var label: String {
        Beijing.parseDay(id).map(Beijing.dayLabel) ?? (id.isEmpty ? "Date not specified" : id)
    }

    static func deadlineGroups(_ tasks: [Assignment]) -> [TaskDay] {
        var keys: [String] = []
        var groups: [String: [Assignment]] = [:]
        for task in tasks {
            let key = task.pending ? (Beijing.parse(task.due).map(Beijing.day) ?? "No due date") : "Completed"
            if groups[key] == nil { keys.append(key) }
            groups[key, default: []].append(task)
        }
        return keys.map { TaskDay(id: $0, tasks: groups[$0] ?? []) }
    }

    static func groups(_ sortedTasks: [Assignment]) -> [TaskDay] {
        let grouped = Dictionary(grouping: sortedTasks) { $0.assignedDay ?? "" }
        return grouped.keys.sorted(by: >).map { TaskDay(id: $0, tasks: grouped[$0] ?? []) }
    }
}

enum SidebarSort: String, CaseIterable {
    case urgency = "By urgency", assigned = "By assigned date", deadline = "By deadline"

    func sections(rows: [Assignment], pins: [Assignment], now: Date) -> [TaskDay] {
        let pinnedIDs = Set(pins.map(\.id))
        let others = rows.filter { !pinnedIDs.contains($0.id) }
        let first = pins.isEmpty ? [] : [TaskDay(id: "Pinned", tasks: pins)]
        switch self {
        case .assigned: return first + TaskDay.groups(others)
        case .deadline: return first + TaskDay.deadlineGroups(others)
        case .urgency: return first + urgencySections(others, now: now)
        }
    }

    private func urgencySections(_ tasks: [Assignment], now: Date) -> [TaskDay] {
        let groups = Dictionary(grouping: tasks) { task in
            if task.localCompletion == true { return "Marked complete" }
            guard task.pending, task.kind != "record" else { return "Other assignments" }
            return task.deadlinePriority(at: now)?.rawValue ?? "No due date"
        }
        let deadlines = DeadlinePriority.allCases.map(\.rawValue)
        return (deadlines + ["No due date", "Other assignments", "Marked complete"]).compactMap { key in
            guard var items = groups[key] else { return nil }
            if deadlines.contains(key) {
                items.sort { left, right in
                    let a = Beijing.parse(left.due) ?? .distantFuture
                    let b = Beijing.parse(right.due) ?? .distantFuture
                    return a == b ? left.id < right.id : a < b
                }
            }
            return TaskDay(id: key, tasks: items)
        }
    }
}

enum Beijing {
    static let zone = TimeZone(identifier: "Asia/Shanghai")!
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        calendar.firstWeekday = 2
        return calendar
    }()

    private static let iso = ISO8601DateFormatter()
    // Sorting and grouping often compare the same deadline hundreds of times.
    private static let parsedDates: NSCache<NSString, NSDate> = {
        let cache = NSCache<NSString, NSDate>()
        cache.countLimit = 4096
        return cache
    }()
    private static let dayFormat = formatter("yyyy-MM-dd", locale: "en_US_POSIX")
    private static let calendarFormat = formatter("MMM d, EEEE", locale: "en_US")
    private static let clockFormat = formatter("HH:mm")
    private static let dateTimeFormat = formatter("MMM d HH:mm", locale: "en_US")
    private static let shortDayFormat = formatter("MMM d", locale: "en_US")
    private static let weekdayFormat = formatter("EEE")
    private static let chineseCalendarFormat = formatter("M月d日 EEEE", locale: "zh_CN")
    private static let chineseDateTimeFormat = formatter("M月d日 HH:mm", locale: "zh_CN")
    private static let chineseShortDayFormat = formatter("M月d日", locale: "zh_CN")
    private static let chineseWeekdayFormat = formatter("EEE", locale: "zh_CN")
    private static let exportFormat = formatter("yyyy-MM-dd HH:mm", locale: "en_US_POSIX")

    private static var displaysChinese: Bool {
        let language = UserDefaults.standard.string(forKey: "interfaceLanguage") ?? Locale.preferredLanguages.first
        return language?.hasPrefix("zh") == true
    }

    private static func formatter(_ pattern: String, locale: String = "en_US") -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.calendar = calendar
        formatter.timeZone = zone
        formatter.dateFormat = pattern
        return formatter
    }

    static func parse(_ value: String?) -> Date? {
        guard let value else { return nil }
        let key = value as NSString
        if let cached = parsedDates.object(forKey: key) { return cached as Date }
        guard let date = iso.date(from: value) else { return nil }
        parsedDates.setObject(date as NSDate, forKey: key)
        return date
    }
    static func parseDay(_ value: String) -> Date? { dayFormat.date(from: value) }
    static func day(_ date: Date) -> String { dayFormat.string(from: date) }
    static func dayLabel(_ date: Date) -> String { (displaysChinese ? chineseCalendarFormat : calendarFormat).string(from: date) }
    static func clock(_ date: Date) -> String { clockFormat.string(from: date) }
    static func dateTime(_ date: Date) -> String { (displaysChinese ? chineseDateTimeFormat : dateTimeFormat).string(from: date) }
    static func shortDay(_ date: Date) -> String { shortDay(date, chinese: displaysChinese) }
    static func shortDay(_ date: Date, chinese: Bool) -> String { (chinese ? chineseShortDayFormat : shortDayFormat).string(from: date) }
    static func weekday(_ date: Date) -> String { (displaysChinese ? chineseWeekdayFormat : weekdayFormat).string(from: date) }
    static func exportTime(_ date: Date) -> String { exportFormat.string(from: date) }

    static func dueLabel(_ date: Date, relativeTo now: Date, chinese language: Bool? = nil) -> String {
        let chinese = language ?? displaysChinese
        if calendar.isDate(date, inSameDayAs: now) { return (chinese ? "今天 " : "Today ") + clock(date) }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(date, inSameDayAs: tomorrow) { return (chinese ? "明天 " : "Tomorrow ") + clock(date) }
        return (chinese ? chineseDateTimeFormat : dateTimeFormat).string(from: date)
    }
}

enum MarkdownChecklist {
    static func text(tasks: [Assignment], range: DateRange, now: Date, inChinese: Bool = false) -> String {
        let pending = tasks.filter(\.pending)
        let chineseStrings = Bundle.main.url(forResource: "zh-Hans", withExtension: "lproj").flatMap(Bundle.init(url:))
        let rangeName = inChinese ? (chineseStrings?.localizedString(forKey: range.rawValue, value: nil, table: nil) ?? range.rawValue) : range.rawValue
        let count = inChinese ? "\(pending.count) 项待办 · 北京时间" : "\(pending.count) tasks · China Standard Time"
        var lines = [inChinese ? "# 作业待办" : "# Assignment To-Do List", "", "\(Beijing.day(now)) · \(rangeName) · \(count)"]
        for day in TaskDay.groups(pending) {
            let heading = day.id.isEmpty ? (inChinese ? "布置日期未注明" : "Assignment date not specified") : day.id
            lines += ["", "## \(heading)", ""]
            for task in day.tasks {
                let deadline = Beijing.parse(task.due).map { (inChinese ? "截止 " : "Due ") + Beijing.exportTime($0) }
                    ?? (inChinese ? "未设截止日期" : "No due date")
                let overdue = task.overdue(at: now) ? (inChinese ? "（逾期）" : " (Overdue)") : ""
                lines.append("- [ ] **\(escape(task.subject))**: \(escape(task.brief)) · \(deadline)\(overdue)")
                if let submission = task.submission, !task.brief.contains(submission) {
                    lines.append((inChinese ? "  - 提交要求：" : "  - Submission: ") + escape(submission))
                }
                let links = task.attachments.compactMap { attachment -> String? in
                    guard let url = attachment.originalURL else { return nil }
                    return "[\(escape(attachment.name))](<\(url.absoluteString)>)"
                }
                if !links.isEmpty { lines.append((inChinese ? "  - 附件：" : "  - Attachments: ") + links.joined(separator: ", ")) }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func escape(_ text: String) -> String {
        let reserved = "\\*_~[]<>\u{60}"
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.map { reserved.contains($0) ? "\\" + String($0) : String($0) }.joined()
    }
}
