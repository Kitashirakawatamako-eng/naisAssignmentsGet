import Darwin
import SwiftUI
import WidgetKit

private struct WidgetEntry: TimelineEntry {
    let date: Date
    let data: WidgetSnapshot?
    var page: WidgetPage = .timetable

    var timetable: Timetable? { data?.timetable }
    var hasSchedule: Bool { timetable?.covers(date) == true }
    var theme: DeskTheme { DeskTheme(rawValue: data?.theme ?? "") ?? .otter }
    var language: String { data?.language ?? (Locale.preferredLanguages.first?.hasPrefix("zh") == true ? "zh-Hans" : "en") }
    var chinese: Bool { language == "zh-Hans" }

    static let preview: Self = {
        let date = Beijing.parse("2026-11-20T09:18:00+08:00")!
        let courses = [
            SchoolLesson(id: "math", title: "Mathematics",
                         startAt: Beijing.parse("2026-11-20T09:00:00+08:00")!,
                         endAt: Beijing.parse("2026-11-20T09:45:00+08:00")!,
                         room: "301", teacher: nil, temporary: false),
            SchoolLesson(id: "physics", title: "Physics",
                         startAt: Beijing.parse("2026-11-20T10:00:00+08:00")!,
                         endAt: Beijing.parse("2026-11-20T10:45:00+08:00")!,
                         room: "202", teacher: nil, temporary: false)
        ]
        let day = Beijing.day(date)
        let timetable = Timetable(checkedAt: date, startDay: day, endDay: day, courses: courses)
        let pins = [
            WidgetAssignment(id: "sample1", title: "Physics problem set", subject: "Physics",
                             due: Beijing.parse("2026-11-20T18:00:00+08:00"), pending: true),
            WidgetAssignment(id: "sample2", title: "Literature draft", subject: "Literature",
                             due: Beijing.parse("2026-11-21T09:30:00+08:00"), pending: true)
        ]
        return Self(date: date, data: WidgetSnapshot(theme: "otter", language: "en",
                                                     timetable: timetable, pins: pins, pinCount: pins.count))
    }()
}

private struct WidgetProvider: TimelineProvider {
    var showSchedule = true
    var slot: Int?

    private func selectedPage(_ data: WidgetSnapshot?) -> WidgetPage {
        guard let slot else { return showSchedule ? .timetable : .pins }
        let preference = slot == 1 ? data?.preferredContent : data?.secondContent
        return preference.flatMap(WidgetPage.init(rawValue:)) ?? (slot == 1 ? .deadlines : .gpa)
    }

    func placeholder(in context: Context) -> WidgetEntry {
        let sample = WidgetEntry.preview
        var data = sample.data
        data?.deadlines = sample.data?.pins
        data?.gpa = WidgetGPA(schoolValue: "3.50")
        return WidgetEntry(date: sample.date, data: data, page: selectedPage(data))
    }

    func getSnapshot(in context: Context, completion: @escaping (WidgetEntry) -> Void) {
        let data = readData()
        completion(context.isPreview && data == nil ? placeholder(in: context) : WidgetEntry(date: Date(), data: data, page: selectedPage(data)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WidgetEntry>) -> Void) {
        let data = readData()
        completion(timeline(data: data, page: selectedPage(data)))
    }

    func timeline(data: WidgetSnapshot?, page: WidgetPage) -> Timeline<WidgetEntry> {
        let now = Date()
        let showSchedule = page == .timetable || page == .nextClass
        let entry = WidgetEntry(date: now, data: data, page: page)
        guard let data, !showSchedule || entry.hasSchedule else {
            return Timeline(entries: [entry], policy: .after(now.addingTimeInterval(15 * 60)))
        }
        let pins = slot.flatMap { data.slots?[String($0)]?.pins } ?? data.pins
        let items = page == .deadlines ? data.deadlines ?? [] : (page == .pins ? pins : [])
        let dates = data.timelineDates(from: now, schedule: showSchedule, items: items)
        let entries = dates.map { WidgetEntry(date: $0, data: data, page: page) }
        // Precompute a day of boundaries, but re-read the mirror if a push was missed.
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(15 * 60)))
    }

    func readData() -> WidgetSnapshot? {
        guard let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }
        let root = URL(fileURLWithPath: String(cString: home), isDirectory: true)
            .appendingPathComponent("Library/Application Support/作业速览")
        if let data = try? Data(contentsOf: WidgetSnapshot.file(in: root)),
           let snapshot = try? WidgetSnapshot.decode(from: data) {
            return snapshot
        }
        // Keep the existing timetable usable until the updated app creates the widget snapshot.
        let cache = root.appendingPathComponent("data/timetable.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let data = try? Data(contentsOf: cache), let timetable = try? decoder.decode(Timetable.self, from: data) else { return nil }
        let language = Locale.preferredLanguages.first?.hasPrefix("zh") == true ? "zh-Hans" : "en"
        return WidgetSnapshot(theme: "classic", language: language, timetable: timetable, pins: [], pinCount: 0)
    }
}

private enum WidgetPage: String {
    case timetable, nextClass, pins, deadlines, gpa
}

private struct AssignmentWidgetView: View {
    let entry: WidgetEntry
    let page: WidgetPage
    var editableSlot: Int?
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.colorScheme) private var colorScheme

    private var settings: WidgetSlotAppearance? {
        editableSlot.flatMap { entry.data?.slots?[String($0)] }
    }
    private var visiblePins: [WidgetAssignment] { settings?.pins ?? entry.data?.pins ?? [] }
    private var colorChoice: WidgetColor { WidgetColor(rawValue: settings?.color ?? "") ?? .theme }
    private var palette: (surface: Color, card: Color, accent: Color) { colorChoice.palette(theme: entry.theme) }
    private var adaptive: Bool { colorChoice == .theme && entry.theme == .classic }
    private var compact: Bool { family == .systemSmall }
    private var fullColor: Bool { renderingMode == .fullColor && showsBackground }
    private var usesLightPalette: Bool { fullColor && !adaptive }
    private var ink: Color {
        usesLightPalette ? Color(red: 0.10, green: 0.19, blue: 0.20) : .primary
    }
    private var muted: Color {
        usesLightPalette ? Color(red: 0.26, green: 0.34, blue: 0.36) : .secondary
    }
    private var accent: Color { fullColor ? palette.accent : .primary }
    private var overdueColor: Color {
        guard fullColor else { return .primary }
        return adaptive && colorScheme == .dark
            ? Color(red: 1, green: 0.61, blue: 0.46)
            : Color(red: 0.61, green: 0.19, blue: 0.10)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 9) {
            HStack {
                Text(title).font(.system(size: compact ? 12 : 14, weight: .semibold))
                    .foregroundStyle(accent).widgetAccentable()
                Spacer(minLength: 3)
                if let editableSlot, !compact {
                    Link(destination: URL(string: "spassignments://edit-widget/\(editableSlot)")!) {
                        Label("Edit", systemImage: "pencil").font(.caption).foregroundStyle(accent)
                    }
                }
                if page == .timetable {
                    Text(Beijing.shortDay(entry.date, chinese: entry.chinese))
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(muted)
                }
            }
            .lineLimit(1)

            switch page {
            case .timetable: timetable
            case .nextClass: nextClass
            case .pins: pins
            case .deadlines:
                if upcoming.isEmpty {
                    empty("No Upcoming Deadlines", hint: "Open assignments to check your homework.")
                } else {
                    ForEach(upcoming.prefix(compact ? 2 : 3)) { item in
                        if compact { assignment(item) }
                        else { Link(destination: item.url) { assignment(item) }.buttonStyle(.plain) }
                    }
                }
            case .gpa:
                if let value = entry.data?.gpa?.schoolValue {
                    Text(verbatim: value).font(.largeTitle.bold()).privacySensitive()
                    Text("SchoolPal GPA").font(.caption)
                    if let checked = entry.data?.gpa?.checkedAt {
                        let time = Beijing.dueLabel(checked, relativeTo: entry.date, chinese: entry.chinese)
                        Text(verbatim: (entry.chinese ? "更新于 " : "Updated ") + time)
                            .font(.caption2).foregroundStyle(muted).lineLimit(1).minimumScaleFactor(0.75)
                    }
                } else {
                    empty("GPA Unavailable", hint: "Open Grades and sync semester scores.")
                }
            }
        }
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(compact ? 12 : 14)
        .widgetURL(openURL)
        .containerBackground(for: .widget) { palette.surface }
        .environment(\.locale, Locale(identifier: entry.language))
        .environment(\.colorScheme, usesLightPalette ? .light : colorScheme)
    }

    private var title: LocalizedStringKey {
        switch page {
        case .timetable: "Timetable"
        case .nextClass: "Next Class"
        case .pins: "Pinned Assignments"
        case .deadlines: "Homework Deadlines"
        case .gpa: "Semester GPA"
        }
    }

    private var upcoming: [WidgetAssignment] {
        (entry.data?.deadlines ?? []).filter { ($0.due ?? .distantPast) > entry.date }
    }

    private var openURL: URL {
        if page == .gpa { return WidgetSnapshot.gradesURL }
        if page == .deadlines { return compact ? upcoming.first?.url ?? WidgetSnapshot.assignmentURL : WidgetSnapshot.assignmentURL }
        guard page == .pins else { return WidgetSnapshot.timetableURL }
        return compact ? (visiblePins.first?.url ?? WidgetSnapshot.assignmentURL) : WidgetSnapshot.assignmentURL
    }

    @ViewBuilder private var timetable: some View {
        if entry.hasSchedule {
            if compact { dayList } else { dayColumns }
        } else {
            empty("Timetable Unavailable", hint: "Open the app to sync your timetable.")
        }
    }

    private var dayLessons: [SchoolLesson] {
        (entry.timetable?.courses ?? [])
            .filter { Beijing.calendar.isDate($0.startAt, inSameDayAs: entry.date) }
            .sorted { $0.startAt < $1.startAt }
    }

    private var currentID: String? { entry.timetable?.current(at: entry.date)?.id }

    /// Small size: the whole day, compressed. WidgetKit has no scrolling, so the rows shrink
    /// instead of scrolling.
    @ViewBuilder private var dayList: some View {
        let lessons = dayLessons
        if lessons.isEmpty {
            empty("No Classes Today", hint: "Open the app to sync your timetable.")
        } else {
            let dense = lessons.count > 9
            let shown = lessons.prefix(dense ? 12 : 9)
            VStack(alignment: .leading, spacing: dense ? 0 : 1) {
                ForEach(Array(shown)) { lesson in
                    row(lesson, size: dense ? 8.2 : 9.5, showsRoom: false, compactRow: true)
                }
                if lessons.count > shown.count {
                    Text("+\(lessons.count - shown.count)").font(.system(size: 8)).foregroundStyle(muted)
                }
            }
        }
    }

    @ViewBuilder private var dayColumns: some View {
        let lessons = dayLessons
        if lessons.isEmpty {
            empty("No Classes Today", hint: "Open the app to sync your timetable.")
        } else {
            let half = (lessons.count + 1) / 2
            HStack(alignment: .top, spacing: 12) {
                column(Array(lessons.prefix(half)))
                column(Array(lessons.dropFirst(half)))
            }
        }
    }

    private func column(_ lessons: [SchoolLesson]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(lessons) { lesson in row(lesson, size: 10, showsRoom: true, compactRow: false) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func row(_ lesson: SchoolLesson, size: CGFloat, showsRoom: Bool, compactRow: Bool) -> some View {
        let isNow = currentID == lesson.id
        let isPast = lesson.endAt <= entry.date
        HStack(spacing: 4) {
            Text(Beijing.clock(lesson.startAt))
                .font(.system(size: size - 0.5, weight: .medium)).monospacedDigit()
                .foregroundStyle(isNow ? accent : muted)
            Text(verbatim: lesson.menuTitle(chinese: entry.chinese))
                .font(.system(size: size, weight: isNow ? .semibold : .regular))
                .lineLimit(1)
            if showsRoom, let room = lesson.room, !room.isEmpty {
                Text(room).font(.system(size: size - 1)).foregroundStyle(muted).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(isPast && !isNow ? muted : ink)
        .padding(.vertical, compactRow ? 0 : 1)
        .padding(.horizontal, isNow ? 3 : 0)
        .background(isNow ? accent.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 3))
    }

    @ViewBuilder private var nextClass: some View {
        if !entry.hasSchedule {
            empty("Timetable Unavailable", hint: "Open the app to sync your timetable.")
        } else if let course = entry.timetable?.next(after: entry.date) {
            let sameDay = Beijing.calendar.isDate(course.startAt, inSameDayAs: entry.date)
            VStack(alignment: .leading, spacing: 4) {
                Text(Beijing.clock(course.startAt)).font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit().foregroundStyle(accent).widgetAccentable()
                Text(course.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                if !sameDay {
                    Text(Beijing.shortDay(course.startAt, chinese: entry.chinese)).foregroundStyle(muted)
                }
                let end = Beijing.clock(course.endAt)
                Text(course.room.map { "\($0) · \(end)" } ?? end)
                    .monospacedDigit().foregroundStyle(muted).lineLimit(1)
            }
            .font(.system(size: 10, weight: .medium))
            .padding(.top, 4)
            .accessibilityElement(children: .combine)
        } else {
            empty("No Upcoming Class", hint: "Open the timetable to see the full schedule.")
        }
    }

    @ViewBuilder private var pins: some View {
        let pins = visiblePins
        if pins.isEmpty {
            empty("No Pinned Assignments", hint: "Pin an assignment in the app to see it here.")
        } else {
            ForEach(pins.prefix(compact ? 2 : 3)) { item in
                if compact {
                    assignment(item)
                } else {
                    Link(destination: item.url) { assignment(item) }
                        .buttonStyle(.plain)
                }
            }
            let remaining = (settings?.count ?? entry.data?.pinCount ?? 0) - (compact ? 2 : 3)
            if remaining > 0 {
                Text("+\(remaining) more").font(.system(size: 10, weight: .medium)).foregroundStyle(muted)
            }
        }
    }

    private func assignment(_ item: WidgetAssignment) -> some View {
        let overdue = item.pending && item.due.map { $0 <= entry.date } == true
        return VStack(alignment: .leading, spacing: 2) {
            Text(item.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            HStack(spacing: 5) {
                if !compact { Text(item.subject) }
                if let due = item.due {
                    Text(Beijing.dueLabel(due, relativeTo: entry.date, chinese: entry.chinese)).monospacedDigit()
                }
                if overdue { Text("Overdue").foregroundStyle(overdueColor) }
                if !item.pending { Text("Completed") }
            }
            .foregroundStyle(muted).font(.system(size: 9, weight: .medium)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(fullColor ? palette.card : .primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .combine)
    }

    private func lesson(_ caption: LocalizedStringKey, _ course: SchoolLesson?, next: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(caption).font(.system(size: 10, weight: .semibold)).foregroundStyle(next ? muted : accent)
            if let course {
                Text(course.title).font(.system(size: compact ? 12 : 15, weight: .semibold)).lineLimit(1)
                let sameDay = Beijing.calendar.isDate(course.startAt, inSameDayAs: entry.date)
                let start = sameDay ? "" : Beijing.shortDay(course.startAt, chinese: entry.chinese) + " "
                Text(start + (compact ? Beijing.clock(course.startAt) : course.timeRange))
                    .monospacedDigit().font(.system(size: 9, weight: .medium)).foregroundStyle(muted).lineLimit(1)
                if !compact, let room = course.room {
                    Text(room).font(.system(size: 10)).foregroundStyle(muted).lineLimit(1)
                }
            } else {
                Text(next ? "No Upcoming Class" : "No Class Now")
                    .font(.system(size: compact ? 12 : 14, weight: .semibold)).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: compact ? nil : .infinity, alignment: .topLeading)
        .padding(.horizontal, 8).padding(.vertical, compact ? 5 : 10)
        .background(fullColor ? palette.card : .primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .combine)
    }

    private func empty(_ title: LocalizedStringKey, hint: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer(minLength: 2)
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(hint).font(.system(size: 10)).foregroundStyle(muted)
            Spacer(minLength: 2)
        }
    }
}

struct DesktopTimetableWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TimetableWidget", provider: WidgetProvider()) {
            AssignmentWidgetView(entry: $0, page: .timetable)
        }
        .configurationDisplayName("Timetable")
        .description("See the whole day of classes at a glance.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

struct NextClassWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NextClassWidget", provider: WidgetProvider()) {
            AssignmentWidgetView(entry: $0, page: .nextClass)
        }
        .configurationDisplayName("Next Class")
        .description("See when and where your next class starts.")
        .supportedFamilies([.systemSmall])
        .contentMarginsDisabled()
    }
}

struct PinnedAssignmentsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PinnedAssignmentsWidget", provider: WidgetProvider(showSchedule: false)) {
            AssignmentWidgetView(entry: $0, page: .pins)
        }
        .configurationDisplayName("Pinned Assignments")
        .description("Keep your pinned assignments and deadlines on the desktop.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

private func overviewConfiguration(slot: Int) -> some WidgetConfiguration {
        StaticConfiguration(kind: "OverviewSlot" + String(slot), provider: WidgetProvider(slot: slot)) { entry in
            AssignmentWidgetView(entry: entry, page: entry.page, editableSlot: slot)
        }
        .configurationDisplayName(slot == 1 ? "My Overview" : "My Second Overview")
        .description("Choose the content for this widget in the app’s Desktop Widgets settings.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
}

struct FirstOverviewWidget: Widget {
    var body: some WidgetConfiguration { overviewConfiguration(slot: 1) }
}

struct SecondOverviewWidget: Widget {
    var body: some WidgetConfiguration { overviewConfiguration(slot: 2) }
}

@main
struct AssignmentWidgets: WidgetBundle {
    var body: some Widget {
        FirstOverviewWidget()
        SecondOverviewWidget()
        DesktopTimetableWidget()
        NextClassWidget()
        PinnedAssignmentsWidget()
    }
}
