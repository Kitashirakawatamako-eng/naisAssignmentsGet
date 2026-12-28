import SwiftUI

func scoreText(_ value: Double, digits: Int = 2) -> String {
    value.formatted(.number.precision(.fractionLength(0...digits)).grouping(.never))
}

func rateText(_ value: Double) -> String { scoreText(value) + "%" }

func planGPA(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(2...4)).grouping(.never))
}

struct RemainingTable: View {
    @Environment(\.deskTheme) private var theme
    let models: [RemainingCourse]
    let fullSnapshot: Bool
    @Binding var goal: GoalSettings
    @Binding var predicting: Bool
    @State private var expanded: String?
    @State private var editingOrder = [String]()
    @State private var explaining = false
    @State private var trial = GradeTrial()
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let entries = models.map(\.course)
        let missing = entries.filter { $0.credits == nil || $0.points == nil }
        if !fullSnapshot {
            Label("Sync semester grades to load all ungraded tasks.", systemImage: "arrow.triangle.2.circlepath")
                .foregroundStyle(.orange)
        }
        if entries.isEmpty {
            Text("No included GPA courses.")
        } else if !missing.isEmpty {
            Text("Missing grades or invalid credits: \(missing.map(\.name).joined(separator: ", "))").foregroundStyle(.orange)
        } else if let prior = goal.prior, let current = GoalCourse.total(entries, prior: prior)?.average {
            if predicting {
                GradeTrialTable(models: models, current: current, prior: prior, target: goal.targetValue, trial: $trial)
            } else {
                let plan = RemainingPlan(courses: models, target: goal.targetValue ?? current,
                                         prior: prior, protect: goal.protectTiers == true)
                targetControls(current: current, limit: plan?.reachable)
                if goal.targetValue == nil {
                    Text("Enter a valid target GPA.").foregroundStyle(.orange)
                } else if let plan, let target = goal.targetValue {
                    summary(plan, target: target, current: current)
                    grid(plan)
                } else {
                    Text("Incomplete grade scale. Check the course forecast.").foregroundStyle(.orange)
                }
            }
            assumptions
        } else {
            Text("Enter the previous GPA and positive completed credits on the same scale.").foregroundStyle(.orange)
        }
    }

    private func choose(_ value: Double) {
        // Keep the exact weighted limit. Rounding up even slightly can make an attainable goal fail.
        let rounded = (value * 10000).rounded() / 10000
        goal.target = abs(value - rounded) < 1e-10 ? String(rounded) : String(value)
    }

    private func targetControls(current: Double, limit: Double?) -> some View {
        HStack(spacing: 10) {
            Text("Target GPA").font(.headline)
            TextField("Target GPA", text: $goal.target).labelsHidden().frame(width: 80)
                .textFieldStyle(.roundedBorder).monospacedDigit().controlSize(.large)
            Button("Keep \(planGPA(current))") { choose(current) }
            if current < 4 && (limit ?? 0) + 1e-10 >= 4 {
                Button("Aim for 4.00") { goal.target = "4.00" }.tint(theme.primary)
            }
            if let limit {
                Button("Best possible \(planGPA(limit))") { choose(limit) }
            }
            Spacer()
            if goal.protectTiers == true {
                Button("Keeping current points") { goal.protectTiers = false }
                    .buttonStyle(.link).help("Turn off protection for current grades")
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func summary(_ plan: RemainingPlan, target: Double, current: Double) -> some View {
        let possible = plan.reachable + 1e-10 >= target
        let improved = plan.rows.filter { $0.points > ($0.model.course.points ?? $0.points) + 1e-10 }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if possible {
                    Text("Follow this plan for a GPA of \(planGPA(plan.projection))")
                        .font(.title2.weight(.semibold)).foregroundStyle(theme.primary)
                } else {
                    Text("The target of \(planGPA(target)) is out of reach. The current best is \(planGPA(plan.reachable)).")
                        .font(.title2.weight(.semibold))
                }
                Button(possible ? "How is this calculated?" : "Why?") { explaining = true }
                    .buttonStyle(.link).popover(isPresented: $explaining, arrowEdge: .bottom) {
                        explanation(plan, current: current).environment(\.locale, locale)
                    }
                Spacer()
                Button("Try these scores") {
                    trial = GradeTrial(plan: plan)
                    predicting = true
                }.help("Start with the exact percentages, then change individual scores.")
            }
            if !possible {
                Text("These scores aim for \(planGPA(plan.reachable)), not \(planGPA(target)). Choose a lower target to see an easier plan.")
            } else if !improved.isEmpty && improved.count <= 3 {
                Text("Raise your points in \(improved.map { $0.model.course.name }.joined(separator: "、")). Use the scores below for your other courses too.")
            } else {
                Text("This is one combination of scores. You can trade stronger scores in one course for lower scores in another.")
            }
        }.foregroundStyle(.primary)
    }

    private func explanation(_ plan: RemainingPlan, current: Double) -> some View {
        let maximum = goal.prior.flatMap { GoalCourse.maximum(models.map(\.course), prior: $0) }
        return VStack(alignment: .leading, spacing: 12) {
            Text("How high can my GPA go?").font(.headline)
            if let maximum {
                Text("The theoretical maximum of \(planGPA(maximum)) assumes every course earns its highest points. Each course counts by credit.")
            }
            Text("The plan lowers the highest required score first, then reduces other scores while preserving the goal when possible.")
            Text("Starting at \(planGPA(current)), the best you can reach is \(planGPA(plan.reachable)). Published grades, locks and fixed task scores stay as they are.")
            Divider()
            Text("Courses below their maximum even with full marks on the remaining work").font(.subheadline.weight(.medium))
            if !models.contains(where: { ($0.points(rate: 100) ?? 0) + 1e-10 < ($0.course.maximumPoints ?? 0) }) {
                Text("All courses can still reach their maximum.").foregroundStyle(.secondary)
            }
            ForEach(models) { model in
                if let best = model.points(rate: 100), let max = model.course.maximumPoints, best + 1e-10 < max {
                    HStack {
                        Text(verbatim: model.course.name)
                        Spacer()
                        if !model.active { Text("Held constant").foregroundStyle(.secondary) }
                        Text(verbatim: "\(scoreText(best)) / \(scoreText(max))").monospacedDigit().bold()
                    }
                }
            }
            Text("New assignments or changes to exam weights can move this estimate.").foregroundStyle(.secondary)
        }.frame(width: 380).fixedSize(horizontal: false, vertical: true).padding(18)
    }

    private var assumptions: some View {
        let count = models.filter { $0.course.assumedCredit }.count
        let excluded = models.map { $0.unmatched.count }.reduce(0, +)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Combined exams default to half midterm and half final. Some task counts are estimated.")
            if count > 0 { Text("Assuming one credit for \(count) courses. Change credits under More options.") }
            if excluded > 0 { Text("\(excluded) unmatched tasks are excluded.").foregroundStyle(.orange) }
            if !goal.lockedCourses.isEmpty { Text("Locked courses keep their current grade in both views.") }
        }.font(.caption).foregroundStyle(.secondary)
    }

    private func settings(_ id: String) -> Binding<RemainingSettings> {
        Binding(get: { goal.remaining?[id] ?? .init() }, set: { value in
            var values = goal.remaining ?? [:]
            values[id] = value == RemainingSettings() ? nil : value
            goal.remaining = values
        })
    }

    private func grid(_ plan: RemainingPlan) -> some View {
        let sorted = plan.rows.sorted {
            if expanded != nil {
                return (editingOrder.firstIndex(of: $0.id) ?? Int.max) < (editingOrder.firstIndex(of: $1.id) ?? Int.max)
            }
            if $0.model.active != $1.model.active { return $0.model.active }
            if $0.rate != $1.rate { return $0.rate > $1.rate }
            return $0.id < $1.id
        }
        return Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 7) {
            GridRow {
                Text("Course · click for task scores").frame(maxWidth: .infinity, alignment: .leading)
                Text("Ungraded tasks")
                Text("Final goal · rounded up")
                Text("Course points")
            }.font(.callout.weight(.medium)).foregroundStyle(.secondary)
            ForEach(sorted) { row in
                Divider().gridCellUnsizedAxes(.horizontal)
                let m = row.model
                let opened = expanded == row.id
                GridRow {
                    Button {
                        editingOrder = sorted.map(\.id)
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { expanded = opened ? nil : row.id }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                                .rotationEffect(.degrees(opened ? 90 : 0)).frame(width: 10).foregroundStyle(.secondary)
                            Text(verbatim: m.course.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            if m.locked { Image(systemName: "lock.fill") }
                            if !m.unmatched.isEmpty { Image(systemName: "info.circle").foregroundStyle(.orange) }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(m.course.name)
                    tasks(row)
                    exam(row)
                    pointsChange(m, projected: row.points, tint: theme.primary)
                }
                if opened {
                    RemainingDetail(row: row, settings: settings(row.id), locked: Binding(get: {
                        goal.lockedCourses.contains(row.id)
                    }, set: { lock in
                        if lock { goal.lockedCourses.insert(row.id) } else { goal.lockedCourses.remove(row.id) }
                    })).gridCellColumns(4).gridCellUnsizedAxes(.horizontal)
                }
            }
        }.monospacedDigit()
    }

    @ViewBuilder private func tasks(_ row: RemainingPlan.Row) -> some View {
        let m = row.model
        if m.active && m.taskCount > 0 {
            HStack(spacing: 6) {
                Text("\(m.taskCount) tasks").foregroundStyle(.secondary)
                if m.examWeight > 0 {
                    let value = settings(row.id)
                    Menu {
                        Button("Match the final") { value.wrappedValue.taskRate = nil }
                        ForEach([80, 85, 90, 95, 100], id: \.self) { rate in
                            Button("\(rate)%") { value.wrappedValue.taskRate = rate }
                        }
                    } label: {
                        if m.fixedRate == nil { Text("Each \(rateText(row.taskRate))") }
                        else { Text("Set to \(rateText(row.taskRate))") }
                    }.fixedSize().help("Set the expected task score to recalculate the final")
                } else { Text("Each \(rateText(row.taskRate))") }
            }
        } else {
            Text(m.locked ? "Locked" : m.active ? "No tasks" : "Held constant").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func exam(_ row: RemainingPlan.Row) -> some View {
        if row.model.active && row.model.examWeight > 0 {
            HStack(spacing: 10) {
                ProgressView(value: row.rate, total: 100).tint(theme.primary).frame(width: 84)
                    .accessibilityHidden(true)
                Text(verbatim: "\(scoreText(row.examGoal)) / \(scoreText(row.examMaximum))")
                    .font(.system(size: 16, weight: .semibold, design: .rounded)).foregroundStyle(theme.primary)
                    .frame(minWidth: 80, alignment: .trailing)
            }.help("Exact target \(rateText(row.rate))")
        } else { Text(verbatim: "—").foregroundStyle(.secondary) }
    }
}

func pointsChange(_ model: RemainingCourse, projected: Double?, tint: Color) -> some View {
    let before = model.course.points ?? 0
    let after = projected ?? before
    return Text(verbatim: projected == nil ? "—" : "\(scoreText(before)) → \(scoreText(after))")
        .foregroundStyle(before == after ? Color.secondary : before < after ? tint : Color.orange)
        .monospacedDigit()
}

private struct RemainingDetail: View {
    @Environment(\.deskTheme) private var theme
    let row: RemainingPlan.Row
    @Binding var settings: RemainingSettings
    @Binding var locked: Bool
    private var model: RemainingCourse { row.model }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if let before = model.course.percent, let after = model.percent(rate: row.rate) {
                    Text("Course grade \(rateText(before)) → \(rateText(after))").font(.headline)
                }
                if let max = model.course.maximumPoints { Text("Max points \(scoreText(max))").foregroundStyle(.secondary) }
                Spacer()
                Toggle("Keep this grade unchanged", isOn: $locked)
                Button("Reset course") { settings = .init() }.disabled(settings == .init())
            }
            if model.locked {
                Text("Unlock to recalculate this course.")
            } else if !model.valid {
                Text("Insufficient category data or archived grade. Keeping current points.")
            } else {
                if model.examWeight > 0 {
                    if model.taskWeight > 0 {
                        Text("If each task earns \(rateText(row.taskRate)), you need \(rateText(row.rate)) on the final for \(scoreText(row.points)) course points.")
                            .foregroundStyle(theme.primary).fontWeight(.medium)
                    } else {
                        Text("You need \(rateText(row.rate)) on the final for \(scoreText(row.points)) course points.")
                            .foregroundStyle(theme.primary).fontWeight(.medium)
                    }
                    ForEach(model.finals) { item in
                        HStack {
                            Text(verbatim: item.title)
                            Spacer()
                            Text(verbatim: "\(scoreText(row.needed(item.maximum, exam: true))) / \(scoreText(item.maximum))")
                        }
                    }
                }
                if model.taskWeight > 0 && model.examWeight > 0 {
                    HStack {
                        Toggle("Set task percentage", isOn: Binding(get: { settings.taskRate != nil }, set: {
                            settings.taskRate = $0 ? 95 : nil
                        }))
                        if let value = settings.taskRate {
                            Stepper("\(value)%", value: Binding(get: { settings.taskRate ?? 95 }, set: { settings.taskRate = $0 }), in: 0...100)
                            Slider(value: Binding(get: { Double(settings.taskRate ?? 95) }, set: { settings.taskRate = Int($0.rounded()) }),
                                   in: 0...100, step: 1).frame(width: 160)
                        }
                        Spacer()
                        Text("Tasks affect \(rateText(model.taskWeight * 100)) of the grade")
                    }
                }
                if model.combinedExam {
                    DisclosureGroup("Final weight \(rateText(model.examWeight * 100)) · adjust split") {
                        HStack {
                            Text("Exam category \(rateText(model.examCategoryWeight))")
                            Stepper("Final share \(settings.examShare)%", value: $settings.examShare, in: 0...100)
                            Slider(value: Binding(get: { Double(settings.examShare) }, set: { settings.examShare = Int($0.rounded()) }),
                                   in: 0...100, step: 1).frame(width: 130)
                            Text("Effective weight \(rateText(model.examWeight * 100))")
                        }
                    }
                } else if model.examWeight > 0 {
                    Text("Effective weight \(rateText(model.examWeight * 100))")
                }
                if !model.groups.isEmpty {
                    Text("Scores per task · round up if the teacher uses whole points. Uncheck work that won't count.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(model.groups) { group in
                    Divider()
                    HStack {
                        Text(verbatim: group.id + " · " + rateText(group.weight)).fontWeight(.medium)
                        Spacer()
                        if group.estimated { Text("Estimated count").foregroundStyle(.orange) }
                        if group.count > 0 {
                            Stepper("Already scored \(group.count)", value: Binding(
                                get: { settings.counts[group.id] ?? group.count },
                                set: { settings.counts[group.id] = $0 }), in: 1...1_000_000)
                        }
                    }
                    ForEach(group.items) { item in
                        HStack {
                            Toggle(isOn: Binding(get: { !settings.omitted.contains(item.id) }, set: { include in
                                if include { settings.omitted.remove(item.id) } else { settings.omitted.insert(item.id) }
                            })) { Text(verbatim: item.title).lineLimit(2) }
                            if item.project == nil { Text("Inferred category").font(.caption).foregroundStyle(.orange) }
                            Spacer()
                            if !settings.omitted.contains(item.id) {
                                Text(verbatim: "\(scoreText(row.needed(item.maximum))) / \(scoreText(item.maximum))").fontWeight(.medium)
                            }
                        }
                    }
                }
            }
            ForEach(model.unmatched) { item in
                Text("Excluded · \(item.title)").foregroundStyle(.orange)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(14).background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
    }
}
