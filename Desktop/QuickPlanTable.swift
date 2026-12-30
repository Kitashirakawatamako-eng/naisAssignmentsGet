import SwiftUI

struct QuickPlanTable: View {
    @Environment(\.deskTheme) private var theme
    let models: [RemainingCourse]
    let fullSnapshot: Bool
    @Binding var goal: GoalSettings
    @Binding var mode: GPAPlanner.Mode
    @Binding var trial: GradeTrial
    @Binding var undo: GoalSettings?
    private var zh: Bool { locale.identifier.hasPrefix("zh") }
    @State private var expanded: String?
    @State private var editingOrder = [String]()
    @State private var explaining = false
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
            let invalid = models.filter { model in
                model.inputs.contains { model.settings.fixed?.contains($0.id) == true && !$0.valid }
                    || (mode == .target && !model.settings.validFloor)
            }
            if !invalid.isEmpty {
                Text((zh ? "请先在逐项试算中检查固定分数或总评底线  " : "Check pinned scores or floors in By item  ") +
                     invalid.map(\.course.name).joined(separator: "、")).foregroundStyle(.orange)
            } else if mode == .quick {
                let limit = GradeTrial(rate: 100).gpa(models, prior: prior)
                let target = goal.options.goal == .courses ? nil :
                    goal.options.target(current: current, custom: goal.targetValue, limit: limit ?? current)
                GradeTrialTable(models: models, current: current, prior: prior, target: target,
                                trial: $trial, includeFinals: goal.options.includeFinals) {
                    let previous = goal
                    if trial.apply(models, to: &goal) {
                        undo = previous
                        mode = .items
                    }
                }
            } else {
                let plan = RemainingPlan(courses: models, target: goal.targetValue ?? current,
                                         prior: prior, protect: goal.protectTiers == true)
                GradeForecast(current: current, forecast: goal.targetValue == nil ? nil : plan?.projection,
                              target: goal.targetValue, limit: plan?.reachable, solving: true)
                Divider()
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
        goal.options.goal = .custom
        goal.target = abs(value - rounded) < 1e-10 ? String(rounded) : String(value)
    }

    private func targetControls(current: Double, limit: Double?) -> some View {
        HStack(spacing: 10) {
            Text("Target GPA").font(.headline)
            TextField("Target GPA", text: Binding(get: { goal.target }, set: {
                goal.options.goal = .custom
                goal.target = $0
            })).labelsHidden().frame(width: 80)
                .textFieldStyle(.roundedBorder).monospacedDigit().controlSize(.large)
            Button("Keep \(planGPA(current))") { choose(current) }
            if current < 4 && (limit ?? 0) + 1e-10 >= 4 {
                Button("Aim for 4.00") { choose(4) }.tint(theme.primary)
            }
            if let limit {
                Button("Best possible \(planGPA(limit))") { choose(limit) }
            }
            Spacer()
            if goal.protectTiers == true {
                Button("Keeping current points") { goal.protectTiers = false }
                    .buttonStyle(.borderless).foregroundStyle(theme.primary).help("Turn off protection for current grades")
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func summary(_ plan: RemainingPlan, target: Double, current: Double) -> some View {
        let possible = plan.reachable + 1e-10 >= target
        let improved = plan.rows.filter { $0.points > ($0.model.course.points ?? $0.points) + 1e-10 }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if possible {
                    Text(zh ? "各科所需成绩" : "Required scores").gradeHeading()
                } else {
                    Text(zh ? "剩余项目全满分也无法达标" : "Full marks still fall short").gradeHeading().foregroundStyle(.orange)
                }
                Button(possible ? "How is this calculated?" : "Why?") { explaining = true }
                    .buttonStyle(.borderless).foregroundStyle(theme.primary).popover(isPresented: $explaining, arrowEdge: .bottom) {
                        explanation(plan, current: current).environment(\.locale, locale)
                    }
                Spacer()
                Button("Try these scores") {
                    goal.options.goal = .custom
                    trial = GradeTrial(plan: plan)
                    mode = .quick
                }.buttonStyle(GradeActionStyle()).help("Start with the exact percentages, then change individual scores.")
            }
            if !plan.blocked.isEmpty {
                Text((zh ? "以下课程无法保档或达到总评底线  " : "Unreachable course floors or tiers  ") +
                     plan.blocked.joined(separator: "、")).foregroundStyle(.orange)
            }
            if !possible {
                Text("These scores aim for \(planGPA(plan.reachable)), not \(planGPA(target)). Choose a lower target to see an easier plan.")
            } else if !improved.isEmpty && improved.count <= 3 {
                Text("Raise your points in \(improved.map { $0.model.course.name }.joined(separator: "、")). Use the scores below for your other courses too.")
            } else {
                Text(zh ? "点课程看每项分数，或带入快速试算调整配分。" : "Expand a course to inspect the marks or try another mix in Quick forecast.").foregroundStyle(.secondary)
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
            if mode == .quick {
                Text(zh ? "按百分制预览。带入后会按每项满分换算，可在逐项试算中撤销。" :
                     "Preview percentages here. Apply to convert to raw marks, with undo in By item.")
            } else if goal.options.includeFinals {
                Text("Combined exams default to half midterm and half final. Some task counts are estimated.")
            } else {
                Text(zh ? "只计算平时项目。点课程可查看每项需要的分数。" :
                     "Coursework only. Select a course to see each required mark.")
            }
            if count > 0 { Text(zh ? "\(count) 门课暂按 1 学分计算，可在「课程学分」修改。" : "\(count) courses use 1 credit by default. Adjust in Course Credits.") }
            if excluded > 0 { Text("\(excluded) unmatched tasks are excluded.").foregroundStyle(.orange) }
            if !goal.lockedCourses.isEmpty { Text(zh ? "已锁定的课程沿用当前成绩。" : "Locked courses keep their current grade.") }
            let pinned = models.reduce(0) { $0 + $1.inputs.count - $1.trialInputs.count }
            if pinned > 0 {
                Text(zh ? "已固定的 \(pinned) 项沿用逐项试算分数，表中仅列出可调项的得分率。" :
                     "Pinned marks kept · \(pinned). The rates apply only to editable items.")
            }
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
        return Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 10) {
            GridRow {
                Text("Course · click for task scores").frame(maxWidth: .infinity, alignment: .leading)
                Text("Ungraded tasks")
                if goal.options.includeFinals { Text("Final goal · rounded up") }
                Text("Course points")
            }.gradeCaption()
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
                            Text(verbatim: m.course.name).font(.system(size: 14, weight: .medium)).lineLimit(2)
                            if m.locked { Image(systemName: "lock.fill") }
                            if !m.unmatched.isEmpty { Image(systemName: "info.circle").foregroundStyle(.orange) }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).gradeHover().help(m.course.name)
                    tasks(row)
                    if goal.options.includeFinals { exam(row) }
                    pointsChange(m, projected: row.points, tint: theme.primary).frame(width: 108, alignment: .trailing)
                }
                if opened {
                    RemainingDetail(row: row, settings: settings(row.id), locked: Binding(get: {
                        goal.lockedCourses.contains(row.id)
                    }, set: { lock in
                        if lock { goal.lockedCourses.insert(row.id) } else { goal.lockedCourses.remove(row.id) }
                    })).gridCellColumns(goal.options.includeFinals ? 4 : 3).gridCellUnsizedAxes(.horizontal)
                }
            }
        }.monospacedDigit()
    }

    @ViewBuilder private func tasks(_ row: RemainingPlan.Row) -> some View {
        let m = row.model
        if !m.trialTasks.isEmpty {
            HStack(spacing: 6) {
                Text("\(m.trialTasks.count) tasks").foregroundStyle(.secondary)
                if !m.trialExams.isEmpty {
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
        if !row.model.trialExams.isEmpty {
            HStack(spacing: 10) {
                GradeBar(fraction: row.rate / 100).frame(width: 84)
                Text(verbatim: "\(scoreText(row.examGoal)) / \(scoreText(row.examMaximum))")
                    .font(.system(size: 16, weight: .semibold, design: .rounded)).foregroundStyle(theme.primary)
                    .frame(minWidth: 80, alignment: .trailing)
            }.help("Exact target \(rateText(row.rate))")
        } else { Text(verbatim: "—").foregroundStyle(.secondary) }
    }
}

func pointsChange(_ model: RemainingCourse, projected: Double?, tint: Color) -> some View {
    let before = model.course.points
    let changed = before != nil && projected != nil && before != projected
    let result = projected.map { scoreText($0) } ?? "—"
    let text = changed ? (before.map { scoreText($0) } ?? "") + " → " + result : result
    return Text(verbatim: text)
        .fontWeight(changed ? .semibold : .regular)
        .foregroundStyle(!changed ? Color.primary : (before ?? 0) < (projected ?? 0) ? tint : Color.orange)
        .monospacedDigit()
}

private struct RemainingDetail: View {
    @Environment(\.deskTheme) private var theme
    let row: RemainingPlan.Row
    @Binding var settings: RemainingSettings
    @Binding var locked: Bool
    @Environment(\.locale) private var locale
    private var zh: Bool { locale.identifier.hasPrefix("zh") }
    private var model: RemainingCourse { row.model }

    private func score(_ input: ScoreInput) -> some View {
        let fixed = settings.fixed?.contains(input.id) == true
        let value = fixed ? input.score : row.needed(input.item.maximum, exam: input.exam)
        return HStack(spacing: 6) {
            if fixed { Image(systemName: "lock.fill").foregroundStyle(.secondary) }
            Text(verbatim: "\(scoreText(value)) / \(scoreText(input.item.maximum))").fontWeight(.medium)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if let before = model.course.percent, let after = model.percent(rate: row.rate) {
                    Text("Course grade \(rateText(before)) → \(rateText(after))").font(.headline)
                }
                if let max = model.course.maximumPoints { Text("Max points \(scoreText(max))").foregroundStyle(.secondary) }
                Spacer()
                Toggle("Keep this grade unchanged", isOn: $locked)
                Button(zh ? "重置反推条件" : "Reset assumptions") { settings = settings.resettingRates }
                    .disabled(settings == settings.resettingRates)
            }
            if model.locked {
                Text("Unlock to recalculate this course.")
            } else if !model.valid {
                Text("Insufficient category data or archived grade. Keeping current points.")
            } else {
                if !model.trialExams.isEmpty {
                    if !model.trialTasks.isEmpty {
                        Text("If each task earns \(rateText(row.taskRate)), you need \(rateText(row.rate)) on the final for \(scoreText(row.points)) course points.")
                            .foregroundStyle(theme.primary).fontWeight(.medium)
                    } else {
                        Text("You need \(rateText(row.rate)) on the final for \(scoreText(row.points)) course points.")
                            .foregroundStyle(theme.primary).fontWeight(.medium)
                    }
                }
                ForEach(model.inputs.filter(\.exam)) { input in
                    HStack {
                        Text(input.id == RemainingCourse.finalID ? (zh ? "期末考试（预设）" : "Final exam (estimated)") : input.item.title)
                        Spacer()
                        score(input)
                    }
                }
                if !model.trialTasks.isEmpty && !model.trialExams.isEmpty {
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
                        Text("Tasks affect \(rateText(model.trialTasks.reduce(0) { $0 + $1.share } * 100)) of the grade")
                    }
                }
                if model.combinedExam && model.includesExam {
                    DisclosureGroup("Final weight \(rateText(model.examWeight * 100)) · adjust split") {
                        HStack {
                            Text("Exam category \(rateText(model.examCategoryWeight))")
                            Stepper("Final share \(settings.examShare)%", value: $settings.examShare, in: 0...100)
                            Slider(value: Binding(get: { Double(settings.examShare) }, set: { settings.examShare = Int($0.rounded()) }),
                                   in: 0...100, step: 1).frame(width: 130)
                            Text("Effective weight \(rateText(model.examWeight * 100))")
                        }
                    }
                } else if !model.trialExams.isEmpty {
                    Text("Effective weight \(rateText(model.examWeight * 100))")
                }
                if model.groups.contains(where: { !$0.items.isEmpty }) {
                    Text("Scores per task · round up if the teacher uses whole points. Uncheck work that won't count.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(model.groups.filter { !$0.items.isEmpty }) { group in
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
                            if let input = model.inputs.first(where: { $0.id == item.id }) { score(input) }
                        }
                    }
                }
            }
            ForEach(model.unmatched) { item in
                Text("Excluded · \(item.title)").foregroundStyle(.orange)
            }
        }.gradeInset()
    }
}
