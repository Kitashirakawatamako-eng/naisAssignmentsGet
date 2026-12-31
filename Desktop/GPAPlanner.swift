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

/// Keep typing local. A multi-digit target only needs one semester calculation.
/// Return or moving directly to another control commits without waiting.
struct GPAInput: View {
    let label: LocalizedStringKey
    @Binding var value: String
    @State private var draft: String?
    @FocusState private var focused: Bool

    init(_ label: LocalizedStringKey, text: Binding<String>) {
        self.label = label
        _value = text
    }

    var body: some View {
        TextField(label, text: Binding(get: { draft ?? value }, set: { draft = $0 }))
            .focused($focused)
            .onSubmit(commit)
            .onChange(of: focused) { _, active in if !active { commit() } }
            .onChange(of: value) { _, _ in draft = nil }
            .task(id: draft) {
                guard draft != nil else { return }
                try? await Task.sleep(for: .milliseconds(150))
                if !Task.isCancelled { commit() }
            }
    }

    private func commit() {
        guard let draft else { return }
        if value != draft { value = draft }
        self.draft = nil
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
    let manualMode: Bool
    @Binding var mode: Mode
    @Binding var trial: GradeTrial
    @Binding var undo: GoalSettings?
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
    private var zh: Bool { locale.identifier.hasPrefix("zh") }

    private var guided: Bool { schoolScale && !manualMode }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Picker("GPA period", selection: $goal.cumulative) {
                    Text("Semester").tag(false)
                    Text("Cumulative").tag(true)
                }.labelsHidden().fixedSize()
                if guided {
                    Toggle(zh ? "计入期末" : "Include finals", isOn: Binding(get: { goal.options.includeFinals }, set: { value in
                        goal.options.includeFinals = value
                        if !value { goal.options.scope = .all }
                    })).toggleStyle(.switch).controlSize(.small)
                } else {
                    Text("Target GPA").foregroundStyle(.secondary)
                    GPAInput("Target GPA", text: $goal.target).labelsHidden().frame(width: 72)
                        .monospacedDigit().textFieldStyle(.roundedBorder)
                }
                Text(zh ? "纳入 \(entries.count) 门课" : "\(entries.count) courses included").gradeCaption()
                Spacer()
                Button("Course Credits", action: editCredits).buttonStyle(.borderless)
                Button("Multi-Course Scenario", action: editTasks).buttonStyle(.borderless)
                    .disabled(entries.isEmpty || goal.prior == nil)
                if !schoolScale { Button("GPA Scale…", action: editScale) }
                if guided {
                    Menu {
                        Toggle("Protect current tiers", isOn: Binding(get: { goal.protectTiers == true },
                                                                      set: { goal.protectTiers = $0 }))
                        Button("Reset assumptions") {
                            undo = goal
                            goal.remaining = nil
                            goal.protectTiers = nil
                            mode = .items
                        }.disabled(goal.remaining?.isEmpty != false && goal.protectTiers != true)
                    } label: { Label("More options", systemImage: "slider.horizontal.3") }.fixedSize()
                }
            }
            if goal.cumulative {
                HStack {
                    Text("Previous cumulative GPA")
                    GPAInput("Previous cumulative GPA", text: $goal.pastAverage).labelsHidden().frame(width: 84)
                    Text("Previous credits")
                    GPAInput("Previous credits", text: $goal.pastCredits).labelsHidden().frame(width: 84)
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
        .frame(maxWidth: .infinity, alignment: .leading)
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
            GradeForecast(current: current, forecast: complete ? estimate?.average : nil,
                          target: goal.targetValue, limit: goal.prior.flatMap { GoalCourse.maximum(entries, prior: $0) },
                          theoretical: true)
            Divider()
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
                Text("Course forecasts").gradeHeading()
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
                }.buttonStyle(GradeActionStyle())
            }
            ForEach(plan.changes) { change in
                HStack {
                    Button(change.course.name) { openCourse(change.id, change.threshold) }.buttonStyle(.borderless).foregroundStyle(theme.primary)
                    Spacer()
                    Text(verbatim: "\(percent(change.currentPercent)) → \(percent(change.threshold))   (+\(percent(change.rise)))")
                    Text(verbatim: "GPA  \(number(change.points))").frame(width: 108, alignment: .trailing)
                }.monospacedDigit()
            }
        }
    }

    private var table: some View {
        Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 9) {
            GridRow {
                Text("Subjects").frame(maxWidth: .infinity, alignment: .leading)
                Text("Credits")
                Text("Course grade")
                Text("Hold tier")
                Text("Next tier / points")
                Text("Forecast %")
                Text("Points change")
                Text("Lock")
            }.gradeCaption()
            ForEach(entries) { course in
                Divider().gridCellUnsizedAxes(.horizontal)
                let locked = goal.lockedCourses.contains(course.id)
                let predicted = goal.forecast(course)
                GridRow {
                    Button { openCourse(course.id, course.nextTier?.minimum) } label: {
                        Text(verbatim: course.name).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain).fontWeight(.medium).gradeHover().help(course.name)
                    Text(verbatim: (course.credits.map(number) ?? "—") + (course.assumedCredit ? "*" : ""))
                    Text(verbatim: course.percent.map(percent) ?? "—")
                    Text(verbatim: course.holdPercent.map(percent) ?? "—").foregroundStyle(.secondary)
                    if let next = course.nextTier {
                        Button(percent(next.minimum) + " · " + number(next.points + course.bonus)) {
                            goal.setForecast(String(next.minimum), for: course.id)
                        }
                            .buttonStyle(.borderless).foregroundStyle(theme.primary).disabled(locked).help("Use next tier in forecast")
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
