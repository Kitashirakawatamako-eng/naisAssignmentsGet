import Foundation

/// A task has one place on the timeline, even when both dates are available.
struct TimelineTask: Identifiable {
    let task: Assignment
    let due: Date?
    let day: Date?
    var id: String { task.id }
    var pending: Bool { task.pending && !task.isGraded && task.kind != "record" }

    init(_ task: Assignment) {
        self.task = task
        let deadline = task.deadlineDate
        let assigned = task.assignedDay.flatMap { $0.hasPrefix("0001-") ? nil : Beijing.parseDay($0) }
        // Attendance and score records have no actionable deadline.
        due = task.kind == "record" ? nil : deadline
        day = (due ?? assigned ?? deadline).map(Beijing.calendar.startOfDay)
    }

    func marker(at now: Date) -> AssignmentMarker {
        let priority = pending ? due.map { DeadlinePriority(deadline: $0, now: now) } : nil
        return AssignmentMarker(task, priority: priority)
    }
}

/// Parse and sort only on a change to the school's list or local completion state.
struct SemesterIndex {
    let entries: [TimelineTask]
    let firstDay: Date?
    let lastDay: Date?

    init(_ tasks: [Assignment]) {
        var seen = Set<String>()
        entries = tasks.compactMap { seen.insert($0.id).inserted ? TimelineTask($0) : nil }.sorted { a, b in
            if a.day != b.day { return (a.day ?? .distantFuture) < (b.day ?? .distantFuture) }
            if a.due != b.due { return (a.due ?? .distantFuture) < (b.due ?? .distantFuture) }
            if a.task.subject != b.task.subject { return a.task.subject < b.task.subject }
            return a.id < b.id
        }
        firstDay = entries.first?.day
        lastDay = entries.last { $0.day != nil }?.day
    }
}

struct SemesterSelection: Hashable {
    enum Scale { case semester, month, week }
    enum Filter { case all, pending, urgent, undated }
    var scale: Scale = .semester
    var anchor: Date?
    var course: String?
    var filter: Filter = .all
    var focus: Date?
    var lastTask: String?

    mutating func toggleDay(_ date: Date) {
        focus = focus == date ? nil : date
        lastTask = nil
    }

    mutating func show(_ scale: Scale) {
        if let focus { anchor = focus }
        self.scale = scale
        if scale != .semester && filter == .undated { filter = .all }
        self.focus = nil
        lastTask = nil
    }

    mutating func step(_ direction: Int, from start: Date) {
        guard scale != .semester else { return }
        anchor = Beijing.calendar.date(byAdding: scale == .month ? .month : .weekOfYear, value: direction, to: start)
        focus = nil
        lastTask = nil
    }
}

struct SemesterTimeline {
    struct Day: Identifiable {
        let date: Date?
        let entries: [TimelineTask]
        var id: String { date.map(Beijing.day) ?? "undated" }
    }

    /// A real Beijing calendar day. Empty days are visible, padding before
    /// the first Monday-aligned column and after the last day is not selectable.
    struct Cell: Identifiable {
        struct Band: Equatable {
            let marker: AssignmentMarker
            var count: Int
        }

        let date: Date
        private(set) var entries: [TimelineTask] = []
        private(set) var bands: [Band] = []
        private(set) var pending = 0
        private(set) var urgent = 0
        var id: Date { date }
        var count: Int { entries.count }
        var level: Int { min(4, count) }

        // Count only visible entries, once per rebuild rather than on pointer movement.
        mutating func add(_ entry: TimelineTask, marker: AssignmentMarker) {
            entries.append(entry)
            if entry.pending { pending += 1 }
            if marker.urgent { urgent += 1 }
            if let i = bands.firstIndex(where: { $0.marker == marker }) {
                bands[i].count += 1
            } else {
                let i = bands.firstIndex { $0.marker.rawValue > marker.rawValue } ?? bands.endIndex
                bands.insert(Band(marker: marker, count: 1), at: i)
            }
        }
    }

    let start, end: Date
    let previous, next: Bool
    let cells: [Cell]
    let leadingDays: Int
    var weeks: Int { (leadingDays + cells.count + 6) / 7 }
    let days: [Day]
    let total, pending, urgent, undated: Int
    let selected: Cell?
    var shown: Int { days.reduce(0) { $0 + $1.entries.count } }

    func cell(week: Int, weekday: Int) -> Cell? {
        let i = week * 7 + weekday - leadingDays
        guard (0..<7).contains(weekday), cells.indices.contains(i) else { return nil }
        return cells[i]
    }

    // A smaller chart is a window into this same grid, never a new date filter.
    func previewWeek(around date: Date) -> Int {
        let day = min(end, max(start, selected?.date ?? date))
        let offset = Beijing.calendar.dateComponents([.day], from: start, to: day).day ?? 0
        return (leadingDays + offset) / 7
    }

    init(index: SemesterIndex, startDay: String?, endDay: String?, selection: SemesterSelection, now: Date) {
        let calendar = Beijing.calendar
        let today = calendar.startOfDay(for: now)
        let anchor = selection.anchor ?? today
        func add(_ days: Int, to date: Date) -> Date {
            calendar.date(byAdding: .day, value: days, to: date) ?? date
        }
        // Include deadlines spilling into the next month, even after the last school day.
        let termStart = startDay.flatMap(Beijing.parseDay)
        let termEnd = endDay.flatMap(Beijing.parseDay)
        let bounds = [termStart, termEnd, index.firstDay, index.lastDay].compactMap { $0 }
        let lower = bounds.min() ?? today
        let upper = bounds.max() ?? today
        let first, last: Date
        if selection.scale == .semester {
            first = lower
            last = upper
        } else {
            let interval = calendar.dateInterval(of: selection.scale == .month ? .month : .weekOfYear, for: anchor)
            first = interval?.start ?? today
            last = interval.map { add(-1, to: $0.end) } ?? today
        }
        start = first
        end = last
        previous = selection.scale != .semester && first > min(today, lower)
        next = selection.scale != .semester && last < max(today, upper)
        leadingDays = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        let span = calendar.dateComponents([.day], from: first, to: last).day ?? 0
        var grid = (0...span).map { Cell(date: add($0, to: first)) }
        let focus = selection.focus.flatMap { $0 >= first && $0 <= last ? $0 : nil }
        var undatedEntries: [TimelineTask] = []
        var count = 0, open = 0, urgentCount = 0, unknown = 0
        var position = 0
        for entry in index.entries {
            if let course = selection.course, entry.task.course != course { continue }
            if let date = entry.day {
                guard date >= first && date <= last else { continue }
            } else if selection.scale != .semester { continue }
            let marker = entry.marker(at: now)
            // Only narrow the agenda and counters. The heatmap keeps showing
            // the full period when a day is selected.
            if focus == nil || entry.day == focus {
                count += 1
                if entry.pending { open += 1 }
                if marker.urgent { urgentCount += 1 }
                if entry.day == nil { unknown += 1 }
            }
            switch selection.filter {
            case .pending where !entry.pending, .urgent where !marker.urgent, .undated where entry.day != nil: continue
            default: break
            }
            guard let day = entry.day else {
                undatedEntries.append(entry)
                continue
            }
            while position + 1 < grid.count && grid[position].date < day { position += 1 }
            grid[position].add(entry, marker: marker)
        }
        cells = grid
        selected = focus.flatMap { date in grid.first { $0.date == date } }
        var agenda = grid.compactMap { cell -> Day? in
            guard !cell.entries.isEmpty, focus == nil || cell.date == focus else { return nil }
            return Day(date: cell.date, entries: cell.entries)
        }
        if focus == nil && !undatedEntries.isEmpty { agenda.append(Day(date: nil, entries: undatedEntries)) }
        days = agenda
        total = count
        pending = open
        urgent = urgentCount
        undated = unknown
    }

    func initialDay(now: Date, selection: SemesterSelection) -> String? {
        if let id = selection.lastTask, let day = days.first(where: { $0.entries.contains { $0.id == id } }) {
            return day.id
        }
        if selected != nil || selection.filter == .urgent { return days.first?.id }
        return nearestDay(to: selection.anchor ?? now)
    }

    func nearestDay(to date: Date) -> String? {
        let target = Beijing.calendar.startOfDay(for: date)
        if let next = days.first(where: { ($0.date ?? .distantPast) >= target }) { return next.id }
        return days.last(where: { $0.date != nil })?.id ?? days.first?.id
    }
}
