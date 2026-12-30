import SwiftUI

struct GradeImportPreview: View {
    @Environment(\.dismiss) private var dismiss
    let plan: GradeCSV.Plan
    let offline: Bool
    let commit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review Grade Import").font(.title.weight(.semibold))
            Text(offline ? "Offline Grade Import" : "Import Into Current Semester")
                .font(.callout).foregroundStyle(.secondary)
            let updates = plan.preview.filter { $0.disposition.imports }.count
            Text("\(updates) of \(plan.preview.count) records will be imported").gradeHeading()
            List(plan.preview) { row in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.grade.title).lineLimit(1)
                        Text([row.grade.subject, row.grade.category, row.grade.day ?? ""]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if let score = row.grade.score {
                        Text(score + (row.grade.total.map { " / " + $0 } ?? "")).monospacedDigit()
                    } else if let level = row.grade.level {
                        Text(level)
                    }
                    Text(LocalizedStringKey(row.disposition.rawValue))
                        .foregroundStyle(row.disposition == .conflict ? Color.orange : Color.secondary)
                        .font(.caption)
                }
            }
            .scrollContentBackground(.hidden).listStyle(.plain).environment(\.defaultMinListRowHeight, 39)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import Grades") { commit() }.keyboardShortcut(.defaultAction).disabled(updates == 0)
            }
        }
        .gradeSheet(width: 660, height: 490)
    }
}

struct GradeCreditEditor: View {
    struct Row: Identifiable {
        let id, subject: String
        var rule: GradingRule
    }

    @Environment(\.dismiss) private var dismiss
    @State var courses: [Row]
    let save: ([Row]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Course Credits").font(.title.weight(.semibold))
            Text("Blank credits count as 1. School scales already include their GPA bonuses.")
                .foregroundStyle(.secondary)
            HStack {
                Text("Subjects").frame(maxWidth: .infinity, alignment: .leading)
                Text("Credits").frame(width: 95)
                Text("GPA Bonus").frame(width: 95)
                Text("Exclude from GPA").frame(width: 102)
            }.gradeCaption().padding(10).background(Color.primary.opacity(0.035))
            List {
                ForEach($courses) { $course in
                    HStack(spacing: 10) {
                        Text(course.subject).fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
                        TextField("Credits", text: $course.rule.credits, prompt: Text(verbatim: "1")).frame(width: 95).multilineTextAlignment(.center)
                        TextField("GPA Bonus", text: $course.rule.bonus, prompt: Text(verbatim: "—")).frame(width: 95).multilineTextAlignment(.center)
                        Toggle("Exclude from GPA", isOn: Binding(
                            get: { course.rule.excludedFromGPA == true },
                            set: { course.rule.excludedFromGPA = $0 }
                        )).labelsHidden().frame(width: 102)
                    }.textFieldStyle(.roundedBorder)
                }
            }
            .scrollContentBackground(.hidden).listStyle(.plain).environment(\.defaultMinListRowHeight, 39)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(courses); dismiss() }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .gradeSheet(width: 670, height: 500)
    }

    private var valid: Bool {
        courses.allSatisfy {
            ($0.rule.credits.isEmpty || (GradePoints.number($0.rule.credits) ?? 0) > 0) &&
            ($0.rule.bonus.isEmpty || (GradePoints.number($0.rule.bonus) ?? 11) <= 10)
        }
    }
}

struct TranscriptGPAEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var initial: ReportedGPA
    let save: (ReportedGPA) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Record Transcript GPA…").font(.title.weight(.semibold))
            Text("Enter the GPA printed on your school transcript. Leave unavailable values empty.")
                .foregroundStyle(.secondary)
            Divider()
            Form {
                TextField("Transcript Semester GPA", text: $initial.semester)
                TextField("Transcript Cumulative GPA", text: $initial.cumulative)
                Picker("GPA Type", selection: $initial.basis) {
                    Text("Not specified").tag("")
                    Text("Weighted GPA").tag("Weighted GPA")
                    Text("Unweighted GPA").tag("Unweighted GPA")
                }
            }.padding(.vertical, 6)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(initial); dismiss() }.keyboardShortcut(.defaultAction)
                    .disabled(![initial.semester, initial.cumulative].allSatisfy {
                        $0.isEmpty || (GradePoints.number($0) ?? 21) <= 20
                    })
            }
        }.gradeSheet(width: 490)
    }
}

struct CourseTaskImpactEditor: View {
    @Environment(\.deskTheme) private var theme
    @Environment(\.locale) private var locale
    private var zh: Bool { locale.identifier.hasPrefix("zh") }
    let courseID: String
    let school: SchoolDynamicCourse?
    let grades: CourseGrades?
    @Binding var items: [PlannedGrade]
    @Binding var counts: [String: String]
    let entry: GoalCourse?

    private var categories: [String] { grades?.scenarioCategories ?? [] }
    private var missingCounts: [String] {
        Set(items.map(\.category)).sorted().filter { grades?.needsItemCount(in: $0) == true }
    }

    private func append(_ name: String) {
        guard items.count < 200 else { return }
        items.append(PlannedGrade(course: courseID, category: name, expected: ""))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Task impact on this course").gradeHeading()
                Spacer()
                if !items.isEmpty, !categories.isEmpty {
                    Button("Add task to forecast") {
                        if let last = items.last?.category, categories.contains(last) { append(last) }
                        else if let first = categories.first { append(first) }
                    }.buttonStyle(GradeActionStyle()).disabled(items.count >= 200)
                }
            }
            if let grades, !categories.isEmpty {
                if items.isEmpty {
                    categoryChoices(grades)
                } else {
                    HStack {
                        Text("School category").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Expected Score").frame(width: 110)
                        Text("Max Points Each").frame(width: 110)
                        Color.clear.frame(width: 25, height: 1)
                    }.gradeCaption()
                    ForEach($items) { $item in
                        HStack {
                            Picker("School category", selection: $item.category) {
                                if !categories.contains(item.category) {
                                    Text("Choose category").tag(item.category)
                                }
                                ForEach(categories, id: \.self) { Text(LocalizedStringKey($0.isEmpty ? "Total points" : $0)).tag($0) }
                            }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
                            field("Expected Score", text: $item.expected)
                            field("Max Points Each", text: $item.maximum)
                            Button {
                                let id = item.id
                                items.removeAll { $0.id == id }
                            } label: {
                                Image(systemName: "minus.circle")
                            }.frame(width: 25).buttonStyle(.borderless).accessibilityLabel("Remove Item")
                        }
                    }
                    results(grades)
                }
            } else {
                Text("Course forecasting requires grades and category weights that reproduce the school total.")
                    .foregroundStyle(.secondary)
            }
        }.textFieldStyle(.roundedBorder)
    }

    private func categoryChoices(_ grades: CourseGrades) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(zh ? "选择任务所属的类别，再填写得分和满分。可同时试算多项任务。" :
                 "Choose a category to enter a score and maximum. You can try several tasks together.")
                .foregroundStyle(.secondary).padding(.bottom, 16)
            HStack(spacing: 18) {
                Text("School category").frame(maxWidth: .infinity, alignment: .leading)
                Text(zh ? "权重" : "Weight").frame(width: 64, alignment: .trailing)
                Text(zh ? "当前均分" : "Average").frame(width: 92, alignment: .trailing)
                Color.clear.frame(width: 128, height: 1)
            }.gradeCaption().padding(10).background(Color.primary.opacity(0.035))
            ForEach(categories, id: \.self) { name in
                Button { append(name) } label: {
                    HStack(spacing: 18) {
                        Text(LocalizedStringKey(name.isEmpty ? "Total points" : name)).fontWeight(.medium)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text((grades.weights?[name]).map { rateText($0 * 100) } ?? "—")
                            .frame(width: 64, alignment: .trailing).foregroundStyle(.secondary)
                        Text(grades.categoryPercent(name).map(rateText) ?? "—").frame(width: 92, alignment: .trailing)
                        Label(zh ? "添加试算任务" : "Add task", systemImage: "plus")
                            .frame(width: 128, alignment: .trailing).foregroundStyle(theme.primary)
                    }
                    .monospacedDigit().padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).gradeHover()
                Divider()
            }
        }
    }

    @ViewBuilder private func results(_ grades: CourseGrades) -> some View {
        if !missingCounts.isEmpty {
            Text("SchoolPal provides these category grades without item counts. Enter known counts or use assumptions for this forecast.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(missingCounts, id: \.self) { category in
                HStack {
                    Text(verbatim: category)
                    Spacer()
                    TextField("Existing item count", text: Binding(
                        get: { counts[category, default: ""] },
                        set: { counts[category] = $0 }
                    )).frame(maxWidth: 135)
                }
            }
        }
        let parsedCounts = counts.compactMapValues { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if let result = grades.impact(of: items, assumedCounts: parsedCounts) {
            Divider()
            ForEach(result.categories) { row in
                HStack(spacing: 16) {
                    if row.id.isEmpty { Text("Total points") }
                    else { Text("\(row.id) · weight \(percent(row.weight))") }
                    Spacer()
                    GradeBar(fraction: row.after / 100, previous: row.before.map { $0 / 100 }).frame(width: 110)
                    Text(change(from: row.before, to: row.after)).monospacedDigit().frame(width: 180, alignment: .trailing)
                }
            }
            Divider()
            let total = result.coursePercent
            HStack {
                Text("Course grade")
                Spacer()
                Text(change(from: school?.percent ?? grades.percent(), to: total))
            }
                .font(.title3.weight(.medium)).monospacedDigit()
            if let points = entry?.replacingPercent(total)?.points {
                HStack {
                    Text("Course GPA points")
                    Spacer()
                    Text(verbatim: "\(entry?.points.map(gpa) ?? "—") → \(gpa(points))")
                }
                    .font(.title2.weight(.semibold)).monospacedDigit().foregroundStyle(theme.primary)
            } else {
                Text("The school GPA scale is unavailable for this course.").font(.caption).foregroundStyle(.secondary)
            }
            Text(grades.averagesItems ? "Each task contributes its own percentage. Categories use SchoolPal weights. Existing item counts may be estimated." : "Uses total points and configured course rules.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("Enter a score from zero to the maximum for each task and fill in any required item counts.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func field(_ title: LocalizedStringKey, text: Binding<String>) -> some View {
        TextField(title, text: text).labelsHidden().monospacedDigit()
            .multilineTextAlignment(.center).frame(width: 110)
    }

    private func change(from before: Double?, to after: Double) -> String {
        "\(before.map(percent) ?? "—") → \(percent(after))"
    }

    private func percent(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...4))) + "%" }
    private func gpa(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(2))) }
}

struct GradeScenarioEditor: View {
    @Environment(\.deskTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let courses: [TaskProjection.Course]
    @Environment(\.locale) private var locale
    private var zh: Bool { locale.identifier.hasPrefix("zh") }
    @State var initial: [PlannedGrade]
    @State var counts: [String: [String: String]]
    let term: String
    let goal: GoalSettings
    let save: ([PlannedGrade], [String: [String: String]], [String: String]?) -> Void

    private func key(_ course: String) -> String { term + "\u{1f}" + course }
    private var editable: [TaskProjection.Course] {
        courses.filter { !goal.lockedCourses.contains($0.id) && !$0.categories.isEmpty }
    }

    private var simulation: TaskProjection? {
        guard let prior = goal.prior, !initial.contains(where: { goal.lockedCourses.contains($0.course) }) else { return nil }
        let configured = courses.map { course in
            TaskProjection.Course(goal: course.goal, grades: course.grades.withCounts(counts[key(course.id)] ?? [:]))
        }
        return TaskProjection(courses: configured, items: initial, prior: prior)
    }

    var body: some View {
        let scenario = simulation
        VStack(alignment: .leading, spacing: 12) {
            Text("Multi-Course Scenario").font(.title.weight(.semibold))
            Text("Start from current grades. Applying replaces the forecast column with these task results.")
                .font(.callout).foregroundStyle(.secondary)
            if initial.isEmpty {
                courseChoices
            } else {
                itemEditor
            }
            if let scenario, let predicted = scenario.average(), let best = scenario.average(fraction: 1) {
                let baseline = GoalCourse.total(courses.map(\.goal), prior: scenario.prior)?.average
                HStack {
                    Text(goal.cumulative ? "Cumulative" : "Semester").foregroundStyle(.secondary)
                    Spacer()
                    metric("Current GPA", baseline)
                    metric("All zero", scenario.average(fraction: 0))
                    metric("Forecast GPA", predicted).foregroundStyle(theme.primary)
                    metric("All full marks", best)
                }
                if let target = goal.targetValue {
                    if let share = scenario.minimumShare(target: target) {
                        Text("To reach \(number(target)), score at least \(number(share) + "%") of each planned maximum.")
                    } else if best + 1e-10 < target {
                        Text("The planned items cannot reach the GPA target, even with full marks.").foregroundStyle(.orange)
                    }
                }
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(scenario.projected() ?? []) { course in
                            if scenario.items[course.id] != nil, let percent = course.percent, let points = course.points {
                                HStack {
                                    Text(verbatim: course.name)
                                    Spacer()
                                    Text(verbatim: "\(number(percent))%   ·   GPA \(number(points))")
                                }
                            }
                        }
                    }
                }.frame(height: 64)
            } else if editable.isEmpty {
                Text("No unlocked course has usable grades, category weights and a scale.").foregroundStyle(.orange)
            } else if !initial.isEmpty {
                Text("Check the course, category, scores, credits and required item counts.").foregroundStyle(.orange)
            }
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save Scenario") { save(initial, counts, nil); dismiss() }
                    .disabled(!initial.isEmpty && scenario == nil)
                Button("Apply to forecasts") {
                    guard let scenario, let forecast = scenario.projected() else { return }
                    var values: [String: String] = [:]
                    for course in forecast where scenario.items[course.id] != nil {
                        if let percent = course.percent { values[course.id] = course.forecastText(percent) }
                    }
                    save(initial, counts, values)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(scenario?.average() == nil)
            }
        }.monospacedDigit().gradeSheet(width: 800, height: 555)
    }

    private var courseChoices: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(zh ? "选一门课添加试算项目" : "Select a course to add a task").gradeHeading()
                Spacer()
                Text(zh ? "当前总评" : "Grade").frame(width: 90, alignment: .trailing)
                Text(zh ? "绩点" : "Points").frame(width: 90, alignment: .trailing)
                Color.clear.frame(width: 50, height: 1)
            }.padding(.horizontal, 10)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(editable) { course in
                        Divider()
                        Button {
                            initial.append(PlannedGrade(course: course.id, category: preferredCategory(for: course.id)))
                        } label: {
                            HStack {
                                Text(course.goal.name).fontWeight(.medium).lineLimit(2)
                                Spacer()
                                Text(course.goal.percent.map(rateText) ?? "—").frame(width: 90, alignment: .trailing)
                                Text(course.goal.points.map(planGPA) ?? "—").frame(width: 90, alignment: .trailing)
                                Image(systemName: "plus").foregroundStyle(theme.primary).frame(width: 50)
                            }.padding(.horizontal, 10).frame(minHeight: 39).contentShape(Rectangle())
                        }.buttonStyle(.plain).gradeHover().help("Add Remaining Item")
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var itemEditor: some View {
        HStack {
            Text("Subjects").frame(width: 204, alignment: .leading)
            Text("Category").frame(maxWidth: .infinity, alignment: .leading)
            Text("Expected Score").frame(width: 90)
            Text("Max Points Each").frame(width: 95)
            Spacer().frame(width: 24)
        }.gradeCaption().padding(10).background(Color.primary.opacity(0.035))
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach($initial) { $item in
                    let selected = editable.first { $0.id == item.course }
                    HStack(spacing: 8) {
                        Picker("Subjects", selection: $item.course) {
                            if selected == nil { Text("Choose an unlocked course").tag(item.course) }
                            ForEach(editable) { Text(verbatim: $0.goal.name).tag($0.id) }
                        }.labelsHidden().frame(width: 204, alignment: .leading)
                        .onChange(of: item.course) { _, new in
                            item.category = preferredCategory(for: new)
                        }
                        Picker("Category", selection: $item.category) {
                            if selected?.categories.contains(item.category) != true {
                                Text("Choose category").tag(item.category)
                            }
                            ForEach(selected?.categories ?? [], id: \.self) { name in
                                Text(LocalizedStringKey(name.isEmpty ? "Total points" : name)).tag(name)
                            }
                        }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
                        TextField("Expected Score", text: $item.expected).frame(width: 90)
                        TextField("Max Points Each", text: $item.maximum).frame(width: 95)
                        Button(role: .destructive) {
                            let id = item.id
                            initial.removeAll { $0.id == id }
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).accessibilityLabel("Remove Item")
                    }.textFieldStyle(.roundedBorder)
                }
                ForEach(editable) { course in
                    let used = Set(initial.filter { $0.course == course.id }.map(\.category))
                    ForEach(used.sorted().filter { course.grades.needsItemCount(in: $0) }, id: \.self) { name in
                        HStack {
                            Text(verbatim: course.goal.name + " · " + name)
                            Spacer()
                            Text("Existing item count")
                            TextField("Existing item count", text: Binding(
                                get: { counts[key(course.id)]?[name] ?? "" },
                                set: { counts[key(course.id), default: [:]][name] = $0 }
                            )).labelsHidden().frame(width: 86)
                        }.font(.callout)
                    }
                }
            }.padding(10)
        }.frame(maxWidth: .infinity, minHeight: 105).background(Color.primary.opacity(0.02))
        HStack {
            Button("Add Remaining Item") {
                if let first = editable.first {
                    let id = initial.last?.course ?? first.id
                    let chosen = editable.contains { $0.id == id } ? id : first.id
                    initial.append(PlannedGrade(course: chosen, category: preferredCategory(for: chosen)))
                }
            }.buttonStyle(GradeActionStyle()).disabled(editable.isEmpty || initial.count >= 200)
            Button("Duplicate last item") {
                if var item = initial.last {
                    item.id = UUID()
                    initial.append(item)
                }
            }.disabled(initial.isEmpty || initial.count >= 200)
        }
    }

    private func preferredCategory(for id: String) -> String {
        guard let course = editable.first(where: { $0.id == id }) else { return "" }
        return course.categories.first { !course.grades.needsItemCount(in: $0) } ?? course.categories.first ?? ""
    }

    private func metric(_ name: LocalizedStringKey, _ value: Double?) -> some View {
        VStack(alignment: .leading) {
            Text(name).gradeCaption()
            GradeNumber(text: value.map(number) ?? "—", size: 21)
        }.frame(minWidth: 115, alignment: .leading)
    }

    private func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2...4)).grouping(.never))
    }
}
