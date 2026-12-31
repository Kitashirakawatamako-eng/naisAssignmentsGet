import AppKit
import SwiftUI

struct DeskHeader<Actions: View>: View {
    @Environment(\.deskTheme) private var theme
    @ObservedObject var store: AssignmentStore
    let page: DeskPage
    let icon: String
    let title: Text
    let subtitle: Text
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 12) {
            ThemeMascot(fallback: icon)
            VStack(alignment: .leading, spacing: 3) {
                title.font(.system(size: 27, weight: .semibold)).minimumScaleFactor(0.7)
                subtitle.font(.subheadline).foregroundStyle(.secondary)
            }
            .lineLimit(1).layoutPriority(1)
            Spacer(minLength: 0)
            HeaderControls {
                LanguageMenu()
                tabs
                HStack(spacing: 12) { buttons }.fixedSize()
            }
            .controlSize(.regular)
        }
        .padding(.horizontal, 22).padding(.vertical, 15)
        .background(theme.header)
        .overlay(alignment: .bottom) { if theme != .classic { Rectangle().fill(theme.accent).frame(height: 2) } }
    }

    @ViewBuilder private var buttons: some View {
        actions
        Button { store.settingsOpen = true } label: { Label("Settings", systemImage: "gearshape") }
    }

    private var tabs: some View {
        DeskPagePicker(store: store, page: page)
            .fixedSize()
    }
}

/// Reposition the same controls when space is tight. ViewThatFits was
/// constructing two copies of every menu, picker and action in each window.
private struct HeaderControls: Layout {
    private struct Metrics {
        let language, tabs, actions: CGSize
        let wide: Bool
        let size: CGSize

        init(_ views: Subviews, width: CGFloat?) {
            language = views[0].sizeThatFits(.unspecified)
            tabs = views[1].sizeThatFits(.unspecified)
            actions = views[2].sizeThatFits(.unspecified)
            let wideWidth = max(tabs.width, language.width) + 12 + actions.width
            wide = wideWidth <= (width ?? .infinity)
            if wide {
                size = CGSize(width: wideWidth, height: max(actions.height, language.height + 6 + tabs.height))
            } else {
                size = CGSize(width: max(tabs.width, language.width + 8 + actions.width),
                              height: max(language.height, actions.height) + 6 + tabs.height)
            }
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        Metrics(subviews, width: proposal.width).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = Metrics(subviews, width: bounds.width)
        let right = bounds.maxX - layout.actions.width
        let top = layout.wide ? layout.language.height : max(layout.language.height, layout.actions.height)
        subviews[0].place(at: CGPoint(x: right - (layout.wide ? 12 : 8), y: bounds.minY + top / 2),
                          anchor: .trailing, proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: layout.wide ? right - 12 : bounds.maxX, y: bounds.maxY),
                          anchor: .bottomTrailing, proposal: .unspecified)
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: layout.wide ? bounds.midY : bounds.minY + top / 2),
                          anchor: .trailing, proposal: .unspecified)
    }
}

/// Each page has its own selection. Inactive headers need no updates.
private struct DeskPagePicker: NSViewRepresentable {
    let store: AssignmentStore
    let page: DeskPage
    @Environment(\.locale) private var locale
    @Environment(\.controlSize) private var controlSize

    final class Coordinator: NSObject {
        weak var store: AssignmentStore?
        var page: DeskPage = .assignments
        @MainActor @objc func choose(_ control: NSSegmentedControl) {
            let pages = DeskPage.allCases
            guard pages.indices.contains(control.selectedSegment) else { return }
            let next = pages[control.selectedSegment]
            control.selectedSegment = pages.firstIndex(of: page) ?? 0
            store?.page = next
        }
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.store = store
        coordinator.page = page
        return coordinator
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: labels, trackingMode: .selectOne,
                                         target: context.coordinator, action: #selector(Coordinator.choose(_:)))
        control.selectedSegment = DeskPage.allCases.firstIndex(of: context.coordinator.page) ?? 0
        return control
    }

    private var labels: [String] {
        locale.identifier.hasPrefix("zh") ? ["作业", "课表", "成绩", "规划"] : DeskPage.allCases.map(\.rawValue)
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        let size: NSControl.ControlSize = controlSize == .large ? .large : .regular
        if control.controlSize != size { control.controlSize = size }
        for (index, label) in labels.enumerated() where control.label(forSegment: index) != label {
            control.setLabel(label, forSegment: index)
        }
        control.setAccessibilityLabel(locale.identifier.hasPrefix("zh") ? "页面" : "App Page")
    }
}

struct LanguageMenu: View {
    @AppStorage("interfaceLanguage") private var language = "zh-Hans"
    var compact = false

    var body: some View {
        Menu {
            Picker("语言 / Language", selection: $language) {
                Text(verbatim: "English").tag("en")
                Text(verbatim: "简体中文").tag("zh-Hans")
            }
        } label: {
            Label {
                Text(verbatim: compact ? (language == "en" ? "EN" : "中文")
                     : (language == "en" ? "Language: English" : "语言：简体中文"))
            } icon: { Image(systemName: "globe") }
        }
        .fixedSize()
        .help("语言 / Language — English / 简体中文")
        .accessibilityLabel("语言 / Language")
        .accessibilityValue(language == "en" ? "English" : "简体中文")
    }
}

struct LanguageSettings: View {
    @AppStorage("interfaceLanguage") private var language = "zh-Hans"
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("语言 / Language", systemImage: "globe").font(.headline)
            Picker("语言 / Language", selection: $language) {
                Text(verbatim: "English").tag("en")
                Text(verbatim: "简体中文").tag("zh-Hans")
            }
            .pickerStyle(.segmented).labelsHidden()
        }
    }
}

struct TimetableWindow: View {
    @Environment(\.deskTheme) private var theme
    @ObservedObject var store: AssignmentStore
    @State private var range = TimetableRange.today

    var body: some View {
        let days = range.days(relativeTo: store.now)
        VStack(spacing: 0) {
            DeskHeader(store: store, page: .timetable, icon: "calendar", title: Text("Timetable"),
                       subtitle: Text(Beijing.dayLabel(store.now))) {
                Button { store.floatingTimetable.toggle() } label: {
                    Label(store.floatingTimetable ? "Hide Floating Timetable" : "Show Floating Timetable",
                          systemImage: store.floatingTimetable ? "pin.fill" : "pin")
                }
                .help("Show or hide the floating timetable")
                Button { store.refreshTimetable() } label: {
                    Label(store.working == "timetable" ? "Refreshing…" : "Refresh Timetable", systemImage: "arrow.clockwise")
                }
                .disabled(store.working == "timetable")
            }

            HStack(alignment: .top, spacing: 10) {
                LessonStatus(caption: "Current Class", lesson: store.currentLesson, now: store.now,
                             empty: store.timetableCoversToday ? "No class now" : "Timetable not updated", active: true)
                LessonStatus(caption: "Next Class", lesson: store.nextLesson, now: store.now,
                             empty: store.timetableCoversToday ? "No more classes scheduled" : "Timetable not updated")
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 14)

            HStack {
                Picker("Timetable Range", selection: $range) {
                    ForEach(TimetableRange.allCases) { range in Text(LocalizedStringKey(range.rawValue)).tag(range) }
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                Text(rangeLabel(days)).font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 10)
            if let error = store.timetableIssue {
                HStack(spacing: 8) {
                    Label(error, systemImage: "exclamationmark.circle")
                    Spacer()
                    if store.timetableNeedsLogin { Button("Login Settings") { store.settingsOpen = true } }
                }
                .font(.callout)
                .padding(.horizontal, 22).padding(.vertical, 8)
                .background(.orange.opacity(0.10))
            }
            Divider()
            ScrollView {
                schedule(days)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 22).padding(.vertical, 16)
            }
            .defaultScrollAnchor(.top)
            Divider()
            HStack {
                if store.working == "timetable" { ProgressView().controlSize(.small) }
                if let timetable = store.snapshot.timetable {
                    Text("Timetable updated \(Beijing.dueLabel(timetable.checkedAt, relativeTo: store.now))")
                } else {
                    Text("Waiting for timetable sync")
                }
                Spacer()
                Text("China Standard Time")
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 22).frame(height: 32)
        }
        .frame(minWidth: 850, minHeight: 560)
        .background(theme.background)
    }

    private func rangeLabel(_ days: [Date]) -> String {
        guard let start = days.first, let end = days.last else { return "" }
        return start == end ? Beijing.dayLabel(start) : "\(Beijing.shortDay(start)) – \(Beijing.shortDay(end))"
    }

    @ViewBuilder
    private func schedule(_ days: [Date]) -> some View {
        if let timetable = store.snapshot.timetable, days.allSatisfy({ timetable.covers($0) }) {
            if range == .today {
                let courses = days.first.map { timetable.lessons(on: $0) } ?? []
                if courses.isEmpty {
                    empty("No classes scheduled today")
                } else {
                    LazyVStack(spacing: 5) {
                        ForEach(courses) { course in DayLessonRow(course: course, now: store.now) }
                    }
                }
            } else {
                WeekGrid(days: days, timetable: timetable, now: store.now)
            }
        } else {
            empty(store.working == "timetable" ? "Loading school timetable…" : "No timetable for this period. Click Refresh Timetable to load it.")
        }
    }

    private func empty(_ text: LocalizedStringKey) -> some View {
        Text(text).foregroundStyle(.secondary).padding(.vertical, 35)
    }
}

private struct DayLessonRow: View {
    @Environment(\.deskTheme) private var theme
    let course: SchoolLesson
    let now: Date

    var body: some View {
        let active = course.contains(now)
        HStack(spacing: 14) {
            Text(course.timeRange).monospacedDigit().foregroundStyle(active ? theme.primary : .secondary)
                .frame(width: 112, alignment: .leading)
            Text(course.title).fontWeight(.semibold)
            if course.temporary { Text("Temporary Class").font(.caption).foregroundStyle(.secondary) }
            if active { Text("In Progress").font(.caption.weight(.semibold)).foregroundStyle(theme.primary) }
            Spacer()
            if let teacher = course.teacher { Text(teacher).foregroundStyle(.secondary).lineLimit(1) }
            if let room = course.room {
                Label(room, systemImage: "door.left.hand.closed")
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 68, alignment: .trailing)
            }
        }
        .font(.callout)
        .padding(.horizontal, 13).padding(.vertical, 10)
        .background(active ? theme.primary.opacity(0.13) : theme.surface, in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .combine)
    }
}

private struct WeekGrid: View {
    @Environment(\.deskTheme) private var theme
    let days: [Date]
    let timetable: Timetable
    let now: Date

    var body: some View {
        let columns = days.filter { day in
            !Beijing.calendar.isDateInWeekend(day) || !timetable.lessons(on: day).isEmpty
        }.map { day in
            (day: day, byTime: Dictionary(grouping: timetable.lessons(on: day)) { Beijing.clock($0.startAt) })
        }
        let times = Set(columns.flatMap { $0.byTime.keys }).sorted()
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Text("Start").font(.caption).foregroundStyle(.secondary).frame(width: 55, alignment: .leading)
                ForEach(columns, id: \.day) { column in
                    let isToday = Beijing.calendar.isDate(column.day, inSameDayAs: now)
                    VStack(spacing: 2) {
                        Text(Beijing.weekday(column.day)).font(.callout.weight(.semibold))
                        Text(Beijing.shortDay(column.day)).font(.caption)
                    }
                    .foregroundStyle(isToday ? theme.primary : .secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(isToday ? theme.primary.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                }
            }
            if times.isEmpty {
                Text("No classes scheduled this week").foregroundStyle(.secondary).padding(.vertical, 35)
            }
            ForEach(times, id: \.self) { time in
                HStack(alignment: .top, spacing: 6) {
                    Text(time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .frame(width: 55, alignment: .leading).padding(.top, 8)
                    ForEach(columns, id: \.day) { column in
                        VStack(spacing: 4) {
                            ForEach(column.byTime[time] ?? []) { course in
                                weekCell(course)
                            }
                        }
                        .frame(minHeight: 48)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            }
        }
    }

    private func weekCell(_ course: SchoolLesson) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(course.title).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            Text(course.timeRange + (course.room.map { " · " + $0 } ?? ""))
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(7)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .background(course.contains(now) ? theme.primary.opacity(0.13) : theme.surface, in: RoundedRectangle(cornerRadius: 7))
        .help([course.title, course.timeRange, course.teacher, course.room].compactMap { $0 }.joined(separator: " · "))
        .accessibilityElement(children: .combine)
    }
}

struct LessonStatus: View {
    @Environment(\.deskTheme) private var theme
    let caption: LocalizedStringKey
    let lesson: SchoolLesson?
    let now: Date
    let empty: LocalizedStringKey
    var active = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // A menu extra inherits the menu bar's appearance, independently of the main window.
        let highlighted = active && lesson != nil
        let accent = theme.systemAccent(in: scheme)
        VStack(alignment: .leading, spacing: 5) {
            Label(caption, systemImage: active ? "clock.fill" : "arrow.right.circle")
                .font(.callout.weight(.semibold)).foregroundStyle(highlighted ? accent : .primary.opacity(0.8))
            (lesson.map { Text(verbatim: $0.title) } ?? Text(empty))
                .font(.headline).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if let lesson {
                Text(lesson.timeAndRoom(relativeTo: now))
                    .font(.callout.monospacedDigit()).foregroundStyle(.primary.opacity(0.8))
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(highlighted ? accent.opacity(0.12) : Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

struct TimetableMenuLabel: View {
    @ObservedObject var store: AssignmentStore
    @Environment(\.locale) private var locale

    var body: some View {
        Label(title, systemImage: "calendar").labelStyle(.titleAndIcon)
            .accessibilityLabel("Timetable: \(title)")
    }

    private var title: String {
        Timetable.menuSummary(covered: store.timetableCoversToday, current: store.currentLesson,
                              next: store.nextLesson, now: store.now, chinese: locale.identifier.hasPrefix("zh"))
    }
}

struct TimetableMenu: View {
    @AppStorage("appearanceTheme") private var theme: DeskTheme = .otter
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var store: AssignmentStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(Beijing.dayLabel(store.now)).font(.headline)
            LessonStatus(caption: "Current Class", lesson: store.currentLesson, now: store.now,
                         empty: store.timetableCoversToday ? "No class now" : "Timetable not updated", active: true)
            LessonStatus(caption: "Next Class", lesson: store.nextLesson, now: store.now,
                         empty: store.timetableCoversToday ? "No more classes scheduled" : "Timetable not updated")
            if let error = store.timetableIssue {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Open Timetable") { reveal(.timetable) }
                Button("Assignments") { reveal(.assignments) }
                Spacer()
                Button {
                    store.refreshTimetable()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh Timetable")
                .disabled(store.working == "timetable")
            }
            Divider()
            Toggle("Floating Timetable", isOn: $store.floatingTimetable)
                .toggleStyle(.checkbox)
            Button("Quit Assignment Overview") { NSApp.terminate(nil) }.buttonStyle(.link)
        }
        .padding(14)
        .frame(width: 286)
        .environment(\.deskTheme, theme)
        .tint(theme.systemAccent(in: scheme))
    }

    private func reveal(_ page: DeskPage) {
        store.page = page
        openWindow(id: "assignments")
        NSApp.activate(ignoringOtherApps: true)
        dismiss()
    }
}
