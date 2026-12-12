import SwiftUI

private func scoreText(_ value: Double, digits: Int = 2) -> String {
    value.formatted(.number.precision(.fractionLength(0...digits)).grouping(.never))
}

private func rateText(_ value: Double) -> String { scoreText(value) + "%" }

struct RemainingTable: View {
    let models: [RemainingCourse]
    let fullSnapshot: Bool
    @Binding var goal: GoalSettings
    @State private var expanded: Set<String> = []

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
        } else if let prior = goal.prior, let target = goal.targetValue,
                  let plan = RemainingPlan(courses: models, target: target, prior: prior, protect: goal.protectTiers == true) {
            HStack(spacing: 12) {
                metric("Current GPA", GoalCourse.total(entries, prior: prior)?.average)
                metric("Plan GPA", plan.projection, color: plan.projection + 1e-10 >= target ? jade : .orange)
                metric("Reachable limit", plan.reachable)
                metric("Weighted limit", GoalCourse.maximum(entries, prior: prior))
            }
            HStack {
                if plan.reachable + 1e-10 < target {
                    Label("Short by \(scoreText(target - plan.reachable, digits: 4)) even at the best remaining tiers. Showing their requirements.",
                          systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else {
                    Label("To reach \(scoreText(target)) GPA", systemImage: "scope").font(.headline).foregroundStyle(jade)
                }
                Spacer()
                Text("\(models.filter(\.active).map(\.taskCount).reduce(0, +)) tasks · \(models.filter { $0.active && $0.examWeight > 0 }.count) finals")
                    .foregroundStyle(.secondary)
                Toggle("Protect current tiers", isOn: Binding(get: { goal.protectTiers == true }, set: { goal.protectTiers = $0 }))
                Button("Reset assumptions") { goal.remaining = nil; goal.protectTiers = nil }
                    .disabled(goal.remaining?.isEmpty != false && goal.protectTiers != true)
            }
            Text("Each row gives one balanced route. Open a course to see points per task or set a task score and solve for the final.")
                .font(.callout).foregroundStyle(.secondary)
            grid(plan)
            Text("Final weights use active categories. A combined exam category defaults to half for the final. Unlisted finals use 100 points. Tasks in a category count equally by percentage.")
                .font(.caption).foregroundStyle(.secondary)
            Text("The reachable limit holds locked grades and fixed task scores constant. Unmatched work and unannounced tasks are excluded.")
                .font(.caption).foregroundStyle(.secondary)
        } else if goal.prior == nil {
            Text("Enter the previous GPA and positive completed credits on the same scale.").foregroundStyle(.orange)
        } else if goal.targetValue == nil {
            Text("Enter a valid target GPA.").foregroundStyle(.orange)
        } else {
            Text("Incomplete grade scale. Check the course forecast.").foregroundStyle(.orange)
        }
    }

    private func metric(_ title: LocalizedStringKey, _ value: Double?, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(.secondary).font(.subheadline)
            Text(verbatim: value?.formatted(.number.precision(.fractionLength(2...4))) ?? "—")
                .font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(color)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func grid(_ plan: RemainingPlan) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 8) {
            GridRow {
                Text("Subjects").frame(maxWidth: .infinity, alignment: .leading)
                Text("Tasks · each")
                Text("Final weight")
                Text("Final needed")
                Text("Course grade")
                Text("GPA now → plan")
                Text("Max points")
                Text("Lock")
            }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
            ForEach(plan.rows) { row in
                Divider().gridCellUnsizedAxes(.horizontal)
                let m = row.model
                let opened = expanded.contains(row.id)
                GridRow {
                    Button {
                        if opened { expanded.remove(row.id) } else { expanded.insert(row.id) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: opened ? "chevron.down" : "chevron.right").font(.caption).frame(width: 10)
                            Text(verbatim: m.course.name).lineLimit(1).truncationMode(.middle)
                            if !m.unmatched.isEmpty || m.groups.contains(where: \.estimated) {
                                Image(systemName: "info.circle").foregroundStyle(.orange).help("Check category and count assumptions")
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(m.course.name)
                    if m.active && m.taskCount > 0 {
                        Text(verbatim: "\(m.taskCount) × \(rateText(row.taskRate))").foregroundStyle(m.fixedRate == nil ? Color.primary : Color.accentColor)
                    } else if !m.active {
                        Text(m.locked ? "Locked" : "Held constant").font(.caption).foregroundStyle(.secondary)
                    } else { Text(verbatim: "—") }
                    Text(verbatim: m.examWeight > 0 ? rateText(m.examWeight * 100) : "—").foregroundStyle(.secondary)
                    if m.active && m.examWeight > 0 {
                        let maxScore = m.finals.count == 1 ? m.finals[0].maximum : 100
                        Text(verbatim: "\(scoreText(row.needed(maxScore, exam: true))) / \(scoreText(maxScore))")
                            .fontWeight(.semibold).foregroundStyle(row.rate >= 95 ? Color.orange : jade)
                    } else { Text(verbatim: "—") }
                    Text(verbatim: m.percent(rate: row.rate).map(rateText) ?? "—")
                    let before = m.course.points ?? row.points
                    Text(verbatim: "\(scoreText(before)) → \(scoreText(row.points))")
                        .foregroundStyle(before == row.points ? Color.secondary : before < row.points ? jade : Color.orange)
                    Text(verbatim: m.course.maximumPoints.map { scoreText($0) } ?? "—")
                    Button {
                        if m.locked { goal.lockedCourses.remove(row.id) } else { goal.lockedCourses.insert(row.id) }
                    } label: {
                        Image(systemName: m.locked ? "lock.fill" : "lock.open").frame(width: 24)
                    }.buttonStyle(.plain).help(m.locked ? "Unlock this course" : "Hold at the current grade")
                }
                if opened {
                    RemainingDetail(row: row, settings: Binding(get: { goal.remaining?[row.id] ?? .init() }, set: { value in
                        var values = goal.remaining ?? [:]
                        values[row.id] = value
                        goal.remaining = values
                    })).gridCellColumns(8).gridCellUnsizedAxes(.horizontal)
                }
            }
        }.monospacedDigit()
    }
}

private struct RemainingDetail: View {
    let row: RemainingPlan.Row
    @Binding var settings: RemainingSettings
    private var model: RemainingCourse { row.model }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(verbatim: model.course.name).font(.headline)
                Spacer()
                Button("Reset course") { settings = .init() }
            }
            if model.locked {
                Text("Unlock to recalculate this course.")
            } else if !model.valid {
                Text("Insufficient category data or archived grade. Keeping current points.")
            } else {
                if model.combinedExam {
                    HStack {
                        Text("Exam category \(rateText(model.examCategoryWeight))")
                        Stepper("Final share \(settings.examShare)%", value: $settings.examShare, in: 0...100)
                        Slider(value: Binding(get: { Double(settings.examShare) }, set: { settings.examShare = Int($0.rounded()) }),
                               in: 0...100, step: 1).frame(width: 130)
                        Text("Effective weight \(rateText(model.examWeight * 100))")
                    }
                }
                if model.examWeight > 0 {
                    if model.finals.isEmpty {
                        Text("Estimated final · \(scoreText(row.rate)) / 100").foregroundStyle(jade)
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
