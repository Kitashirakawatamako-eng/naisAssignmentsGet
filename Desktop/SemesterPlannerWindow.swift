import SwiftUI

extension Color {
    static func plannerWarning(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 1, green: 0.44, blue: 0.41) : Color(red: 0.77, green: 0.13, blue: 0.15)
    }
}

struct SemesterPlannerWindow: View {
    @ObservedObject var store: AssignmentStore
    @Binding var selection: SemesterSelection
    @Environment(\.deskTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @State private var jumpToToday = 0
    @AppStorage("plannerHeatmapCollapsed") private var collapsed = false
    private var zh: Bool { locale.identifier.hasPrefix("zh") }

    var body: some View {
        let book = store.snapshot.gradeBook
        let timeline = SemesterTimeline(index: store.semesterIndex, startDay: book?.startDay,
                                        endDay: book?.endDay, selection: selection, now: store.now)
        VStack(spacing: 0) {
            header
            if let issue = store.syncIssue {
                HStack {
                    Label(issue, systemImage: "exclamationmark.circle").lineLimit(2)
                    Spacer()
                    if store.needsLogin { Button("Login Settings") { store.settingsOpen = true } }
                }.font(.callout).padding(.horizontal, 22).padding(.vertical, 7).background(.orange.opacity(0.1))
            }
            if store.loading && store.snapshot.tasks.isEmpty {
                ProgressView("Loading assignments").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.snapshot.tasks.isEmpty {
                ContentUnavailableView {
                    Label("No Assignments Yet", systemImage: "calendar")
                } description: {
                    Text("Click Sync Now to fetch your school assignments.")
                } actions: {
                    if store.needsSetup { Button("Sign In to School Account") { store.settingsOpen = true } }
                    else { Button("Sync Now") { store.sync() }.disabled(store.working != nil) }
                }
            } else {
                GeometryReader { area in
                    VStack(spacing: 0) {
                        // Keep the agenda in the same view slot. Resizing the chart
                        // must not recreate the scroll view or change its selection.
                        Group {
                            if collapsed {
                                compactControls(timeline, narrow: area.size.width < 1000)
                                    .padding(.vertical, 10)
                            } else {
                                VStack(spacing: 14) {
                                    controls(timeline, narrow: area.size.width < 1000)
                                    if selection.filter != .undated {
                                        PlannerHeatmap(timeline: timeline, now: store.now, selection: $selection, zh: zh)
                                            .frame(height: chartHeight(area.size))
                                    }
                                    filters(timeline)
                                }
                                .padding(.top, 14).padding(.bottom, 12)
                            }
                        }
                        .padding(.horizontal, 24)
                        .background(theme.surface)
                        Divider()
                        list(timeline)
                    }
                }
            }
        }
        .background(theme.background)
        .frame(minWidth: 850, minHeight: 560)
        .onChange(of: store.loading ? nil : store.courses.map(\.id), initial: true) { _, ids in
            if let ids, let course = selection.course, !ids.contains(course) {
                selection.course = nil
                selection.focus = nil
                selection.lastTask = nil
            }
        }
    }

    private var header: some View {
        DeskHeader(store: store, page: .planner, icon: "calendar.day.timeline.left", title: Text(zh ? "学期规划" : "Semester planner"),
                   subtitle: Text(Beijing.dayLabel(store.now))) {
            Button { store.sync() } label: {
                Label(store.working == "sync" ? LocalizedStringKey("Syncing…") : "Sync Now", systemImage: "arrow.clockwise")
            }.disabled(store.working != nil)
        }
    }

    private func period(_ timeline: SemesterTimeline) -> String {
        let start = timeline.start
        let end = timeline.end
        let year = Beijing.calendar.component(.year, from: start)
        if selection.scale == .month {
            let m = Beijing.calendar.component(.month, from: start)
            if zh { return "\(year)年\(m)月" }
            var calendar = Beijing.calendar
            calendar.locale = Locale(identifier: "en_US")
            return calendar.monthSymbols[m - 1] + " \(year)"
        }
        if selection.scale == .week && Beijing.calendar.isDate(start, equalTo: end, toGranularity: .year) {
            return Beijing.shortDay(start, chinese: zh) + " – " + Beijing.shortDay(end, chinese: zh)
        }
        return Beijing.day(start).replacingOccurrences(of: "-", with: ".") + " – " +
               Beijing.day(end).replacingOccurrences(of: "-", with: ".")
    }

    private func chartHeight(_ size: CGSize) -> CGFloat {
        let height = min(248, max(160, size.height * 0.36))
        switch selection.scale {
        case .semester: return height
        case .month: return max(184, height)
        case .week: return min(146, max(124, size.width * 0.124))
        }
    }

    private func chartToggle(narrow: Bool) -> some View {
        let title = collapsed ? (zh ? "展开热力图" : "Expand heatmap") : (zh ? "收起热力图" : "Collapse heatmap")
        let short = collapsed ? (zh ? "展开" : "Expand") : (zh ? "收起" : "Collapse")
        return Button {
            collapsed.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: collapsed ? "chevron.down" : "chevron.up").font(.caption.bold())
                Text(narrow ? short : title).font(.callout.weight(.medium))
            }
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 9).frame(height: 28)
            .foregroundStyle(theme.primary)
            .background(theme.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(collapsed ? (zh ? "恢复完整日历和每日预览" : "Restore the calendar and day preview")
              : (zh ? "只显示一周热力图，保留时间轴的范围和筛选" : "Show a single row without narrowing the timeline"))
    }

    @ViewBuilder private func navigation(_ timeline: SemesterTimeline) -> some View {
        if selection.scale != .semester {
            Button { selection.step(-1, from: timeline.start) } label: {
                Label(zh ? "上一页" : "Previous period", systemImage: "chevron.left").labelStyle(.iconOnly)
            }.disabled(!timeline.previous)
            Button { selection.step(1, from: timeline.start) } label: {
                Label(zh ? "下一页" : "Next period", systemImage: "chevron.right").labelStyle(.iconOnly)
            }.disabled(!timeline.next)
        }
        Button("Today") {
            selection.anchor = nil
            selection.focus = nil
            selection.lastTask = nil
            if selection.filter == .undated { selection.filter = .all }
            jumpToToday += 1
        }.help(zh ? "定位到今天或最近的任务" : "Jump to today or the nearest task")
    }

    private var coursePicker: some View {
        Picker(zh ? "科目" : "Subject", selection: Binding(get: { selection.course }, set: {
            selection.course = $0
            selection.lastTask = nil
        })) {
            Text(zh ? "全部科目" : "All subjects").tag(String?.none)
            ForEach(store.courses, id: \.id) { course in
                let duplicate = store.courses.contains { $0.id != course.id && $0.label == course.label }
                Text(zh || duplicate ? course.id : course.label).tag(Optional(course.id))
            }
        }.labelsHidden()
    }

    private func compactControls(_ timeline: SemesterTimeline, narrow: Bool) -> some View {
        HStack(spacing: narrow ? 6 : 10) {
            Picker(zh ? "时间范围" : "Period", selection: Binding(get: { selection.scale }, set: {
                if $0 != selection.scale { selection.show($0) }
            })) {
                Text(zh ? "学期" : "Semester").tag(SemesterSelection.Scale.semester)
                Text(zh ? "月" : "Month").tag(SemesterSelection.Scale.month)
                Text(zh ? "周" : "Week").tag(SemesterSelection.Scale.week)
            }.labelsHidden().frame(width: zh ? 66 : 98).help(period(timeline))
            navigation(timeline)
            Divider().frame(height: 16)
            if selection.filter == .undated {
                Spacer()
            } else {
                PlannerWeekStrip(timeline: timeline, now: store.now, selection: $selection, zh: zh)
                HeatmapLegend(zh: zh, compact: true)
            }
            coursePicker.frame(width: narrow ? 108 : 142)
            Picker(zh ? "任务筛选" : "Task filter", selection: Binding(get: { selection.filter }, set: {
                selection.filter = $0
                selection.lastTask = nil
            })) {
                Text("\(zh ? "全部" : "All")  \(timeline.total)").tag(SemesterSelection.Filter.all)
                Text("\(zh ? "待办" : "To do")  \(timeline.pending)").tag(SemesterSelection.Filter.pending)
                Text("\(zh ? "临期和逾期" : "Urgent")  \(timeline.urgent)").tag(SemesterSelection.Filter.urgent)
                if timeline.undated > 0 || selection.filter == .undated {
                    Text("\(zh ? "日期未定" : "Undated")  \(timeline.undated)").tag(SemesterSelection.Filter.undated)
                }
            }.labelsHidden().frame(width: zh ? 124 : 116)
            chartToggle(narrow: narrow)
        }
        .frame(height: 30)
    }

    private func controls(_ timeline: SemesterTimeline, narrow: Bool) -> some View {
        HStack(spacing: narrow ? 6 : 10) {
            Text(period(timeline)).font(.system(size: 17, weight: .semibold))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
            navigation(timeline)
            Spacer(minLength: 0)
            coursePicker.frame(width: narrow ? 108 : 148)
            Divider().frame(height: 16)
            HStack(spacing: 2) {
                scaleButton(.semester, zh ? "学期" : "Semester")
                scaleButton(.month, zh ? "月" : "Month")
                scaleButton(.week, zh ? "周" : "Week")
            }.fixedSize()
            chartToggle(narrow: narrow)
        }.frame(height: 30)
    }

    private func scaleButton(_ scale: SemesterSelection.Scale, _ label: String) -> some View {
        let active = selection.scale == scale
        return Button {
            if !active { selection.show(scale) }
        } label: {
            Text(label).font(.system(size: 14, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? theme.primary : .secondary)
                .padding(.horizontal, 11).frame(minWidth: 46, minHeight: 29)
                .background(active ? theme.primary.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }

    private func filters(_ timeline: SemesterTimeline) -> some View {
        HStack(spacing: 6) {
            filter(.all, zh ? "全部" : "All", count: timeline.total)
            filter(.pending, zh ? "待办" : "To do", count: timeline.pending)
            filter(.urgent, zh ? "临期和逾期" : "Urgent", count: timeline.urgent)
            if timeline.undated > 0 || selection.filter == .undated {
                filter(.undated, zh ? "日期未定" : "Undated", count: timeline.undated)
            }
            Spacer()
            if let cell = timeline.selected {
                Button {
                    selection.focus = nil
                    selection.lastTask = nil
                } label: {
                    Label(Beijing.shortDay(cell.date, chinese: zh), systemImage: "xmark.circle.fill")
                        .foregroundStyle(theme.primary)
                }.buttonStyle(.plain).help(zh ? "清除日期筛选" : "Clear selected day")
            }
            if selection.filter != .undated {
                HeatmapLegend(zh: zh).padding(.leading, 8)
            }
        }
    }

    private func filter(_ mode: SemesterSelection.Filter, _ label: String, count: Int) -> some View {
        let selected = mode == selection.filter
        let color: Color = mode == .urgent ? .plannerWarning(scheme) : theme.primary
        return Button {
            selection.filter = selected ? .all : mode
            selection.lastTask = nil
        } label: {
            HStack(spacing: 6) {
                if mode == .urgent { Image(systemName: "clock.badge.exclamationmark") }
                Text(label)
                Text(verbatim: String(count)).monospacedDigit().bold()
            }
            .font(.callout.weight(.medium)).foregroundStyle(selected || mode == .urgent ? color : .secondary)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(selected ? color.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func list(_ timeline: SemesterTimeline) -> some View {
        if timeline.days.isEmpty {
            VStack(spacing: 11) {
                Image(systemName: "calendar").font(.title2).foregroundStyle(theme.primary)
                if timeline.selected != nil {
                    Text(zh ? "当天没有符合条件的任务" : "No matching tasks on this day")
                    Button(zh ? "清除日期筛选" : "Clear selected day") { selection.focus = nil }
                } else {
                    Text(zh ? "这段时间没有符合条件的任务" : "No matching tasks in this period")
                    Button(zh ? "查看整个学期" : "Show all semester tasks") { selection = SemesterSelection() }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(timeline.days) { day in
                            AgendaDay(day: day, store: store, zh: zh, now: store.now) { id in
                                selection.lastTask = id
                                store.openAssignment(id)
                            }.id(day.id)
                        }
                    }
                    .padding(.horizontal, 24).padding(.vertical, 8)
                }
                .onAppear {
                    if let id = timeline.initialDay(now: store.now, selection: selection), id != timeline.days.first?.id {
                        proxy.scrollTo(id, anchor: .top)
                    }
                }
                .onChange(of: jumpToToday) { _, _ in
                    if let id = timeline.nearestDay(to: store.now) { proxy.scrollTo(id, anchor: .top) }
                }
            }
            // Never inherit an offset from a longer list when changing periods or filters.
            // Normal clock and task updates retain the current scroll position.
            .id(selection)
        }
    }
}

private struct AgendaDay: View {
    let day: SemesterTimeline.Day
    let store: AssignmentStore
    let zh: Bool
    let now: Date
    let open: (String) -> Void
    @Environment(\.deskTheme) private var theme

    var body: some View {
        let current = day.date.map { Beijing.calendar.isDate($0, inSameDayAs: now) } ?? false
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .trailing, spacing: 3) {
                if let date = day.date {
                    Text(Beijing.shortDay(date, chinese: zh)).font(.system(size: 16, weight: .semibold))
                    Text(current ? (zh ? "今天" : "Today") : Beijing.weekday(date))
                        .font(.callout).foregroundStyle(current ? theme.primary : .secondary)
                } else {
                    Text(zh ? "日期未定" : "Undated").font(.headline)
                }
            }
            .foregroundStyle(current ? theme.primary : .primary)
            .frame(width: 85, alignment: .trailing).padding(.top, 15)
            Rectangle().fill(theme.primary.opacity(0.24)).frame(width: 1)
                .overlay(alignment: .top) {
                    Circle().fill(current ? theme.primary : theme.surface).frame(width: 10, height: 10)
                        .overlay(Circle().stroke(theme.primary, lineWidth: 2))
                        .padding(.top, 20)
                }
            VStack(spacing: 0) {
                ForEach(day.entries) { entry in
                    AgendaRow(entry: entry, now: now, zh: zh, store: store) { open(entry.id) }
                    Divider()
                }
            }
            .padding(.vertical, 3)
        }
    }
}

private struct AgendaRow: View {
    let entry: TimelineTask
    let now: Date
    let zh: Bool
    let store: AssignmentStore
    let open: () -> Void
    @Environment(\.deskTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false
    private var task: Assignment { entry.task }
    private var urgentColor: Color { .plannerWarning(scheme) }

    var body: some View {
        let marker = entry.marker(at: now)
        let urgent = marker.urgent
        let tint = urgent ? urgentColor : theme.primary
        return Button(action: open) {
            HStack(spacing: 14) {
                time(urgent: urgent).frame(width: 91, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        if let pin = store.pinState(task.id) { Image(systemName: pin == .global ? "pin.fill" : "pin") }
                        Text(task.subject).lineLimit(1)
                        if !task.attachments.isEmpty { Image(systemName: "paperclip") }
                    }.font(.caption.weight(.medium)).foregroundStyle(theme.primary)
                    Text(task.title.isEmpty ? task.brief : task.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(urgent ? urgentColor : .primary)
                        .lineLimit(1).truncationMode(.tail)
                }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 4) {
                    if urgent, let due = entry.due {
                        Text(countdown(due))
                            .foregroundStyle(urgentColor).font(.callout.bold())
                    } else if let grade = task.grade {
                        Text(grade).font(.callout.bold())
                    }
                    HStack(spacing: 5) {
                        Image(systemName: marker.symbol).foregroundStyle(marker.color)
                            .accessibilityHidden(true)
                        Text(marker == .completed ? "Marked complete" : LocalizedStringKey(task.statusLabel))
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout).help(marker.title(zh: zh))
                }.lineLimit(1).frame(maxWidth: 162, alignment: .trailing)
                Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            .padding(.vertical, 9).padding(.horizontal, 12)
            .background(tint.opacity(hovered ? 0.11 : urgent ? 0.055 : 0), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .help(task.brief.isEmpty ? task.title : task.brief)
        .contextMenu {
            if !task.isGraded { CompletionActions(task: task, store: store) }
            PinMenu(task: task, store: store)
        }
    }

    @ViewBuilder private func time(urgent: Bool) -> some View {
        if let due = entry.due {
            let clock = Beijing.clock(due)
            Text(zh ? "\(clock) 截止" : "Due \(clock)").monospacedDigit()
                .foregroundStyle(urgent ? urgentColor : .primary).font(.callout.weight(.medium))
        } else {
            let kind = task.kind == "record" ? (zh ? "记录" : "Record") : (zh ? "布置日" : "Assigned")
            Text(entry.day == nil ? (zh ? "日期未定" : "Undated") : kind).foregroundStyle(.secondary).font(.callout)
        }
    }

    private func countdown(_ due: Date) -> String {
        let seconds = due.timeIntervalSince(now)
        if seconds < 0 { return zh ? "已逾期" : "Overdue" }
        if seconds < 60 { return zh ? "即将截止" : "Due now" }
        let minutes = Int(ceil(seconds / 60))
        let hours = minutes / 60, remainder = minutes % 60
        if hours == 0 { return zh ? "剩 \(minutes) 分钟" : "\(minutes)m left" }
        if remainder == 0 { return zh ? "剩 \(hours) 小时" : "\(hours)h left" }
        return zh ? "剩 \(hours) 小时 \(remainder) 分" : "\(hours)h \(remainder)m left"
    }
}
