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
    private struct Field: Hashable {
        let id: String
        let exam: Bool
    }
    @FocusState private var focus: Field?

    var body: some View {
        let estimate = trial.gpa(models, prior: prior)
        let limit = GradeTrial(rate: 100).gpa(models, prior: prior)
        GradeForecast(current: current, forecast: estimate, target: target, limit: limit)
        Divider()
        HStack {
            if estimate == nil {
                Text("Check the highlighted scores. Use numbers from 0 to 100.").foregroundStyle(.orange)
            } else if let target, let limit, target > limit + 1e-10 {
                Text("Full marks on the remaining work would give you \(planGPA(limit)).").foregroundStyle(.orange)
            } else {
                hint
            }
            Spacer()
            Button("Start over") { focus = nil; trial = GradeTrial() }
            Button(zh ? "带入逐项试算" : "Apply to items", action: apply)
                .buttonStyle(GradeActionStyle())
                .disabled(estimate == nil || !models.contains(where: \.active))
                .help(zh ? "按各项满分换算并填入，可撤销。固定分数保持不变。" : "Convert rates to raw marks. Keeps pinned scores and allows undo.")
        }.frame(minHeight: 26)
        HStack(spacing: 8) {
            Text(zh ? "统一得分率" : "Set all to").fontWeight(.medium)
            ForEach([80, 85, 90, 95, 100], id: \.self) { value in
                let sample = GradeTrial(rate: value)
                let score = sample.gpa(models, prior: prior)
                let active = trial.taskInputs.isEmpty && trial.examInputs.isEmpty &&
                    trial.tasks == value && (trial.exams == value || !includeFinals)
                Button {
                    focus = nil
                    trial = sample
                } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: "\(value)%").fontWeight(.semibold)
                        if let score {
                            Text(verbatim: "→ \(planGPA(score))").font(.callout).foregroundStyle(active ? theme.primary : Color.secondary)
                        }
                    }
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .foregroundStyle(active ? theme.primary : Color.primary)
                    .background(theme.primary.opacity(active ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).gradeHover()
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .help("Replace all editable scores with \(value)%")
            }
        }.padding(4).padding(.leading, 10).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
        Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 9) {
            GridRow {
                Text("Subjects").frame(maxWidth: .infinity, alignment: .leading)
                fillMenu(exam: false)
                if includeFinals { fillMenu(exam: true) }
                Text("Estimated course grade")
                Text("Course points")
            }.gradeCaption()
            ForEach(models) { model in
                Divider().gridCellUnsizedAxes(.horizontal)
                let result = trial.forecast(model)
                GridRow {
                    Text(verbatim: model.course.name).font(.system(size: 14, weight: .medium)).lineLimit(2).help(model.course.name)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if model.active {
                        scoreInput(model, exam: false)
                    } else {
                        Text(model.locked ? "Locked" : "Held constant").foregroundStyle(.secondary)
                    }
                    if includeFinals { scoreInput(model, exam: true) }
                    HStack(spacing: 10) {
                        if let percent = result?.percent {
                            GradeBar(fraction: percent / 100).frame(width: 80)
                            Text(rateText(percent)).fontWeight(.semibold).frame(width: 67, alignment: .trailing)
                        } else { Text(verbatim: "—") }
                    }
                    pointsChange(model, projected: result?.points, tint: theme.primary).frame(width: 108, alignment: .trailing)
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
                }.buttonStyle(.borderless).foregroundStyle(theme.primary)
            }
        } else if let model = models.first(where: { $0.id == focus?.id }),
           let before = trial.forecast(model)?.points, !model.trialExams.isEmpty {
            Text("\(model.course.name) · Raising only the final cannot increase the current forecast of \(scoreText(before)) points.")
                .foregroundStyle(.secondary)
        } else {
            Text(zh ? "按百分制预览，带入后才会更新逐项试算。" : "Try percentages here. Apply to update your item estimates.")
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
