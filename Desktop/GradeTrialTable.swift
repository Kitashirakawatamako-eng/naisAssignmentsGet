import SwiftUI

/// Draft scores live only on the planner screen and never change school grades.
struct GradeTrialTable: View {
    @Environment(\.deskTheme) private var theme
    let models: [RemainingCourse]
    let current: Double
    let prior: GPACreditTotal
    let target: Double?
    @Binding var trial: GradeTrial
    let includeFinals: Bool
    let apply: () -> Void
    @Environment(\.locale) private var locale
    private var zh: Bool { locale.identifier.hasPrefix("zh") }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private struct Field: Hashable {
        let id: String
        let exam: Bool
    }
    @FocusState private var focus: Field?

    var body: some View {
        let estimate = trial.gpa(models, prior: prior)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("Forecast GPA").font(.headline)
            Text(verbatim: estimate.map(planGPA) ?? "—")
                .font(.system(size: 32, weight: .semibold, design: .rounded))
                .monospacedDigit().foregroundStyle(theme.primary)
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: estimate)
            if let estimate {
                Text("Currently \(planGPA(current))").foregroundStyle(.secondary)
                if let target {
                    if let limit = GradeTrial(rate: 100).gpa(models, prior: prior), target > limit + 1e-10 {
                        Text("Full marks on the remaining work would give you \(planGPA(limit)).")
                    } else if estimate + 1e-10 >= target {
                        Label("Meets your \(planGPA(target)) goal", systemImage: "checkmark.circle.fill").foregroundStyle(theme.primary)
                    } else {
                        Text("Goal \(planGPA(target)) · short by \(planGPA(target - estimate))")
                    }
                }
            } else {
                Text("Check the highlighted scores. Use numbers from 0 to 100.").foregroundStyle(.orange)
            }
            Spacer()
            Button("Start over") { focus = nil; trial = GradeTrial() }
            Button(zh ? "带入逐项试算" : "Apply to items", action: apply)
                .buttonStyle(.borderedProminent).tint(theme.primary)
                .disabled(estimate == nil || !models.contains(where: \.active))
                .help(zh ? "按各项满分换算并填入，可撤销。固定分数保持不变。" : "Convert rates to raw marks. Keeps pinned scores and allows undo.")
        }
        HStack(spacing: 8) {
            Text(zh ? "可调项都拿" : "Set editable marks to").foregroundStyle(.secondary)
            ForEach([80, 85, 90, 95, 100], id: \.self) { value in
                let sample = GradeTrial(rate: value)
                let score = sample.gpa(models, prior: prior)
                Button {
                    focus = nil
                    trial = sample
                } label: {
                    HStack(spacing: 5) {
                        Text(verbatim: "\(value)%").fontWeight(.medium)
                        if let score {
                            Text(verbatim: "→ \(planGPA(score))").foregroundStyle(.secondary)
                        }
                    }.monospacedDigit()
                }.help("Replace all editable scores with \(value)%")
            }
            Spacer()
            Text(zh ? "百分制 · 仅预览" : "Out of 100 · Preview only").font(.callout).foregroundStyle(.secondary)
        }
        hint.frame(minHeight: 23, alignment: .leading)
        Grid(alignment: .trailing, horizontalSpacing: 25, verticalSpacing: 5) {
            GridRow {
                Text("Subjects").frame(maxWidth: .infinity, alignment: .leading)
                fillMenu(exam: false)
                if includeFinals { fillMenu(exam: true) }
                Text("Estimated course grade")
                Text("Course points")
            }.font(.callout.weight(.medium)).foregroundStyle(.secondary)
            ForEach(models) { model in
                Divider().gridCellUnsizedAxes(.horizontal)
                let result = trial.forecast(model)
                GridRow {
                    Text(verbatim: model.course.name).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if model.active {
                        scoreInput(model, exam: false)
                    } else {
                        Text(model.locked ? "Locked" : "Held constant").foregroundStyle(.secondary)
                    }
                    if includeFinals { scoreInput(model, exam: true) }
                    Text(verbatim: result?.percent.map(rateText) ?? "—")
                    pointsChange(model, projected: result?.points, tint: theme.primary)
                }
            }
        }.monospacedDigit()
    }

    @ViewBuilder private var hint: some View {
        if let next = trial.examSuggestion(models, prior: prior, focusedID: focus?.id) {
            HStack(spacing: 10) {
                Image(systemName: "lightbulb").foregroundStyle(theme.primary).accessibilityHidden(true)
                Text("Raise only the \(next.name) final from \(scoreText(next.from)) to \(next.score) and your GPA would be \(planGPA(next.gpa)).")
                Button("Try \(next.score) points") {
                    focus = nil
                    trial.examInputs[next.id] = String(next.score)
                }.buttonStyle(.link)
            }
        } else if let model = models.first(where: { $0.id == focus?.id }),
           let before = trial.forecast(model)?.points, !model.trialExams.isEmpty {
            Text("\(model.course.name) · Raising only the final cannot increase the current forecast of \(scoreText(before)) points.")
                .foregroundStyle(.secondary)
        } else {
            Text("Change a score below to see your GPA update. All inputs are out of 100 and only affect this preview.")
                .foregroundStyle(.secondary)
        }
    }

    private func fillMenu(exam: Bool) -> some View {
        Menu {
            ForEach([70, 75, 80, 85, 90, 95, 100], id: \.self) { rate in
                Button("Set all to \(rate)%") {
                    focus = nil
                    if exam {
                        trial.exams = rate
                        trial.examInputs = [:]
                    } else {
                        trial.tasks = rate
                        trial.taskInputs = [:]
                    }
                }
            }
        } label: {
            Text(exam ? "Final / 100" : "Each task / 100")
        }.fixedSize()
    }

    @ViewBuilder private func scoreInput(_ model: RemainingCourse, exam: Bool) -> some View {
        if !(exam ? model.trialExams : model.trialTasks).isEmpty {
            let key: WritableKeyPath<GradeTrial, [String: String]> = exam ? \.examInputs : \.taskInputs
            let input = Binding<String>(get: { trial[keyPath: key][model.id] ?? "" },
                                        set: { trial[keyPath: key][model.id] = $0.isEmpty ? nil : $0 })
            let valid = trial.rate(model, exam: exam) != nil
            HStack {
                if !exam {
                    let count = model.trialTasks.count
                    Text(zh ? "\(count) 项" : (count == 1 ? "1 task" : "\(count) tasks"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                TextField(exam ? "Final / 100" : "Each task / 100", text: input,
                          prompt: Text(verbatim: String(exam ? trial.exams : trial.tasks)).foregroundColor(.secondary))
                    .focused($focus, equals: Field(id: model.id, exam: exam))
                    .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                    .frame(width: 72)
                    .accessibilityLabel(Text(verbatim: model.course.name + " ") + Text(exam ? "Final / 100" : "Each task / 100"))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(valid ? Color.clear : .orange))
            }
        } else {
            Text(verbatim: "—").foregroundStyle(.secondary)
        }
    }
}
