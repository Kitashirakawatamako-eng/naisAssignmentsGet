import Foundation

struct SchoolLesson: Codable, Identifiable, Equatable {
    let id, title: String
    let startAt, endAt: Date
    let room, teacher: String?
    let temporary: Bool

    var timeRange: String { "\(Beijing.clock(startAt))–\(Beijing.clock(endAt))" }

    func compactStart(relativeTo now: Date) -> String {
        let time = Beijing.clock(startAt)
        if Beijing.calendar.isDate(startAt, inSameDayAs: now) { return time }
        return Beijing.shortDay(startAt) + " " + time
    }

    func timeAndRoom(relativeTo now: Date) -> String {
        let date = Beijing.calendar.isDate(startAt, inSameDayAs: now) ? "" : Beijing.shortDay(startAt) + " "
        return date + timeRange + (room.map { " · " + $0 } ?? "")
    }

    func menuTitle(chinese: Bool) -> String {
        let knownNames = [
            "AP商务与个人理财": chinese ? "AP商务" : "AP Business",
            "AP环境科学": chinese ? "AP环境科学" : "AP Env Sci",
            "周二美国计算机联盟ACSL竞赛": "ACSL",
            "周四ACSL美国计算机联盟竞赛": "ACSL",
            "高中体育 （羽毛球）": chinese ? "羽毛球" : "PE",
        ]
        if let name = knownNames[title] { return name }
        return title.count <= 9 ? title : String(title.prefix(8)) + "…"
    }

    func contains(_ time: Date) -> Bool { startAt <= time && time < endAt }
}

struct Timetable: Codable {
    let checkedAt: Date
    let startDay, endDay: String
    var courses: [SchoolLesson]

    func covers(_ day: Date) -> Bool {
        let value = Beijing.day(day)
        return startDay <= value && value <= endDay
    }

    func lessons(on day: Date) -> [SchoolLesson] {
        courses.filter { Beijing.calendar.isDate($0.startAt, inSameDayAs: day) }
    }

    func current(at time: Date) -> SchoolLesson? {
        guard covers(time) else { return nil }
        return courses.filter { $0.contains(time) }.max { left, right in
            if left.temporary != right.temporary { return right.temporary }
            return left.startAt < right.startAt
        }
    }

    func next(after time: Date) -> SchoolLesson? {
        guard covers(time) else { return nil }
        return courses.first { $0.startAt > time }
    }

    static func menuSummary(covered: Bool, current: SchoolLesson?, next: SchoolLesson?,
                            now: Date, chinese: Bool) -> String {
        guard covered else { return chinese ? "课表待更新" : "Timetable not updated" }
        let first = current.map { (chinese ? "本节 " : "Now: ") + $0.menuTitle(chinese: chinese) }
        guard let next else {
            return first ?? (chinese ? "暂无课程" : "No upcoming classes")
        }
        let day = Beijing.calendar.isDate(next.startAt, inSameDayAs: now)
            ? "" : Beijing.shortDay(next.startAt, chinese: chinese) + " "
        let second = (chinese ? "下节 " : "Next: ") + day + Beijing.clock(next.startAt) + " " + next.menuTitle(chinese: chinese)
        return first.map { $0 + " · " + second } ?? second
    }
}

enum DeskPage: String, CaseIterable, Identifiable {
    case assignments = "Assignments", timetable = "Timetable", grades = "Grades", planner = "Planner"
    var id: Self { self }
}

enum TimetableRange: String, CaseIterable, Identifiable {
    case today = "Today", thisWeek = "This Week", nextWeek = "Next Week"
    var id: Self { self }

    func days(relativeTo now: Date) -> [Date] {
        let calendar = Beijing.calendar
        if self == .today { return [calendar.startOfDay(for: now)] }
        let first = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        let offset = self == .nextWeek ? 7 : 0
        return (offset..<(offset + 7)).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
    }
}
