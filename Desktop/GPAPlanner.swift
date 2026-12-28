import SwiftUI

struct GoalSettings: Codable, Equatable {
    var lockedCourses: Set<String> = []
    var cumulative = false
    var pastAverage = ""
    var pastCredits = ""
    var target = "4.00"
    var remaining: [String: RemainingSettings]?
    var manualMode: Bool?
    var protectTiers: Bool?
    var forecasts: [String: String]?
    var fewestCourses: Bool?

    var planning: PlanOptions? = .init()
    var plans: [SavedPlan]?
    var options: PlanOptions {
        get { planning ?? PlanOptions(goal: .custom) }
        set { planning = newValue }
    }

    mutating func setSettings(_ value: RemainingSettings, for id: String) {
        var settings = remaining ?? [:]
        settings[id] = value
        remaining = settings
    }

    mutating func fill(_ models: [RemainingCourse], tasks: Double?, exams: Double?, reset: Bool = false) {
        for model in models {
            var settings = model.settings
            for input in model.inputs where !input.pinned {
                let rate = input.exam ? exams : tasks
                guard reset || rate != nil else { continue }
                let score = rate.map { min(input.item.maximum, ($0 * input.item.maximum).rounded() / 100) }
                settings.setScore(score.map { String($0) } ?? "", id: input.id, pin: false)
            }
            setSettings(settings, for: model.id)
        }
    }

    var prior: GPACreditTotal? {
        var prior = GPACreditTotal()
        if cumulative {
            guard let average = GradePoints.number(pastAverage), average <= 10,
                  let credits = GradePoints.number(pastCredits), credits > 0 else { return nil }
            prior.add(points: average, credits: credits)
        }
        return prior
    }

    var targetValue: Double? {
        guard let value = GradePoints.number(target), value <= 10 else { return nil }
        return value
    }

    func forecast(_ course: GoalCourse) -> GoalCourse? {
        guard !lockedCourses.contains(course.id), let text = forecasts?[course.id],
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return course }
        guard let value = GradePoints.number(text) else { return nil }
        return course.replacingPercent(value)
    }

    mutating func setForecast(_ text: String, for id: String) {
        var values = forecasts ?? [:]
        values[id] = text.isEmpty ? nil : text
        forecasts = values
    }
}

struct GPAPlanner: View {
    @Environment(\.deskTheme) private var theme
    let entries: [GoalCourse]
    let models: [RemainingCourse]
    let fullSnapshot: Bool
    let schoolScale: Bool
    let exampleScale: Bool
    @Binding var goal: GoalSettings
    let editCredits, editScale, editTasks: () -> Void
    let openCourse: (String, Double?) -> Void
    @Environment(\.locale) private var locale

    private func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2...4)).grouping(.never))
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...4)).grouping(.never)) + "%"
    }

    private func decimal(_ value: Double) -> String {
        String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private var projected: [GoalCourse] { entries.compactMap(goal.forecast) }
    private var current: Double? {
        guard let prior = goal.prior else { return nil }
        return GoalCourse.total(entries, prior: prior)?.average
    }

    enum Mode { case items, quick, target }
    @State private var mode = Mode.items
    @State private var trial = GradeTrial()
    @State private var undo: GoalSettings?
    private var zh: Bool { locale.identifier.hasPrefix("zh") }

    private var guided: Bool { schoolScale && goal.manualMode != true }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                if guided {
                    Picker("Calculation", selection: $mode) {
                        Text(zh ? "逐项试算" : "By item").tag(Mode.items)
                        Text(zh ? "快速试算" : "Quick forecast").tag(Mode.quick)
                        Text(zh ? "目标反推" : "GPA target").tag(Mode.target)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize().controlSize(.large)
                    Picker("Period", selection: Binding(get: { goal.options.includeFinals }, set: { value in
                        goal.options.includeFinals = value
                        if !value { goal.options.scope = .all }
                    })) {
                        Text(locale.identifier.hasPrefix("zh") ? "只算平时" : "Coursework").tag(false)
                        Text(locale.identifier.hasPrefix("zh") ? "含期末" : "With finals").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                } else if schoolScale {
                    Button("Back to tasks and finals") { goal.manualMode = false }
                }
                if !guided {
                    Text("Target GPA").foregroundStyle(.secondary)
                    TextField("Target GPA", text: $goal.target).labelsHidden().frame(width: 72)
                        .monospacedDigit().textFieldStyle(.roundedBorder)
                }
                Spacer()
                Picker("GPA period", selection: $goal.cumulative) {
                    Text("Semester").tag(false)
                    Text("Cumulative").tag(true)
                }.labelsHidden().fixedSize()
                Menu {
                    Button("Course Credits…", action: editCredits)
                    if !schoolScale { Button("GPA Scale…", action: editScale) }
                    if guided { Button("Course forecasts") { goal.manualMode = true } }
                    Button("Multi-Course Scenario…", action: editTasks)
                        .disabled(entries.isEmpty || goal.prior == nil)
                    if guided {
                        Divider()
                        Toggle("Protect current tiers", isOn: Binding(get: { goal.protectTiers == true },
                                                                      set: { goal.protectTiers = $0 }))
                        Button("Reset assumptions") {
                            undo = goal
                            goal.remaining = nil
                            goal.protectTiers = nil
                            mode = .items
                        }.disabled(goal.remaining?.isEmpty != false && goal.protectTiers != true)
                    }
                } label: { Label("More options", systemImage: "slider.horizontal.3") }.fixedSize()
            }
            if goal.cumulative {
                HStack {
                    Text("Previous cumulative GPA")
                    TextField("Previous cumulative GPA", text: $goal.pastAverage).labelsHidden().frame(width: 84)
                    Text("Previous credits")
                    TextField("Previous credits", text: $goal.pastCredits).labelsHidden().frame(width: 84)
                }.textFieldStyle(.roundedBorder)
            }
            if guided {
                if mode == .items {
                    RemainingTable(models: models, fullSnapshot: fullSnapshot, goal: $goal,
                                   reverse: { openCourse($0, nil) }, undo: $undo)
                } else {
                    QuickPlanTable(models: models, fullSnapshot: fullSnapshot, goal: $goal,
                                   mode: $mode, trial: $trial, undo: $undo)
                }
            } else {
                manual
            }
        }
        .padding(18).background(theme.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private var manual: some View {
        let preview = projected
        let missing = preview.filter { $0.credits == nil || $0.points == nil }
        let invalid = entries.filter { goal.forecast($0) == nil }
        let estimate = goal.prior.flatMap { GoalCourse.total(preview, prior: $0) }
        let plan = goal.prior.flatMap { prior in
            goal.targetValue.flatMap { target in
                SemesterGoal(courses: preview, target: target, locked: goal.lockedCourses,
                             prior: prior, fewestCourses: goal.fewestCourses == true)
            }
        }
        return VStack(alignment: .leading, spacing: 14) {
            let complete = missing.isEmpty && invalid.isEmpty && !entries.isEmpty
            HStack(spacing: 20) {
                metric("Current GPA", current)
                metric("Forecast GPA", complete ? estimate?.average : nil, color: theme.primary)
                metric("Gap to goal", complete ? plan.map { max(0, (goal.targetValue ?? 0) - $0.current) } : nil)
                metric("Weighted limit", goal.prior.flatMap { GoalCourse.maximum(entries, prior: $0) })
            }
            if entries.isEmpty {
                Text("No included GPA courses.").foregroundStyle(.secondary)
            } else if !missing.isEmpty {
                Text("Missing grades or invalid credits: \(missing.map(\.name).joined(separator: ", "))").foregroundStyle(.orange)
            } else if !invalid.isEmpty {
                Text("Check forecast percentages: \(invalid.map(\.name).joined(separator: ", "))").foregroundStyle(.orange)
            } else if goal.prior == nil {
                Text("Enter the previous GPA and positive completed credits on the same scale.").foregroundStyle(.orange)
            } else if let plan, let target = goal.targetValue {
                recommendation(plan, target: target)
            } else {
                Text("Enter a valid target GPA.").foregroundStyle(.orange)
            }
            Divider()
            HStack {
                Text("Course forecasts").font(.headline)
                Text("Leave blank to use the current grade.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Clear forecasts") { goal.forecasts = nil }
                    .disabled(goal.forecasts?.isEmpty != false)
            }
            table
            if schoolScale {
                Text("Tier thresholds use the school’s one-decimal rounding. A score near a boundary may stay in the lower tier.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                let count = entries.filter(\.assumedCredit).count
                Text("\(entries.count) courses · \(count) with assumed 1 credit").font(.caption)
                if let total = GoalCourse.total(entries) {
                    Text("Total credits \(number(total.credits))").font(.caption)
                }
                Spacer()
                if exampleScale { Text("This calculation uses the example GPA scale.").font(.caption) }
                else if schoolScale { Text("School course scales").font(.caption) }
            }.foregroundStyle(.secondary)
            Text("The weighted limit uses each course’s maximum points and credits, regardless of locks or remaining work.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func metric(_ title: LocalizedStringKey, _ value: Double?, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(verbatim: value.map(number) ?? "—")
                .font(.system(size: 29, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(color)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func recommendation(_ plan: SemesterGoal, target: Double) -> some View {
        if plan.current + 1e-10 >= target {
            Label("Forecast meets the target", systemImage: "checkmark.circle.fill").foregroundStyle(theme.primary)
        } else if plan.ceiling + 1e-10 < target {
            Label("The available grade tiers cannot reach this goal.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        } else {
            HStack {
                Label("Planned GPA \(number(plan.projection))", systemImage: "scope").font(.headline).foregroundStyle(theme.primary)
                Spacer()
                Picker("Strategy", selection: Binding(get: { goal.fewestCourses == true }, set: { goal.fewestCourses = $0 })) {
                    Text("Smallest max increase").tag(false)
                    Text("Fewest courses").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Button("Apply plan") {
                    for change in plan.changes { goal.setForecast(String(change.threshold), for: change.id) }
                }
            }
            ForEach(plan.changes) { change in
                HStack {
                    Button(change.course.name) { openCourse(change.id, change.threshold) }.buttonStyle(.link)
                    Spacer()
                    Text(verbatim: "\(percent(change.currentPercent)) → \(percent(change.threshold))   (+\(percent(change.rise)))")
                    Text(verbatim: "GPA  \(number(change.points))").frame(width: 108, alignment: .trailing)
                }.monospacedDigit()
            }
        }
    }

    private var table: some View {
        Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 7) {
            GridRow {
                Text("Subjects").frame(maxWidth: .infinity, alignment: .leading)
                Text("Credits")
                Text("Course grade")
                Text("Hold tier")
                Text("Next tier / points")
                Text("Forecast %")
                Text("Points change")
                Text("Lock")
            }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
            ForEach(entries) { course in
                Divider().gridCellUnsizedAxes(.horizontal)
                let locked = goal.lockedCourses.contains(course.id)
                let predicted = goal.forecast(course)
                GridRow {
                    Button { openCourse(course.id, course.nextTier?.minimum) } label: {
                        Text(verbatim: course.name).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.link).help(course.name)
                    Text(verbatim: (course.credits.map(number) ?? "—") + (course.assumedCredit ? "*" : ""))
                    Text(verbatim: course.percent.map(percent) ?? "—")
                    Text(verbatim: course.holdPercent.map(percent) ?? "—").foregroundStyle(.secondary)
                    if let next = course.nextTier {
                        Button(percent(next.minimum) + " · " + number(next.points + course.bonus)) {
                            goal.setForecast(String(next.minimum), for: course.id)
                        }
                            .buttonStyle(.link).disabled(locked).help("Use next tier in forecast")
                    } else {
                        Text(verbatim: "—").foregroundStyle(.secondary)
                    }
                    TextField("Forecast %", text: Binding(
                        get: { locked ? "" : goal.forecasts?[course.id] ?? "" },
                        set: { goal.setForecast($0, for: course.id) }
                    ), prompt: Text(verbatim: course.percent.map { decimal($0) } ?? "—"))
                    .labelsHidden().multilineTextAlignment(.trailing).textFieldStyle(.roundedBorder)
                    .frame(width: 78).disabled(locked || course.scale == nil)
                    .accessibilityLabel(Text(verbatim: course.name) + Text(" Forecast %"))
                    if let before = course.points, let after = predicted?.points {
                        Text(verbatim: before == after ? number(before) : "\(number(before)) → \(number(after))")
                            .foregroundStyle(before == after ? Color.primary : after > before ? theme.primary : Color.orange)
                    } else { Text(verbatim: "—").foregroundStyle(.secondary) }
                    Button {
                        if locked { goal.lockedCourses.remove(course.id) } else { goal.lockedCourses.insert(course.id) }
                    } label: {
                        Image(systemName: locked ? "lock.fill" : "lock.open").frame(width: 24)
                            .foregroundStyle(locked ? theme.primary : Color.secondary)
                    }.buttonStyle(.plain).help(locked ? "Unlock this course" : "Hold at the current grade")
                }
            }
        }.monospacedDigit()
    }
}
