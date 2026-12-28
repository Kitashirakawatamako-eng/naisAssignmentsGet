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

    @State private var selectedCourse: String?
    @State private var category: String?
    @State private var target = "90"
    @State private var maximum = "100"
    @State private var expected = "95"
    @State private var count = "2"
    @State private var planning = true
    @State private var reverseOpen = false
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
        guard let imported = store.importedGrades.terms[term], !imported.isEmpty else { return schoolGrades }
        return GradeCSV.merged(school: schoolGrades, imported: imported)
    }
    private var preferences: GradePreferences {
        (try? JSONDecoder().decode(GradePreferences.self, from: saved)) ?? GradePreferences()
    }

    private var localCourseNames: [String: String] {
        var names = offline ? [:] : Dictionary(uniqueKeysWithValues: store.courses.map { ($0.id, $0.label) })
        for grade in (offline ? [] : book?.schoolScores ?? []) where names[grade.course] == nil { names[grade.course] = grade.subject }
        for grade in allRecords where names[grade.course] == nil { names[grade.course] = grade.subject }
        return names
    }

    private var schoolCourseByID: [String: SchoolDynamicCourse] {
        let visibility = CourseVisibility()
        let current = (dynamic?.courses ?? []).filter { visibility.allows($0.name, $0.englishName) }
        let local = localCourseNames
        let matches = current.map { schoolCourse in
            let aliases = schoolCourse.aliases
            let exact = local.keys.filter { aliases.contains($0) }
            return exact.isEmpty ? local.filter { aliases.contains($0.value) }.map(\.key) : exact
        }
        let counts = Dictionary(grouping: matches.flatMap { $0 }, by: { $0 })
        return Dictionary(uniqueKeysWithValues: zip(current, matches).map { course, candidates in
            if candidates.count == 1, let id = candidates.first, counts[id]?.count == 1 { return (id, course) }
            return ("school:" + course.id, course)
        })
    }

    private var courses: [(id: String, subject: String)] {
        var names = localCourseNames
        for (id, course) in schoolCourseByID where names[id] == nil {
            let name = locale.identifier.hasPrefix("en") && !course.englishName.isEmpty ? course.englishName : course.name
            names[id] = name.isEmpty ? course.className : name
        }
        return names.map { (id: $0.key, subject: $0.value) }
            .sorted { $0.subject.localizedStandardCompare($1.subject) == .orderedAscending }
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

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ThemeMascot(fallback: "chart.bar.xaxis")
                VStack(alignment: .leading, spacing: 3) {
                    Text("Grades").font(.system(size: 27, weight: .semibold))
                    Text("Semester grades and goals").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                DeskTabs(page: $store.page)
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
                Button { store.settingsOpen = true } label: { Label("Settings", systemImage: "gearshape") }
            }
            .controlSize(.large)
            .padding(.horizontal, 22).padding(.vertical, 16)
            .background(theme.header)
            Divider()
            HStack(spacing: 14) {
                if let dynamic, let gpa = dynamic.gpa {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(dynamic.archived ? "Archived GPA" : "Dynamic GPA")
                            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        if let checked = Beijing.parse(dynamic.checkedAt) {
                            Text(dynamic.fromDump == true ? "Captured \(Beijing.dateTime(checked))" : "Updated \(Beijing.dateTime(checked))")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Text(verbatim: gpaText(gpa))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit().foregroundStyle(theme.primary)
                    if let limit = GoalCourse.maximum(goalCourses) {
                        Text("Theoretical maximum \(gpaText(limit))").font(.callout).foregroundStyle(.secondary)
                            .help("Credit-weighted maximum for included courses")
                    }
                } else if !offline, let school = book?.schoolGpa {
                    Text("SchoolPal GPA").foregroundStyle(.secondary)
                    Text(verbatim: school).font(.title.bold()).foregroundStyle(theme.primary)
                }
                Spacer()
                Picker("Grades", selection: $planning) {
                    Text("GPA goal planner").tag(true)
                    Text("Course details").tag(false)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            .padding(.horizontal, 22).padding(.vertical, 10)
            .background(theme.primary.opacity(0.06))
            Divider()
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
            if planning && !courses.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        let entries = goalCourses
                        GPAPlanner(entries: entries, models: remainingCourses(entries),
                                   fullSnapshot: book?.fullTaskSnapshot == true, schoolScale: dynamic?.courses.isEmpty == false,
                                   exampleScale: dynamic?.courses.isEmpty != false && preferences.scale.isEmpty,
                                   goal: $goal, editCredits: { creditsOpen = true }, editScale: { scaleOpen = true },
                                   editTasks: { scenarioOpen = true }) { id, threshold in
                            selectedCourse = id
                            category = nil
                            reverseOpen = threshold != nil
                            target = plain(threshold ?? schoolCourseByID[id]?.percent ?? 90)
                            planning = false
                        }.id(goalKey)
                        transcriptGPA
                    }.padding(18).frame(maxWidth: 1160).frame(maxWidth: .infinity)
                }
            } else if let course = activeCourse {
                HStack(spacing: 0) {
                    sidebar.frame(width: 230)
                    Divider()
                    let data = grades(for: course)
                    let groups = data.averagesItems ? (data.weights ?? [:]).filter { $0.value > 0 }.keys.sorted() :
                        availableGroups(for: course)
                    let selected = category.flatMap { groups.contains($0) ? $0 : nil }
                        ?? groups.first { !data.needsItemCount(in: $0) } ?? groups.first ?? CourseGrades.totalGroup
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            courseSummary(course, data)
                            DisclosureGroup("Reverse-calculate a course goal", isExpanded: $reverseOpen) {
                                scenario(data, group: selected, groups: groups)
                            }
                            if data.rule.weighted, !data.scenarioCategories.isEmpty {
                                categoryForecast(course, data)
                            }
                            taskImpact(course)
                            let historyCourse = schoolCourseByID[course]?.id
                            GradeSection {
                                GradeTrend(observations: (book?.categoryHistory ?? []).filter { !offline && $0.courseId == historyCourse },
                                           records: records(for: course), preferences: preferences).id(ruleKey(course))
                            }
                            DisclosureGroup("Alternative 4.0 and 5.0 estimates") {
                                estimatePanel(course)
                            }
                            scores(course, data: data)
                        }
                        .padding(18)
                        .frame(maxWidth: 1020)
                        .frame(maxWidth: .infinity)
                    }
                    .sheet(isPresented: $ruleOpen) {
                        CourseRuleEditor(initial: rule(for: course), groups: groupsForRules(course),
                                         title: courses.first { $0.id == course }?.subject ?? course) { value in
                            update { $0.rules[ruleKey(course)] = value }
                        }
                        .environment(\.locale, locale)
                    }
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "chart.bar.xaxis").font(.system(size: 32)).foregroundStyle(theme.primary)
                    Text("No Grades Yet").font(.headline)
                    Text("Sync semester grades to get started.").foregroundStyle(.secondary)
                    Button("Import Grades CSV…") { importOpen = true }
                    schoolGPA
                    transcriptGPA
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(theme.background)
        .frame(minWidth: 960, minHeight: 570)
        .onChange(of: goalKey, initial: true) { _, key in
            let saved = UserDefaults.standard.data(forKey: key)
            goal = saved.flatMap { try? JSONDecoder().decode(GoalSettings.self, from: $0) } ?? GoalSettings()
            loadedGoalKey = key
        }
        .onChange(of: goal) { _, value in
            if loadedGoalKey == goalKey, let data = try? JSONEncoder().encode(value) {
                UserDefaults.standard.set(data, forKey: goalKey)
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
                    goal.manualMode = true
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
            DisclosureGroup("Forecast final category averages") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Leave blank to keep the category average. A first score activates the category weight.")
                        .font(.caption).foregroundStyle(.secondary)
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
                            TextField("Forecast %", text: Binding(
                                get: { inputs[name] ?? "" },
                                set: { value in
                                    var next = preferences.categoryForecasts?[key] ?? [:]
                                    next[name] = value.isEmpty ? nil : value
                                    save(next)
                                }
                            )).labelsHidden().frame(width: 90).accessibilityLabel(name)
                        }
                    }
                    Divider()
                    if let value = data.finalPercent(overrides: inputs) {
                        LabeledContent("Projected course grade", value: percentText(value))
                        if let after = entry?.replacingPercent(value), let points = after.points {
                            LabeledContent("Course GPA points", value: gpaText(points))
                            let changed = entries.map { $0.id == course ? after : $0 }
                            if let average = GoalCourse.total(changed)?.average {
                                LabeledContent("Projected semester GPA", value: gpaText(average))
                            }
                            Button("Apply to forecasts") {
                                goal.setForecast(after.forecastText(value), for: course)
                                goal.manualMode = true
                                planning = true
                            }.disabled(goal.lockedCourses.contains(course) || inputs.isEmpty)
                        }
                    } else {
                        Text("Check the category percentages and weights.").foregroundStyle(.orange)
                    }
                    Button("Reset") { save([:]) }.disabled(inputs.isEmpty)
                }.monospacedDigit().padding(.top, 8)
            }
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
        return List(selection: Binding(get: { selectedCourse }, set: { id in
            selectedCourse = id
            category = nil
            if let entry = goalCourses.first(where: { $0.id == id }) {
                target = plain(entry.nextTier?.minimum ?? entry.percent ?? 90)
            } else { target = "90" }
        })) {
            Section("Subjects") {
                ForEach(courses, id: \.id) { course in
                    HStack(spacing: 5) {
                        Text(course.subject).lineLimit(1)
                        Spacer(minLength: 4)
                        let display = published[course.id]?.percent.map(percentText) ?? published[course.id]?.level
                            ?? publishedScore(course.id) ?? "—"
                        Text(verbatim: display)
                            .monospacedDigit().foregroundStyle(.secondary)
                        if let points = published[course.id]?.points {
                            Text(verbatim: gpaText(points))
                                .font(.caption.weight(.semibold)).monospacedDigit()
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(theme.primary.opacity(0.14), in: Capsule())
                        }
                    }
                    .tag(course.id)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(theme.surface)
        .onAppear { if selectedCourse == nil { selectedCourse = activeCourse } }
    }

    private func courseSummary(_ course: String, _ data: CourseGrades) -> some View {
        let published = schoolCourseByID[course]
        let percentage = published?.percent
        let official = percentage.map(percentText) ?? published?.level ?? publishedScore(course) ?? data.percent().map(percentText)
        return GradeSection {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(courses.first { $0.id == course }?.subject ?? course).font(.title3.weight(.semibold))
                    Text(verbatim: official ?? "—")
                        .font(.system(size: 39, weight: .semibold, design: .rounded)).monospacedDigit()
                    if let published {
                        Text("School course grade").font(.caption).foregroundStyle(.secondary)
                        HStack {
                            if let level = published.level, !level.isEmpty { Text(level) }
                            if let points = published.points { Text("Course GPA Points \(gpaText(points))") }
                            if !data.averagesItems, let estimated = data.percent() { Text("Local estimate \(percentText(estimated))") }
                        }.font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(publishedScore(course) == nil ? "Local course estimate" : "SchoolPal course grade")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Course Rules…") { ruleOpen = true }
            }
            if let percentage { ProgressView(value: min(max(percentage, 0), 100), total: 100) }
            if let categories = published?.categories, !categories.isEmpty {
                DisclosureGroup("School Grade Categories") {
                    ForEach(Array(categories.enumerated()), id: \.offset) { _, item in SchoolCategoryRow(item: item) }
                }
            }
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

    private func scenario(_ data: CourseGrades, group: String, groups: [String]) -> some View {
        GradeSection {
            HStack {
                Label("Course Goal", systemImage: "scope").font(.headline)
                Spacer()
                Button("Maintain Current Grade") {
                    if let value = data.percent() { target = plain(value) }
                }.disabled(data.percent() == nil)
            }
            if data.rule.weighted {
                Picker("Category", selection: Binding(get: { group }, set: { category = $0 })) {
                    ForEach(groups, id: \.self) { name in Text(LocalizedStringKey(name)).tag(name) }
                }
            }
            if data.averagesItems {
                Text("Uses school category weights. Item counts are estimated where task grades match.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                input("Target %", text: $target)
                input("Max Points Each", text: $maximum)
                input("Expected Points", text: $expected)
                input("Number of Items", text: $count)
            }
            if let course = activeCourse, grades(for: course, applyCounts: false).needsItemCount(in: group) {
                HStack {
                    Text("Existing item count")
                    let counts = countBinding(course)
                    TextField("Existing item count", text: Binding(get: { counts.wrappedValue[group] ?? "" },
                              set: { counts.wrappedValue[group] = $0 })).labelsHidden().frame(width: 92)
                    Text("Assumption for this category").font(.caption).foregroundStyle(.secondary)
                }
            }
            if data.needsItemCount(in: group) {
                Text("The school provided the category grade. The number of counted items is unavailable.")
                    .foregroundStyle(.secondary)
                if let goal = GradePoints.number(target), let needed = data.neededCategoryPercent(target: goal, in: group) {
                    Text("To reach the course goal, the category needs \(roundedUp(needed) + "%").")
                    if needed > 100 { Text("Changing this category alone cannot reach the goal.").foregroundStyle(.orange) }
                }
            } else if let target = GradePoints.number(target), target <= 200,
               let maximum = GradePoints.number(maximum), maximum > 0,
               let needed = data.requiredScore(target: target, addedMaximum: maximum, in: group) {
                if needed <= maximum + 1e-8 {
                    Text("Next item needs at least \(roundedUp(needed)) / \(plain(maximum))")
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(theme.primary)
                    if let projected = data.percent(additional: GradePoints(earned: maximum, possible: maximum), to: group) {
                        Text("With full marks on the next item: \(percentText(projected))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if let best = data.percent(additional: GradePoints(earned: maximum, possible: maximum), to: group) {
                    Text("One item can reach at most \(percentText(best)).")
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(.orange)
                }
                if let expected = GradePoints.number(expected), expected <= maximum,
                   let count = Int(count), (1...200).contains(count),
                   let projection = data.percent(additional: GradePoints(earned: expected * Double(count),
                                                                         possible: maximum * Double(count)), to: group, count: count) {
                    Text("After \(count) items at \(plain(expected)) points each: \(percentText(projection))")
                    if let entry = goalCourses.first(where: { $0.id == activeCourse }),
                       let after = entry.replacingPercent(projection), let points = after.points {
                        LabeledContent("Course GPA points", value: gpaText(points))
                        if let average = GoalCourse.total(goalCourses.map { $0.id == entry.id ? after : $0 })?.average {
                            LabeledContent("Projected semester GPA", value: gpaText(average))
                        }
                    }
                    let capacity = maximum * Double(count)
                    if let total = data.requiredScore(target: target, addedMaximum: capacity, in: group, count: count) {
                        if total <= capacity + 1e-8 {
                            Text("To hit the goal in \(count) items, average at least \(roundedUp(total / Double(count))) points each.")
                        } else if let best = data.percent(additional: GradePoints(earned: capacity, possible: capacity), to: group, count: count) {
                            Text("With full marks on all \(count) items, the highest grade is \(percentText(best)).")
                                .foregroundStyle(.orange)
                        }
                    }
                    if let minimum = data.minimumCount(target: target, maximum: maximum, expected: expected, in: group) {
                        if minimum == 0 {
                            Text("The current grade already meets this target.")
                        } else {
                            Text("At that score, at least \(minimum) more items are needed.")
                        }
                    } else {
                        Text("This score per item cannot reach the target.").foregroundStyle(.orange)
                    }
                } else {
                    Text("Enter 1–200 items and an expected score within the maximum.").foregroundStyle(.secondary)
                }
            } else {
                Text("Enter a valid goal and complete the course rules to calculate a result.")
                    .foregroundStyle(.secondary)
            }
        }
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
                Label("Example scale comparison", systemImage: "sum").font(.headline)
                Spacer()
                Picker("Display scale", selection: Binding(get: { current.maximum }, set: { value in update { $0.weightedEstimate = value == 5 } })) {
                    Text("Unweighted 4.0").tag(4)
                    Text("Weighted 5.0").tag(5)
                }.pickerStyle(.segmented).fixedSize()
            }
            LabeledContent("Semester total", value: display(current.total.average))
            Text("\(current.total.courses) of \(current.eligible) courses included").font(.caption)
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
        let school = schoolCourseByID
        let aliases = Dictionary(grouping: dynamic.courses.flatMap { Array($0.aliases) }, by: { $0 })
        let counts = preferences.itemCounts ?? [:]
        return entries.map { entry in
            let course = school[entry.id]
            let names = (course?.aliases ?? []).filter { aliases[$0]?.count == 1 }.union([entry.id])
            return RemainingCourse(course: entry, school: course,
                items: (book.ungraded ?? []).filter { names.contains($0.course) },
                records: book.records.filter { names.contains($0.course) },
                counts: counts[ruleKey(entry.id)] ?? [:], settings: goal.remaining?[entry.id] ?? .init(),
                locked: goal.lockedCourses.contains(entry.id), archived: dynamic.archived)
        }
    }

    private var goalCourses: [GoalCourse] {
        let school = schoolCourseByID
        let pref = preferences
        let fallback = GPAScale(pref.scale.isEmpty ? GPAScale.example : pref.scale)
        let grouped = Dictionary(grouping: allRecords, by: \.course)
        return courses.compactMap { row in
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
    }

    private func scores(_ course: String, data: CourseGrades) -> some View {
        let categories = groupsForRules(course)
        let rows = records(for: course)
        let pref = preferences
        let byCategory = Dictionary(grouping: rows) { pref.groups[$0.id] ?? $0.group }
        return GradeSection {
            Label("Published Scores", systemImage: "list.bullet.rectangle").font(.headline)
            if !data.rule.pastPoints.isEmpty {
                Text("Includes manually entered earlier points.").font(.caption).foregroundStyle(.secondary)
            }
            if rows.isEmpty { Text("No published scores for this course.").foregroundStyle(.secondary) }
            ForEach(byCategory.keys.sorted(), id: \.self) { category in
                let entries = byCategory[category] ?? []
                let totals = CourseGrades(records: entries, rule: GradingRule(), excluded: pref.omitted)
                Divider()
                HStack {
                    Text(LocalizedStringKey(category)).font(.subheadline.weight(.semibold)).foregroundStyle(theme.primary)
                    Spacer()
                    if let points = totals.totals[CourseGrades.totalGroup] {
                        Text("\(plain(points.earned)) / \(plain(points.possible)) · \(entries.count) entries")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    } else {
                        Text("\(entries.count) entries").font(.caption).foregroundStyle(.secondary)
                    }
                }
                ForEach(entries) { row in
                    scoreRow(row, excluded: pref.omitted.contains(row.id), categories: data.rule.weighted ? categories : [])
                }
            }
        }
    }

    private func scoreRow(_ row: SchoolGrade, excluded: Bool, categories: [String]) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title).fontWeight(.medium).lineLimit(1)
                HStack(spacing: 5) {
                    if let day = row.day { Text(day) }
                    if row.exempt || excluded { Text("Excluded") }
                    else if row.score != nil && row.total == nil { Text("Maximum Missing") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let score = row.score.map({ $0 + (row.total.map { " / " + $0 } ?? "") }) ?? row.level {
                Text(score).fontWeight(.semibold).monospacedDigit()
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
            }
        }
        .padding(.vertical, 3)
    }

    private func input(_ title: LocalizedStringKey, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, text: text).labelsHidden().textFieldStyle(.roundedBorder)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func records(for course: String) -> [SchoolGrade] { allRecords.filter { $0.course == course } }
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
        let pref = preferences
        let rule = rule(for: course)
        let useSchool = !rule.weighted && rule.pastPoints.isEmpty
        let published = useSchool ? schoolCourseByID[course] : nil
        if let published, let data = CourseGrades(school: published, rule: rule) {
            return applyCounts ? data.withCounts(pref.itemCounts?[ruleKey(course)] ?? [:]) : data
        }
        return CourseGrades(records: records(for: course), rule: rule, groups: pref.groups, excluded: pref.omitted,
                            canProject: published == nil)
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

private struct SchoolCategoryRow: View {
    let item: SchoolGradeCategory
    @Environment(\.locale) private var locale

    var body: some View {
        let grade = [item.score.map(plain), item.level].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " / ")
        let name = locale.identifier.hasPrefix("en") && !item.englishName.isEmpty ? item.englishName : item.name
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name)
                if let count = item.estimatedCount {
                    Text("About \(count) counted items").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(item.weight.map(percentText) ?? "—")
                    .frame(minWidth: 58, alignment: .trailing)
                Text(grade.isEmpty ? "—" : grade)
                    .frame(minWidth: 95, alignment: .trailing)
            }.monospacedDigit()
            ForEach(Array(item.children.enumerated()), id: \.offset) { _, child in
                SchoolCategoryRow(item: child).padding(.leading, 14)
            }
        }.padding(.vertical, 3)
    }
}

private struct GradeSection<Content: View>: View {
    @Environment(\.deskTheme) private var theme
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(15)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 12))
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
            Text(title).font(.title2.weight(.semibold))
            Text("Course Rules").font(.headline)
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
            Text("Earlier Points").font(.headline)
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
                }.padding(.vertical, 1)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { commit() }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }.padding(20).frame(width: 490, height: 425)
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
            Text("GPA Scale").font(.title2.weight(.semibold))
            Text("Enter one minimum percentage and GPA pair per line, for example 90=4.0. Include a 0% row.")
                .foregroundStyle(.secondary)
            TextEditor(text: $initial).font(.system(.body, design: .monospaced))
                .padding(6).border(.quaternary)
            Button("Fill Example Scale") { initial = GPAScale.example }.buttonStyle(.link)
            Text("The example is for simulation. Use the school’s scale for your courses.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(initial); dismiss() }.keyboardShortcut(.defaultAction)
                    .disabled(!initial.isEmpty && GPAScale(initial) == nil)
            }
        }.padding(20).frame(width: 410, height: 322)
    }
}

private func plain(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(0...8)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
}

private func percentText(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(0...4))) + "%"
}

private func gpaText(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(2))) }

private func roundedUp(_ value: Double) -> String { plain(ceil(value * 100 - 1e-8) / 100) }
