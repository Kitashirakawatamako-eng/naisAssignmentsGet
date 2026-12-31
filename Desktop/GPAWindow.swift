import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct GPAWindow: View {
    @Environment(\.deskTheme) private var theme
    @ObservedObject var store: AssignmentStore
    @Environment(\.locale) private var locale
    @AppStorage private var saved: Data

    init(store: AssignmentStore) {
        self.store = store
        let account = store.root.lastPathComponent
        let key = "gradePreferences/" + account
        let defaults = UserDefaults.standard
        if defaults.data(forKey: key) == nil, let legacy = defaults.data(forKey: "gradePreferences"),
           defaults.string(forKey: "gradePreferencesMigratedTo") == nil {
            defaults.set(legacy, forKey: key)
            defaults.set(account, forKey: "gradePreferencesMigratedTo")
        }
        _saved = AppStorage(wrappedValue: Data(), key)
    }

    // One account/term/preferences generation. UI-only actions do not need to
    // merge imports, resolve aliases, parse preferences or regroup every grade.
    private struct Source: Equatable {
        let generation: UInt64
        let saved: Data
        let offline: Bool
        let language: String
    }
    private final class Cache {
        var source: Source?
        var preferences: GradePreferences?
        var records: [SchoolGrade]?
        var names: [String: String]?
        var published: [String: SchoolDynamicCourse]?
        var subjects: [(id: String, subject: String)]?
        var entries: [GoalCourse]?
        var courseGrades: [String: CourseGrades] = [:]
        var byCourse: [String: [SchoolGrade]]?
        var models: [String: RemainingCourse] = [:]
        var finals = true
    }
    @State private var cache = Cache()
    private var source: Source {
        Source(generation: store.gradeRevision, saved: saved, offline: offline, language: locale.identifier)
    }
    private var index: Cache {
        let current = source
        if cache.source != current {
            cache.source = current
            cache.preferences = nil
            cache.records = nil
            cache.names = nil
            cache.published = nil
            cache.subjects = nil
            cache.entries = nil
            cache.byCourse = nil
            cache.courseGrades.removeAll(keepingCapacity: true)
            cache.models.removeAll(keepingCapacity: true)
        }
        return cache
    }

    // Only the tab strip and the visible panel subscribe to route changes.
    // Keep the toolbar, status, course index and sheets out of that update.
    @Observable fileprivate final class Route {
        var manual = false
        var page = GradePage.overview
        var detail = CourseTab.overview
        var mode = GPAPlanner.Mode.items
    }
    @State private var route = Route()
    @State private var selectedCourse: String?
    fileprivate enum GradePage { case overview, reverse, details }
    private enum Tab: Hashable {
        case plan(GPAPlanner.Mode), manual, reverse, details
        var plannerMode: GPAPlanner.Mode? {
            switch self {
            case .plan(let mode): mode
            case .manual: .items
            case .reverse, .details: nil
            }
        }
    }
    fileprivate enum CourseTab { case overview, records, impact, estimates }
    @State private var trial = GradeTrial()
    @State private var undo: GoalSettings?
    @State private var suggestedTarget: Double?
    private var zh: Bool { locale.identifier.hasPrefix("zh") }
    @State private var goal = GoalSettings()
    @State private var loadedGoalKey = ""
    private var goalKey: String { "gpaGoal/" + store.root.lastPathComponent + "/" + term }
    @State private var ruleOpen = false
    @State private var scaleOpen = false
    @State private var creditsOpen = false
    @State private var reportedOpen = false
    @State private var scenarioOpen = false
    @State private var importOpen = false
    @State private var previewOpen = false
    @State private var offline = false
    @State private var importRows: [GradeCSV.Row] = []
    @State private var importIssue: String?

    private var book: SemesterGradeBook? { store.snapshot.gradeBook }
    private var term: String { offline ? "" : book?.semesterId ?? "" }
    private var schoolGrades: [SchoolGrade] { offline ? [] : book?.records ?? [] }
    private var dynamic: SchoolDynamicGrades? { offline ? nil : book?.dynamic }
    private var allRecords: [SchoolGrade] {
        let index = index
        if let records = index.records { return records }
        let imported = store.importedGrades.terms[term] ?? []
        let result = imported.isEmpty ? schoolGrades : GradeCSV.merged(school: schoolGrades, imported: imported)
        index.records = result
        return result
    }
    private var preferences: GradePreferences {
        let index = index
        if let value = index.preferences { return value }
        let value = (try? JSONDecoder().decode(GradePreferences.self, from: saved)) ?? GradePreferences()
        index.preferences = value
        return value
    }

    private var localCourseNames: [String: String] {
        let index = index
        if let names = index.names { return names }
        var names = offline ? [:] : Dictionary(uniqueKeysWithValues: store.courses.map { ($0.id, $0.label) })
        for grade in (offline ? [] : book?.schoolScores ?? []) where names[grade.course] == nil { names[grade.course] = grade.subject }
        for grade in allRecords where names[grade.course] == nil { names[grade.course] = grade.subject }
        index.names = names
        return names
    }

    private var schoolCourseByID: [String: SchoolDynamicCourse] {
        let index = index
        if let published = index.published { return published }
        let visibility = CourseVisibility()
        let current = (dynamic?.courses ?? []).filter { visibility.allows($0.name, $0.englishName) }
        let local = localCourseNames
        let matches = current.map { schoolCourse in
            let aliases = schoolCourse.aliases
            let exact = local.keys.filter { aliases.contains($0) }
            return exact.isEmpty ? local.filter { aliases.contains($0.value) }.map(\.key) : exact
        }
        let counts = Dictionary(grouping: matches.flatMap { $0 }, by: { $0 })
        let result = Dictionary(uniqueKeysWithValues: zip(current, matches).map { course, candidates in
            if candidates.count == 1, let id = candidates.first, counts[id]?.count == 1 { return (id, course) }
            return ("school:" + course.id, course)
        })
        index.published = result
        return result
    }

    private var courses: [(id: String, subject: String)] {
        let index = index
        if let subjects = index.subjects { return subjects }
        var names = localCourseNames
        for (id, course) in schoolCourseByID where names[id] == nil {
            let name = locale.identifier.hasPrefix("en") && !course.englishName.isEmpty ? course.englishName : course.name
            names[id] = name.isEmpty ? course.className : name
        }
        let result = names.map { (id: $0.key, subject: $0.value) }
            .sorted { $0.subject.localizedStandardCompare($1.subject) == .orderedAscending }
        index.subjects = result
        return result
    }

    private var activeCourse: String? {
        if let selectedCourse, courses.contains(where: { $0.id == selectedCourse }) { return selectedCourse }
        return courses.first?.id
    }

    private var syncTitle: LocalizedStringKey {
        switch store.gradePhase {
        case .idle: return "Sync Semester Grades"
        case .queued: return "Grade sync queued"
        case .summary: return "Reading course grades…"
        case .records: return "Reading task scores…"
        case .projects: return "Matching categories…"
        }
    }

    private var guided: Bool { dynamic?.courses.isEmpty == false }

    private var tab: Tab {
        switch route.page {
        case .overview: return guided && !route.manual ? .plan(route.mode) : .manual
        case .reverse: return .reverse
        case .details: return .details
        }
    }

    private func select(_ next: Tab) {
        guard next != tab else { return }
        let previous = route.manual
        switch next {
        case .plan(let value):
            route.mode = value
            route.manual = false
            route.page = .overview
        case .manual:
            route.manual = true
            route.page = .overview
        case .reverse:
            suggestedTarget = nil
            route.page = .reverse
        case .details: route.page = .details
        }
        if previous != route.manual { persistGoal() }
    }

    private var sourceTitle: Text {
        if offline { return Text("Offline Grade Import") }
        if let checked = Beijing.parse(dynamic?.checkedAt ?? book?.checkedAt) {
            return dynamic?.fromDump == true ? Text("Captured \(Beijing.dateTime(checked))") : Text("Updated \(Beijing.dateTime(checked))")
        }
        return Text("Semester grades and goals")
    }

    private struct RouteTabs: View {
        let owner: GPAWindow
        let tabs: [(Tab, String)]

        var body: some View {
            let selected = owner.tab
            GradeTabs(options: tabs, selection: Binding(get: { selected }, set: owner.select), separatorBefore: .reverse)
        }
    }

    private var navigation: some View {
        var tabs: [(Tab, String)] = []
        if guided {
            tabs = [(.plan(.items), zh ? "逐项试算" : "By item"),
                    (.plan(.quick), zh ? "快速试算" : "Quick forecast"),
                    (.plan(.target), zh ? "目标反推" : "GPA target")]
        }
        tabs += [(.manual, zh ? "总评试算" : "By grade"), (.reverse, zh ? "单科反推" : "Score needed"),
                 (.details, zh ? "课程成绩" : "Course details")]
        return HStack(spacing: 10) {
            RouteTabs(owner: self, tabs: tabs)
            Spacer(minLength: 0)
            if let dynamic, let gpa = dynamic.gpa {
                Text(dynamic.archived ? "Archived GPA" : "Dynamic GPA").gradeCaption()
                GradeNumber(text: gpaText(gpa), size: 21).foregroundStyle(theme.primary)
                if let limit = GoalCourse.maximum(goalCourses) {
                    ViewThatFits(in: .horizontal) {
                        Text("Theoretical maximum \(gpaText(limit))").gradeCaption().fixedSize()
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                    }.help(Text("Theoretical maximum \(gpaText(limit))") + Text(" · ") + Text("Credit-weighted maximum for included courses"))
                }
            } else if !offline, let school = book?.schoolGpa {
                Text("SchoolPal GPA").gradeCaption()
                GradeNumber(text: school, size: 21).foregroundStyle(theme.primary)
            }
        }
        .padding(.horizontal, 26)
        .background(theme.primary.opacity(0.035))
        .overlay(alignment: .bottom) { Divider() }
    }

    private struct PanelRevision: Equatable {
        let source: Source
        let goal: GoalSettings
        let course: String?
        let target: Double?
    }

    private struct PanelID: Hashable {
        let tab: Tab
        let detail: CourseTab?
    }

    private struct Panels: View {
        let owner: GPAWindow

        var body: some View {
            let tab = owner.tab
            let key = PanelID(tab: tab, detail: tab == .details ? owner.route.detail : nil)
            let revision = PanelRevision(source: owner.source, goal: owner.goal,
                                         course: tab.plannerMode == nil ? owner.activeCourse : nil,
                                         target: tab == .reverse ? owner.suggestedTarget : nil)
            RetainedPages(selection: key, revision: revision) { panel in
                owner.panel(panel.tab, detail: panel.detail ?? .overview)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func persistGoal() {
        guard loadedGoalKey == goalKey else { return }
        var value = goal
        value.manualMode = route.manual
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: goalKey) }
    }

    @ViewBuilder private func panel(_ pane: Tab, detail: CourseTab) -> some View {
        if let mode = pane.plannerMode {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    let entries = goalCourses
                    GPAPlanner(entries: entries, models: remainingCourses(entries),
                               fullSnapshot: book?.fullTaskSnapshot == true, schoolScale: dynamic?.courses.isEmpty == false,
                               exampleScale: dynamic?.courses.isEmpty != false && preferences.scale.isEmpty,
                               goal: $goal, manualMode: pane == .manual, mode: Binding(get: { mode }, set: { route.mode = $0 }), trial: $trial, undo: $undo, editCredits: { creditsOpen = true }, editScale: { scaleOpen = true },
                               editTasks: { scenarioOpen = true }) { id, threshold in
                        selectedCourse = id
                        suggestedTarget = threshold
                        route.page = .reverse
                    }.id(goalKey)
                    transcriptGPA
                }
                .padding(.horizontal, 28).padding(.vertical, 18)
                .frame(maxWidth: 1300).frame(maxWidth: .infinity)
            }
        } else if let course = activeCourse {
            HStack(spacing: 0) {
                sidebar.frame(width: 232)
                Divider()
                let data = grades(for: course)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if pane == .reverse {
                            reverseCalculator(course, data)
                        } else {
                            courseSummary(course, data)
                            GradeTabs(options: [
                                (.overview, zh ? "成绩构成" : "Breakdown"),
                                (.records, zh ? "成绩记录" : "Scores"),
                                (.impact, zh ? "任务影响" : "Task impact"),
                                (.estimates, zh ? "分类与绩点试算" : "Projections")
                            ], selection: Binding(get: { detail }, set: { route.detail = $0 }), compact: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .overlay(alignment: .bottom) { Divider() }
                            switch detail {
                            case .overview:
                                breakdown(course, data)
                            case .records:
                                scores(course, data: data)
                            case .impact:
                                taskImpact(course)
                            case .estimates:
                                if data.rule.weighted, !data.scenarioCategories.isEmpty {
                                    categoryForecast(course, data)
                                }
                                estimatePanel(course)
                            }
                        }
                    }
                    .padding(.horizontal, 25).padding(.vertical, 22)
                    .frame(maxWidth: 1020)
                    .frame(maxWidth: .infinity)
                }
                .id(ruleKey(course))

            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            DeskHeader(store: store, page: .grades, icon: "chart.bar.xaxis", title: Text("Grades"),
                       subtitle: sourceTitle) {
                Button {
                    store.syncSemesterGrades()
                } label: {
                    Label(syncTitle, systemImage: store.gradePhase == .queued ? "clock" : "arrow.clockwise")
                }
                .disabled(store.gradePhase != .idle)
                .help("Sync published grades and ungraded task categories without downloading attachments.")
                Menu {
                    Link("Open School Grades", destination: URL(string: "https://naisstu.schoolis.cn/Home#!/realtime/list")!)
                    Button("Import School Grades Dump…") { chooseDump() }.disabled(store.foregroundBusy)
                    Button("Import Grades CSV…") { importOpen = true }
                    Button("Record Transcript GPA…") { reportedOpen = true }
                    Button("Copy Grade Sync Diagnostics") { store.copyGradeDiagnostics() }
                    if book?.semesterId != nil, store.importedGrades.terms[""]?.isEmpty == false {
                        Toggle("View Offline Grades", isOn: $offline)
                    }
                } label: { Label("Grade Tools", systemImage: "ellipsis.circle") }
                .fixedSize()
            }
            if !courses.isEmpty { navigation }
            if store.gradePhase == .queued {
                Label("Grades will sync automatically after the current request finishes.", systemImage: "clock")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                Divider()
            }
            if let issue = importIssue ?? (offline ? nil : store.gradeIssue ?? book?.syncIssue), store.gradePhase == .idle {
                Label(LocalizedStringKey(issue), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                Divider()
            }
            if !offline, let issue = book?.dynamicIssue, store.gradePhase == .idle, issue != store.gradeIssue {
                Label(LocalizedStringKey(issue), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                Divider()
            }
            if !courses.isEmpty {
                Panels(owner: self)
                .id(goalKey)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "chart.bar.xaxis").font(.system(size: 36, weight: .light)).foregroundStyle(theme.primary)
                    Text("No Grades Yet").font(.title2.weight(.semibold))
                    Text("Sync semester grades to get started.").foregroundStyle(.secondary)
                    HStack {
                        Button(syncTitle) { store.syncSemesterGrades() }
                            .buttonStyle(GradeActionStyle()).disabled(store.gradePhase != .idle)
                        Button("Import Grades CSV…") { importOpen = true }
                    }.controlSize(.large).padding(.top, 9)
                    schoolGPA
                    transcriptGPA
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(theme.surface)
        .tint(theme.primary)
        .frame(minWidth: 960, minHeight: 570)
        .onChange(of: goalKey, initial: true) { _, key in
            let saved = UserDefaults.standard.data(forKey: key)
            goal = saved.flatMap { try? JSONDecoder().decode(GoalSettings.self, from: $0) } ?? GoalSettings()
            route.manual = goal.manualMode == true
            route.mode = .items
            undo = nil
            trial = GradeTrial()
            loadedGoalKey = key
        }
        .onChange(of: goal) { _, _ in persistGoal() }
        .sheet(isPresented: $ruleOpen) {
            if let course = activeCourse {
                CourseRuleEditor(initial: rule(for: course), groups: groupsForRules(course),
                                 title: courses.first { $0.id == course }?.subject ?? course) { value in
                    update { $0.rules[ruleKey(course)] = value }
                }
                .environment(\.locale, locale)
            }
        }
        .sheet(isPresented: $scaleOpen) {
            GPAScaleEditor(initial: preferences.scale) { value in update { $0.scale = value } }
            .environment(\.locale, locale)
        }
        .sheet(isPresented: $creditsOpen) {
            GradeCreditEditor(courses: courses.map { GradeCreditEditor.Row(id: $0.id, subject: $0.subject, rule: rule(for: $0.id)) }) { rows in
                update { pref in for row in rows { pref.rules[ruleKey(row.id)] = row.rule } }
            }
            .environment(\.locale, locale)
        }
        .sheet(isPresented: $reportedOpen) {
            TranscriptGPAEditor(initial: preferences.reported?[term] ?? ReportedGPA()) { value in
                update { $0.reported = ($0.reported ?? [:]).merging([term: value]) { _, new in new } }
            }
            .environment(\.locale, locale)
        }
        .sheet(isPresented: $scenarioOpen) {
            let entries = goalCourses
            GradeScenarioEditor(courses: entries.map { entry in
                TaskProjection.Course(goal: entry, grades: grades(for: entry.id, applyCounts: false))
            }, initial: preferences.scenarios?[term] ?? [], counts: preferences.itemCounts ?? [:],
                term: term, goal: goal) { items, counts, projections in
                update { pref in
                    pref.scenarios = (pref.scenarios ?? [:]).merging([term: items]) { _, new in new }
                    pref.itemCounts = counts
                }
                if let projections {
                    goal.forecasts = projections
                    route.manual = true
                    persistGoal()
                }
            }
            .environment(\.locale, locale)
        }
        .fileImporter(isPresented: $importOpen, allowedContentTypes: [.commaSeparatedText]) { selected in
            do {
                let url = try selected.get()
                let granted = url.startAccessingSecurityScopedResource()
                defer { if granted { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard size.isRegularFile == true, (size.fileSize ?? Int.max) <= 5_000_000 else { throw GradeCSV.ImportError.format }
                importRows = try GradeCSV.parse(Data(contentsOf: url))
                importIssue = nil
                previewOpen = true
            } catch { importIssue = error.localizedDescription }
        }
        .sheet(isPresented: $previewOpen) { importPreview.environment(\.locale, locale) }
    }

    private func chooseDump() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = String(localized: "Import")
        panel.begin { response in
            if response == .OK, let folder = panel.url { store.importGradeDump(folder) }
        }
    }

    private func categoryForecast(_ course: String, _ data: CourseGrades) -> some View {
        let key = ruleKey(course)
        let inputs = preferences.categoryForecasts?[key] ?? [:]
        let entries = goalCourses
        let entry = entries.first { $0.id == course }
        func save(_ values: [String: String]) {
            update { pref in
                var drafts = pref.categoryForecasts ?? [:]
                drafts[key] = values
                pref.categoryForecasts = drafts
            }
        }
        return GradeSection {
            HStack {
                Text("Forecast final category averages").gradeHeading()
                Spacer()
                Button("Reset") { save([:]) }.disabled(inputs.isEmpty)
            }
            Text("Leave blank to keep the category average. A first score activates the category weight.")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("School category")
                    Spacer()
                    Text(zh ? "权重" : "Weight").frame(width: 70, alignment: .trailing)
                    Text(zh ? "当前均分" : "Average").frame(width: 72, alignment: .trailing)
                    Color.clear.frame(width: 15, height: 1)
                    Text(zh ? "预计均分" : "Estimate").frame(width: 90)
                }.gradeCaption()
                let weights = data.weights ?? [:]
                ForEach(data.scenarioCategories, id: \.self) { name in
                    HStack {
                        Text(verbatim: name)
                        Spacer()
                        Text(verbatim: percentText((weights[name] ?? 0) * 100)).foregroundStyle(.secondary)
                            .frame(width: 70, alignment: .trailing)
                        Text(verbatim: data.categoryPercent(name).map(percentText) ?? "—")
                            .frame(width: 72, alignment: .trailing)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        TextField("0–100", text: Binding(
                            get: { inputs[name] ?? "" },
                            set: { value in
                                var next = preferences.categoryForecasts?[key] ?? [:]
                                next[name] = value.isEmpty ? nil : value
                                save(next)
                            }
                        )).labelsHidden().multilineTextAlignment(.center).frame(width: 90).accessibilityLabel(name)
                    }
                }
                Divider()
                if let value = data.finalPercent(overrides: inputs) {
                    let after = entry?.replacingPercent(value)
                    HStack(spacing: 25) {
                        VStack(alignment: .leading) {
                            Text("Projected course grade").gradeCaption()
                            GradeNumber(text: percentText(value), size: 21)
                        }
                        if let after, let points = after.points {
                            VStack(alignment: .leading) {
                                Text("Course GPA points").gradeCaption()
                                GradeNumber(text: gpaText(points), size: 21)
                            }
                            let changed = entries.map { $0.id == course ? after : $0 }
                            if let average = GoalCourse.total(changed)?.average {
                                VStack(alignment: .leading) {
                                    Text("Projected semester GPA").gradeCaption()
                                    GradeNumber(text: gpaText(average), size: 21).foregroundStyle(theme.primary)
                                }
                            }
                            Spacer()
                            Button("Apply to forecasts") {
                                goal.setForecast(after.forecastText(value), for: course)
                                select(.manual)
                            }.buttonStyle(GradeActionStyle()).disabled(goal.lockedCourses.contains(course) || inputs.isEmpty)
                        }
                    }
                } else {
                    Text("Check the category percentages and weights.").foregroundStyle(.orange)
                }
            }.monospacedDigit().textFieldStyle(.roundedBorder).padding(.vertical, 7)
            Divider()
        }
    }

    private func taskImpact(_ course: String) -> some View {
        let key = ruleKey(course)
        let school = schoolCourseByID[course]
        let data = grades(for: course, applyCounts: false)
        let entry = goalCourses.first { $0.id == course }
        let rows = Binding<[PlannedGrade]>(
            get: { preferences.courseScenarios?[key] ?? [] },
            set: { items in
                update { pref in
                    var drafts = pref.courseScenarios ?? [:]
                    drafts[key] = items.isEmpty ? nil : items
                    pref.courseScenarios = drafts
                }
            }
        )
        return GradeSection {
            CourseTaskImpactEditor(courseID: course, school: school, grades: data, items: rows,
                                   counts: countBinding(course), entry: entry).id(key)
        }
    }

    private func publishedScore(_ course: String) -> String? {
        offline ? nil : book?.schoolScores?.first { $0.course == course }?.value
    }

    private var sidebar: some View {
        let published = schoolCourseByID
        let rows = courses
        let active = activeCourse
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Subjects").fontWeight(.semibold)
                Spacer()
                Text(verbatim: "\(rows.count)").foregroundStyle(.secondary)
            }.padding(.horizontal, 21).padding(.vertical, 14)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(rows, id: \.id) { course in
                            let source = published[course.id]
                            let selected = course.id == active
                            let display = source?.percent.map(percentText) ?? source?.level ?? publishedScore(course.id) ?? "—"
                            Button {
                                if !selected {
                                    selectedCourse = course.id
                                    suggestedTarget = nil
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(course.subject).font(.system(size: 14, weight: .medium)).lineLimit(2)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    HStack(spacing: 8) {
                                        Text(verbatim: display)
                                        Spacer(minLength: 0)
                                        if let points = source?.points { Text(verbatim: "\(gpaText(points)) GPA") }
                                    }.font(.system(size: 12)).monospacedDigit().foregroundStyle(selected ? theme.primary : Color.secondary)
                                }
                                .foregroundStyle(selected ? theme.primary : Color.primary)
                                .padding(.horizontal, 12).padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .background(theme.primary.opacity(selected ? 0.105 : 0), in: RoundedRectangle(cornerRadius: 7))
                            .overlay(alignment: .leading) {
                                if selected { Capsule().fill(theme.primary).frame(width: 3, height: 28) }
                            }
                            .gradeHover()
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .help(course.subject)
                            .id(course.id)
                        }
                    }.padding(.horizontal, 9).padding(.bottom, 12)
                }
                .onChange(of: active, initial: true) { _, id in
                    if let id { reader.scrollTo(id) }
                }
                .onMoveCommand { direction in
                    guard let index = rows.firstIndex(where: { $0.id == active }),
                          direction == .up || direction == .down else { return }
                    let next = index + (direction == .up ? -1 : 1)
                    if rows.indices.contains(next) {
                        selectedCourse = rows[next].id
                        suggestedTarget = nil
                    }
                }
            }
        }
        .background(theme.primary.opacity(0.032))
    }

    private func courseSummary(_ course: String, _ data: CourseGrades) -> some View {
        let published = schoolCourseByID[course]
        let official = published?.percent.map(percentText) ?? published?.level ?? publishedScore(course) ?? data.percent().map(percentText)
        return GradeSection {
            HStack {
                Text(courses.first { $0.id == course }?.subject ?? course).font(.system(size: 21, weight: .semibold))
                Spacer()
                Button(zh ? "单科反推" : "Score needed") { select(.reverse) }
                Button("Course Rules…") { ruleOpen = true }
            }
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                GradeNumber(text: official ?? "—", size: 36).foregroundStyle(theme.primary)
                if let published {
                    if published.percent != nil, let level = published.level, !level.isEmpty {
                        Text(level).font(.title3.weight(.semibold))
                    }
                    if let points = published.points { Text("Course GPA Points \(gpaText(points))").font(.headline) }
                    Spacer()
                    if !data.averagesItems, let estimated = data.percent() {
                        Text("Local estimate \(percentText(estimated))").gradeCaption()
                    }
                    Text("School course grade").gradeCaption()
                } else {
                    Text(publishedScore(course) == nil ? "Local course estimate" : "SchoolPal course grade").gradeCaption()
                }
            }
        }
    }

    private func breakdown(_ course: String, _ data: CourseGrades) -> some View {
        let published = schoolCourseByID[course]
        let history = (book?.categoryHistory ?? []).filter { !offline && $0.courseId == published?.id }
        return VStack(alignment: .leading, spacing: 16) {
            if let categories = published?.categories, !categories.isEmpty {
                HStack {
                    Text("School Grade Categories").gradeHeading()
                    Spacer()
                    Text(zh ? "权重" : "Weight").gradeCaption().frame(width: 62, alignment: .trailing)
                    Text(zh ? "类别均分" : "Average").gradeCaption().frame(width: 184, alignment: .trailing)
                    Text(zh ? "等级" : "Level").gradeCaption().frame(width: 40, alignment: .trailing)
                }
                VStack(spacing: 5) {
                    ForEach(Array(categories.enumerated()), id: \.offset) { _, item in SchoolCategoryRow(item: item) }
                }
                Divider()
            }
            GradeTrend(observations: history, records: records(for: course), preferences: preferences)
            Divider()
            if let ranges = published?.ranges, !ranges.isEmpty {
                DisclosureGroup("School GPA Scale") {
                    ForEach(Array(ranges.sorted { $0.minimum > $1.minimum }.enumerated()), id: \.offset) { _, range in
                        HStack {
                            Text(range.level).frame(width: 45, alignment: .leading)
                            Text("\(range.includesMinimum ? "≥" : ">")\(percentText(range.minimum)) · \(range.includesMaximum ? "≤" : "<")\(percentText(range.maximum))")
                            Spacer()
                            if let points = range.points { Text(gpaText(points)).monospacedDigit() }
                        }.padding(.vertical, 2)
                    }
                }
            }
            Text(data.averagesItems ? LocalizedStringKey("\(data.scored) items inferred from published grades") :
                    LocalizedStringKey("\(data.scored) scored · \(data.unscored) incomplete · \(data.omitted) excluded"))
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Grade data sources") { coverage }
            if data.rule.weighted, data.percent() == nil {
                Text("Use Course Rules to complete category weights and points.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private var coverage: some View {
        if offline || (term.isEmpty && store.importedGrades.terms[""]?.isEmpty == false) {
            Text("Offline Grade Import").font(.caption).foregroundStyle(.secondary)
        } else if let start = book?.startDay, let end = book?.endDay {
            Text("Semester range: \(start) – \(end)").font(.caption).foregroundStyle(.secondary)
        }
        let days = allRecords.compactMap(\.day).sorted()
        if let first = days.first, let last = days.last {
            Text("Available grade dates: \(first) – \(last)").font(.caption).foregroundStyle(.secondary)
        }
        if !offline, let imported = Beijing.parse(book?.checkedAt) {
            Text("Published semester grades fetched \(Beijing.dateTime(imported))")
                .font(.caption).foregroundStyle(.secondary)
            if let count = book?.sourcePublishedCount {
                Text("\(count) published entries available from the school list")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else if !offline {
            Text("Based on cached grades. Sync the semester for a wider date range.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if !offline, book?.syncIssue != nil, let failed = Beijing.parse(book?.lastAttemptAt) {
            Text("Last attempted \(Beijing.dateTime(failed))").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func reverseCalculator(_ course: String, _ data: CourseGrades) -> some View {
        let semester = goalCourses
        let entry = semester.first { $0.id == course }
        let model = entry.flatMap { remainingCourses([$0]).first }
        let name = courses.first { $0.id == course }?.subject ?? course
        return CourseCalculator(name: name, entry: entry, model: model, data: data, initialTarget: suggestedTarget,
                                fullSnapshot: book?.fullTaskSnapshot == true, goal: $goal,
                                editRules: { ruleOpen = true }, showOverview: {
                                    select(.plan(.items))
                                }, semester: semester).id(goalKey + ruleKey(course))
    }

    private func estimatePanel(_ course: String) -> some View {
        let pref = preferences
        let key = ruleKey(course)
        let rows = pref.sectionPlans?[key] ?? []
        let published = schoolCourseByID
        let current = OverallEstimate(records: allRecords, courses: courses.map(\.id), term: term, preferences: pref, published: published)
        let projected = OverallEstimate(records: allRecords, courses: courses.map(\.id), term: term, preferences: pref,
                                        projected: true, published: published)
        let priorKey = term + (current.maximum == 5 ? "/weighted" : "/4")
        let prior = pref.priorTerms?[priorKey] ?? PriorGPA()
        func save(_ rows: [GradeSectionInput]) {
            update { $0.sectionPlans = ($0.sectionPlans ?? [:]).merging([key: rows]) { _, new in new } }
        }
        func field(_ id: UUID, _ path: WritableKeyPath<GradeSectionInput, String>) -> Binding<String> {
            Binding(get: { rows.first { $0.id == id }?[keyPath: path] ?? "" }, set: { value in
                var next = preferences.sectionPlans?[key] ?? []
                if let i = next.firstIndex(where: { $0.id == id }) { next[i][keyPath: path] = value; save(next) }
            })
        }
        func previous(_ path: WritableKeyPath<PriorGPA, String>) -> Binding<String> {
            Binding(get: { prior[keyPath: path] }, set: { value in
                update {
                    var terms = $0.priorTerms ?? [:]
                    terms[priorKey, default: PriorGPA()][keyPath: path] = value
                    $0.priorTerms = terms
                }
            })
        }
        func display(_ value: Double?) -> String {
            value.map { String(format: "%.2f / %d.0", $0, current.maximum) } ?? "—"
        }
        return GradeSection {
            HStack {
                Text("Example scale comparison").gradeHeading()
                Spacer()
                Picker("Display scale", selection: Binding(get: { current.maximum }, set: { value in update { $0.weightedEstimate = value == 5 } })) {
                    Text("Unweighted 4.0").tag(4)
                    Text("Weighted 5.0").tag(5)
                }.pickerStyle(.segmented).fixedSize()
            }
            HStack(alignment: .firstTextBaseline) {
                Text("Semester total").gradeCaption()
                GradeNumber(text: display(current.total.average), size: 20)
                Spacer()
                Text("\(current.total.courses) of \(current.eligible) courses included").gradeCaption()
            }
            Text("90 / 80 / 70 / 60% earn 4 / 3 / 2 / 1 points. Weighted GPA adds 1 for AP or 0.5 for Honors on passing grades, up to 5. Change bonuses in Course Credits. Blank credits count as 1.").font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Cumulative GPA across semesters") {
                HStack {
                    input("Previous cumulative GPA", text: previous(\.average))
                    input("Previous credits", text: previous(\.credits))
                }
                Text("Use your previous GPA on the selected scale and enter this semester’s actual course credits.").font(.caption)
                LabeledContent("Cumulative estimate", value: display(current.cumulative(prior: prior)))
            }
            Divider()
            DisclosureGroup("Manually substitute final category grades") {
                Text("Enter expected final percentages and weights for the selected course. Weights must total 100%. Other courses keep their current grades unless you enter a plan for them.").font(.caption)
                ForEach(rows) { row in
                    HStack {
                        input("Section", text: field(row.id, \.name))
                        input("Weight (%)", text: field(row.id, \.weight))
                        input("Expected score (%)", text: field(row.id, \.score))
                        Button { save(rows.filter { $0.id != row.id }) } label: { Image(systemName: "minus.circle") }.accessibilityLabel("Remove section")
                    }
                }
                Button("Add section") {
                    let names = groupsForRules(course).filter { name in !rows.contains { $0.name == name } }
                    let name = names.first ?? ""
                    save(rows + [GradeSectionInput(name: name, weight: rule(for: course).weights[name] ?? "", score: "")])
                }
                if let percent = GradeSectionInput.projectedPercent(rows) {
                    LabeledContent("Projected course grade", value: percentText(percent))
                }
                if !projected.valid { Text("Complete all planned scores and make each planned course’s weights total 100%.").foregroundStyle(.orange) }
                LabeledContent("Projected semester GPA", value: display(projected.valid ? projected.total.average : nil))
                if !prior.credits.isEmpty { LabeledContent("Projected cumulative GPA", value: display(projected.cumulative(prior: prior))) }
            }
        }
    }

    private func remainingCourses(_ entries: [GoalCourse]) -> [RemainingCourse] {
        guard let dynamic, let book else { return [] }
        let index = index
        if index.finals != goal.options.includeFinals {
            index.finals = goal.options.includeFinals
            index.models.removeAll(keepingCapacity: true)
        }
        let school = schoolCourseByID
        let aliases = Dictionary(grouping: dynamic.courses.flatMap { Array($0.aliases) }, by: { $0 })
        let counts = preferences.itemCounts ?? [:]
        return entries.map { entry in
            let settings = goal.remaining?[entry.id] ?? .init()
            let locked = goal.lockedCourses.contains(entry.id)
            if let cached = index.models[entry.id], cached.settings == settings, cached.locked == locked { return cached }
            let course = school[entry.id]
            let names = (course?.aliases ?? []).filter { aliases[$0]?.count == 1 }.union([entry.id])
            let model = RemainingCourse(course: entry, school: course,
                items: (book.ungraded ?? []).filter { names.contains($0.course) },
                records: book.records.filter { names.contains($0.course) },
                counts: counts[ruleKey(entry.id)] ?? [:], settings: settings,
                locked: locked, archived: dynamic.archived, includeFinals: index.finals)
            index.models[entry.id] = model
            return model
        }
    }

    private var goalCourses: [GoalCourse] {
        let index = index
        if let entries = index.entries { return entries }
        let school = schoolCourseByID
        let pref = preferences
        let fallback = GPAScale(pref.scale.isEmpty ? GPAScale.example : pref.scale)
        let grouped = groupedRecords
        let result: [GoalCourse] = courses.compactMap { row in
            let rule = pref.rules[ruleKey(row.id)] ?? GradingRule()
            let published = school[row.id]
            guard rule.excludedFromGPA != true, published?.includedInGpa != false,
                  dynamic?.courses.isEmpty != false || published != nil else { return nil }
            let percent = published != nil ? published?.percent : CourseGrades(records: grouped[row.id] ?? [], rule: rule,
                        groups: pref.groups, excluded: pref.omitted).percent()
            let scale = published == nil ? fallback : published?.scale
            let bonus = published == nil ? GradePoints.number(rule.bonus) ?? 0 : 0
            let points = published?.points ?? percent.flatMap { scale?.points(at: $0) }.map { $0 + bonus }
            return GoalCourse(id: row.id, name: row.subject, percent: percent, points: points,
                              credits: rule.planningCredits, scale: scale, bonus: bonus,
                              assumedCredit: rule.credits.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        index.entries = result
        return result
    }

    private func scores(_ course: String, data: CourseGrades) -> some View {
        let categories = groupsForRules(course)
        let rows = records(for: course)
        let pref = preferences
        let byCategory = Dictionary(grouping: rows) { pref.groups[$0.id] ?? $0.group }
        return GradeRecords(groups: byCategory, omitted: pref.omitted, hasEarlier: !data.rule.pastPoints.isEmpty) { row in
            scoreRow(row, excluded: pref.omitted.contains(row.id), categories: data.rule.weighted ? categories : [])
        }
    }

    private func scoreRow(_ row: SchoolGrade, excluded: Bool, categories: [String]) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title).fontWeight(.medium).lineLimit(2).help(row.title)
                HStack(spacing: 5) {
                    if let day = row.day { Text(day) }
                    if row.exempt || excluded { Text("Excluded") }
                    else if row.score != nil && row.total == nil { Text("Maximum Missing") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !excluded && !row.exempt, let percent = row.points?.percent {
                GradeBar(fraction: percent / 100).frame(width: 78).help(rateText(percent))
            }
            if let score = row.score.map({ $0 + (row.total.map { " / " + $0 } ?? "") }) ?? row.level {
                Text(score).fontWeight(.semibold).monospacedDigit().frame(minWidth: 95, alignment: .trailing)
                    .foregroundStyle(excluded || row.exempt ? Color.secondary : .primary)
            } else {
                Text("Score Missing").font(.caption).foregroundStyle(.secondary)
            }
            if !row.exempt || !categories.isEmpty {
                Menu {
                    if !row.exempt {
                        Button(excluded ? LocalizedStringKey("Include Score") : "Exclude Score") {
                            update { if excluded { $0.omitted.remove(row.id) } else { $0.omitted.insert(row.id) } }
                        }
                    }
                    if !categories.isEmpty {
                        Menu("Category") {
                            ForEach(categories, id: \.self) { name in
                                Button(LocalizedStringKey(name)) { update { $0.groups[row.id] = name } }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("Score Options")
            } else { Color.clear.frame(width: 29, height: 1) }
        }
        .padding(.vertical, 6).gradeHover()
    }

    private func input(_ title: LocalizedStringKey, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, text: text).labelsHidden().textFieldStyle(.roundedBorder)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var groupedRecords: [String: [SchoolGrade]] {
        let cache = index
        if let grouped = cache.byCourse { return grouped }
        let grouped = Dictionary(grouping: allRecords, by: \.course)
        cache.byCourse = grouped
        return grouped
    }

    private func records(for course: String) -> [SchoolGrade] { groupedRecords[course] ?? [] }
    private func ruleKey(_ course: String) -> String { term + "\u{1f}" + course }
    private func rule(for course: String) -> GradingRule { preferences.rules[ruleKey(course)] ?? GradingRule() }

    private func countBinding(_ course: String) -> Binding<[String: String]> {
        let key = ruleKey(course)
        return Binding(get: { preferences.itemCounts?[key] ?? [:] }, set: { counts in
            update { pref in
                var all = pref.itemCounts ?? [:]
                all[key] = counts
                pref.itemCounts = all
            }
        })
    }

    private func grades(for course: String, applyCounts: Bool = true) -> CourseGrades {
        let cache = index
        if applyCounts, let result = cache.courseGrades[course] { return result }
        let pref = preferences
        let rule = rule(for: course)
        let useSchool = !rule.weighted && rule.pastPoints.isEmpty
        let published = useSchool ? schoolCourseByID[course] : nil
        let result: CourseGrades
        if let published, let data = CourseGrades(school: published, rule: rule) {
            result = applyCounts ? data.withCounts(pref.itemCounts?[ruleKey(course)] ?? [:]) : data
        } else {
            result = CourseGrades(records: records(for: course), rule: rule, groups: pref.groups,
                                  excluded: pref.omitted, canProject: published == nil)
        }
        if applyCounts { cache.courseGrades[course] = result }
        return result
    }

    private func groupsForRules(_ course: String) -> [String] {
        let rule = rule(for: course)
        let groups = preferences.groups
        return Set(records(for: course).map { groups[$0.id] ?? $0.group })
            .union(rule.weights.keys).union(rule.pastPoints.keys.filter { !$0.isEmpty }).sorted()
    }

    private func availableGroups(for course: String) -> [String] {
        rule(for: course).weighted ? groupsForRules(course) : [CourseGrades.totalGroup]
    }

    @ViewBuilder private var transcriptGPA: some View {
        if let reported = preferences.reported?[term], !reported.semester.isEmpty || !reported.cumulative.isEmpty {
            HStack {
                if !reported.semester.isEmpty { Text("Transcript Semester GPA \(reported.semester)") }
                if !reported.cumulative.isEmpty { Text("Transcript Cumulative GPA \(reported.cumulative)") }
                if !reported.basis.isEmpty { Text(LocalizedStringKey(reported.basis)).foregroundStyle(.secondary) }
            }.font(.callout)
            Text("Recorded from a transcript on this Mac").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var schoolGPA: some View {
        if let dynamic {
            if let gpa = dynamic.gpa {
                let text = gpaText(gpa)
                Text(dynamic.archived ? LocalizedStringKey("School Archived GPA \(text)") :
                        LocalizedStringKey("School Dynamic GPA \(text)"))
                    .font(.title2.weight(.semibold)).monospacedDigit()
            }
            if let checked = Beijing.parse(dynamic.checkedAt) {
                let time = Beijing.dateTime(checked)
                Text(dynamic.fromDump == true ? LocalizedStringKey("School grades captured \(time)") :
                        LocalizedStringKey("School grades fetched \(time)"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else if !offline, let gpa = book?.schoolGpa {
            LabeledContent("SchoolPal GPA", value: gpa)
        }
    }

    private var importPreview: some View {
        let destinationTerm = term
        var aliases: [String: Set<String>] = [:]
        for course in courses {
            aliases[course.id, default: []].insert(course.id)
            aliases[course.subject, default: []].insert(course.id)
        }
        let plan = GradeCSV.plan(importRows, school: schoolGrades, stored: store.importedGrades.terms[term] ?? [],
                                 aliases: aliases, start: offline ? nil : book?.startDay, end: offline ? nil : book?.endDay)
        return GradeImportPreview(plan: plan, offline: destinationTerm.isEmpty) {
            guard term == destinationTerm else {
                importIssue = "The active semester changed. Review the import again."
                previewOpen = false
                return
            }
            do { try store.saveGradeImport(plan.records, term: destinationTerm); previewOpen = false }
            catch { importIssue = error.localizedDescription; previewOpen = false }
        }
    }

    private func update(_ changes: (inout GradePreferences) -> Void) {
        var value = preferences
        changes(&value)
        if let encoded = try? JSONEncoder().encode(value) { saved = encoded }
    }
}

/// Keep keystrokes local to the transcript. Never recompute GPA from a filtered score list.
private struct GradeRecords<Row: View>: View {
    let groups: [String: [SchoolGrade]]
    let omitted: Set<String>
    let hasEarlier: Bool
    @ViewBuilder var row: (SchoolGrade) -> Row
    @State private var query = ""
    @State private var category: String?
    @Environment(\.deskTheme) private var theme
    @Environment(\.locale) private var locale
    private var zh: Bool { locale.identifier.hasPrefix("zh") }

    var body: some View {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let active = category.flatMap { groups[$0] == nil ? nil : $0 }
        let visible = groups.keys.sorted().compactMap { key -> (String, [SchoolGrade])? in
            guard active == nil || active == key else { return nil }
            let entries = (groups[key] ?? []).filter {
                needle.isEmpty || $0.title.localizedCaseInsensitiveContains(needle) || ($0.day ?? "").contains(needle)
            }
            return entries.isEmpty ? nil : (key, entries)
        }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Published Scores").gradeHeading()
                Spacer()
                if !groups.isEmpty {
                    Picker("Category", selection: Binding(get: { active }, set: { category = $0 })) {
                        Text(zh ? "全部类别" : "All categories").tag(nil as String?)
                        ForEach(groups.keys.sorted(), id: \.self) { name in
                            Text(LocalizedStringKey(name)).tag(Optional(name))
                        }
                    }.labelsHidden().frame(maxWidth: 190, alignment: .trailing)
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField(zh ? "搜索项目或日期" : "Find title or date", text: $query).textFieldStyle(.plain)
                        if !query.isEmpty {
                            Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                                .accessibilityLabel(zh ? "清空搜索" : "Clear search")
                        }
                    }
                    .padding(7).frame(width: 210)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            if hasEarlier { Text("Includes manually entered earlier points.").gradeCaption() }
            if groups.isEmpty {
                Text("No published scores for this course.").foregroundStyle(.secondary)
            } else if visible.isEmpty {
                Text(zh ? "没有匹配的成绩记录" : "No matching scores").foregroundStyle(.secondary)
                    .padding(.vertical, 20)
            }
            LazyVStack(spacing: 0) {
                ForEach(visible, id: \.0) { name, rows in
                    HStack {
                        Text(LocalizedStringKey(name)).fontWeight(.semibold).foregroundStyle(theme.primary)
                        Spacer()
                        if needle.isEmpty, let total = CourseGrades(records: rows, rule: GradingRule(), excluded: omitted).totals[CourseGrades.totalGroup] {
                            Text("\(plain(total.earned)) / \(plain(total.possible)) · \(rows.count) entries")
                        } else {
                            Text("\(rows.count) entries")
                        }
                    }.gradeCaption().monospacedDigit().padding(9)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 5))
                    ForEach(rows) { item in row(item).padding(.horizontal, 9) }
                }
            }
        }
    }
}

private struct SchoolCategoryRow: View {
    let item: SchoolGradeCategory
    @Environment(\.locale) private var locale

    var body: some View {
        let name = locale.identifier.hasPrefix("en") && !item.englishName.isEmpty ? item.englishName : item.name
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name)
                if let count = item.estimatedCount {
                    Text("About \(count) counted items").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(item.weight.map(percentText) ?? "—")
                    .frame(width: 62, alignment: .trailing).foregroundStyle(.secondary)
                HStack(spacing: 9) {
                    if let score = item.score {
                        GradeBar(fraction: score / 100)
                        Text(plain(score)).fontWeight(.semibold).frame(width: 55, alignment: .trailing)
                    } else {
                        Text(verbatim: "—").foregroundStyle(.secondary)
                    }
                }.frame(width: 184, alignment: .trailing)
                Text(item.level ?? "—").frame(width: 40, alignment: .trailing).foregroundStyle(.secondary)
            }.monospacedDigit().frame(minHeight: 22)
            ForEach(Array(item.children.enumerated()), id: \.offset) { _, child in
                SchoolCategoryRow(item: child).padding(.leading, 14)
            }
        }.padding(.vertical, 3)
    }
}

private struct GradeSection<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CourseRuleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: GradingRule
    @State private var groupNames: [String]
    @State private var extraName = ""
    @State private var earlierScores: [String: String]
    @State private var earlierMaximums: [String: String]
    let title: String
    let save: (GradingRule) -> Void

    init(initial: GradingRule, groups: [String], title: String, save: @escaping (GradingRule) -> Void) {
        _draft = State(initialValue: initial)
        _groupNames = State(initialValue: groups)
        _earlierScores = State(initialValue: initial.pastPoints.mapValues { plain($0.earned) })
        _earlierMaximums = State(initialValue: initial.pastPoints.mapValues { plain($0.possible) })
        self.title = title
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Course Rules").gradeCaption()
            Text(title).font(.title.weight(.semibold)).lineLimit(2)
            Form {
                TextField("Credits", text: $draft.credits)
                TextField("GPA Bonus", text: $draft.bonus)
                Toggle("Weight by category", isOn: $draft.weighted)
                if draft.weighted {
                    Toggle("Skip ungraded categories", isOn: Binding(
                        get: { draft.ignoreUngradedCategories == true },
                        set: { draft.ignoreUngradedCategories = $0 }
                    ))
                    .help("Calculate using the relative weights of categories with scores. A published zero still counts.")
                }
            }
            Divider()
            if draft.weighted {
                HStack {
                    TextField("New Category", text: $extraName)
                    Button("Add Category") {
                        let name = extraName.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !name.isEmpty && !groupNames.contains(name) { groupNames.append(name) }
                        extraName = ""
                    }.disabled(extraName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Text("Positive category weights must add up to 100%.").font(.caption).foregroundStyle(.secondary)
                if draft.ignoreUngradedCategories == true {
                    Text("Use this only when empty categories truly have no grades.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Earlier Points").gradeHeading()
            Text("Enter only points from grades absent from the list.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(draft.weighted ? groupNames : [CourseGrades.totalGroup], id: \.self) { group in
                        VStack(alignment: .leading, spacing: 3) {
                            if draft.weighted { Text(LocalizedStringKey(group)).fontWeight(.medium) }
                            HStack(spacing: 8) {
                                if draft.weighted {
                                    TextField("Weight %", text: dictionaryBinding($draft.weights, key: group))
                                }
                                TextField("Points Earned", text: dictionaryBinding($earlierScores, key: group))
                                TextField("Points Possible", text: dictionaryBinding($earlierMaximums, key: group))
                            }.textFieldStyle(.roundedBorder)
                        }
                    }
                }.padding(10)
            }.background(Color.primary.opacity(0.03))
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { commit() }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }.gradeSheet(width: 565, height: 525)
    }

    private var activeGroups: [String] { draft.weighted ? groupNames : [CourseGrades.totalGroup] }

    private var valid: Bool {
        (draft.credits.isEmpty || (GradePoints.number(draft.credits) ?? 0) > 0)
            && (draft.bonus.isEmpty || (GradePoints.number(draft.bonus) ?? 11) <= 10)
            && activeGroups.allSatisfy { group in
                let score = earlierScores[group] ?? ""
                let maximum = earlierMaximums[group] ?? ""
                return (score.isEmpty && maximum.isEmpty) || GradePoints(earned: score, possible: maximum) != nil
            }
    }

    private func commit() {
        var result = draft
        for group in activeGroups {
            result.pastPoints[group] = GradePoints(earned: earlierScores[group], possible: earlierMaximums[group])
        }
        save(result)
        dismiss()
    }

    private func dictionaryBinding(_ source: Binding<[String: String]>, key: String) -> Binding<String> {
        Binding(get: { source.wrappedValue[key] ?? "" }, set: { source.wrappedValue[key] = $0 })
    }
}

private struct GPAScaleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var initial: String
    let save: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("GPA Scale").font(.title.weight(.semibold))
            Text("Enter one minimum percentage and GPA pair per line, for example 90=4.0. Include a 0% row.")
                .foregroundStyle(.secondary)
            TextEditor(text: $initial).font(.system(.body, design: .monospaced))
                .padding(10).scrollContentBackground(.hidden).background(Color.primary.opacity(0.04))
            Button("Fill Example Scale") { initial = GPAScale.example }.buttonStyle(.borderless)
            Text("The example is for simulation. Use the school’s scale for your courses.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(initial); dismiss() }.keyboardShortcut(.defaultAction)
                    .disabled(!initial.isEmpty && GPAScale(initial) == nil)
            }
        }.gradeSheet(width: 475, height: 385)
    }
}

private func plain(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(0...8)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
}

private func percentText(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(0...4))) + "%"
}

private func gpaText(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(2))) }
