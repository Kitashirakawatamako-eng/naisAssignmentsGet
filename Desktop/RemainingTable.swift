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
    let reverse: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var expanded: String?
    @State private var showActions = false
    @State private var batch = false
    @State private var taskRate = "90"
    @State private var examRate = "90"
    @State private var comparing = false
    @State private var name = ""
    @Binding var undo: GoalSettings?
    @Environment(\.locale) private var locale
    private var zh: Bool { locale.identifier.hasPrefix("zh") }

    var body: some View {
        let missing = models.map(\.course).filter { $0.credits == nil || $0.points == nil }
        let plan = ScorePlan(models, goal: goal)
        VStack(alignment: .leading, spacing: 14) {
            if !fullSnapshot {
                Label("Sync semester grades to load all ungraded tasks.", systemImage: "arrow.triangle.2.circlepath")
                    .foregroundStyle(.orange)
            }
            if models.isEmpty {
                Text("No included GPA courses.")
            } else {
                metrics(plan)
                Divider()
                controls
                if !missing.isEmpty {
                    Text("Missing grades or invalid credits: \(missing.map(\.name).joined(separator: ", "))").foregroundStyle(.orange)
                } else if goal.prior == nil {
                    Text("Enter the previous GPA and positive completed credits on the same scale.").foregroundStyle(.orange)
                } else if let plan {
                    if !plan.actions.isEmpty || !plan.achieved || goal.options.goal == .courses || goal.options.strategy == .minimum {
                        guidance(plan)
                    }
                } else {
                    let errors = models.filter { $0.forecast() == nil || !$0.settings.validFloor }.map(\.course.name)
                    Text(errors.isEmpty ? (zh ? "请检查目标或提升幅度。" : "Check the target or increase.")
                         : (zh ? "请检查分数或总评底线  " : "Check scores or floors  ") + errors.joined(separator: "、"))
                        .foregroundStyle(.orange)
                }
                tools
                if batch { batchControls.gradeInset() }
                if comparing { comparison }
                courses(plan)
                Text(zh ? "未填分数按类别均分预估，缺少均分时参考课程总评。同类项目按得分率等权计算。试算只保存在当前账号和学期，不修改校宝成绩。"
                     : "Blank scores use the category average or course grade. Each item counts equally within its category. Estimates stay with this account and term and never change school grades.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.monospacedDigit()
    }

    private func metrics(_ plan: ScorePlan?) -> some View {
        let prior = goal.prior
        let projected = models.compactMap { $0.forecast() }
        let forecast = projected.count == models.count ? prior.flatMap { GoalCourse.total(projected, prior: $0)?.average } : nil
        let current = prior.flatMap { GoalCourse.total(models.map(\.course), prior: $0)?.average }
        return GradeForecast(current: current, forecast: forecast,
                             target: goal.options.goal == .courses ? nil : plan?.target,
                             limit: plan?.reachable, recommended: plan?.actions.isEmpty == false ? plan?.projection : nil)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Picker(zh ? "目标" : "Goal", selection: $goal.options.goal) {
                Text(zh ? "保住当前" : "Maintain GPA").tag(PlanOptions.Goal.hold)
                Text(zh ? "指定 GPA" : "Target GPA").tag(PlanOptions.Goal.custom)
                Text(zh ? "提升 GPA" : "Increase by").tag(PlanOptions.Goal.gain)
                Text(zh ? "冲可达上限" : "Maximize").tag(PlanOptions.Goal.best)
                Text(zh ? "只看各科底线" : "Course floors").tag(PlanOptions.Goal.courses)
            }.fixedSize()
            if goal.options.goal == .custom {
                TextField("GPA", text: $goal.target).frame(width: 68)
            } else if goal.options.goal == .gain {
                Text("+")
                TextField("0.10", text: $goal.options.gain).frame(width: 62)
            }
            Spacer()
            Picker(zh ? "可调整" : "Adjust", selection: $goal.options.scope) {
                Text(zh ? "全部项目" : "All items").tag(PlanOptions.Scope.all)
                Text(zh ? "仅平时" : "Coursework").tag(PlanOptions.Scope.tasks)
                if goal.options.includeFinals {
                    Text(zh ? "仅期末" : "Finals").tag(PlanOptions.Scope.exams)
                }
            }.fixedSize().disabled(!goal.options.includeFinals)
            Picker(zh ? "策略" : "Strategy", selection: $goal.options.strategy) {
                Text(zh ? "尽量少改几项" : "Fewest edits").tag(PlanOptions.Strategy.fewest)
                Text(zh ? "分摊提分压力" : "Balanced").tag(PlanOptions.Strategy.balanced)
                Text(zh ? "测算最低要求" : "Minimum scores").tag(PlanOptions.Strategy.minimum)
            }.fixedSize()
        }.textFieldStyle(.roundedBorder).padding(.vertical, 2)
    }

    private func guidance(_ plan: ScorePlan) -> some View {
        let actions = plan.actions
        let blocked = plan.rows.filter(\.blocked).map(\.before.name).joined(separator: "、")
        let gap = plan.target - plan.reachable
        let target = goal.options.goal == .courses ? (zh ? "各科总评底线" : "Course floors") :
            (zh ? "目标 " : "Goal ") + planGPA(plan.target)
        let minimum = goal.options.strategy == .minimum
        let count = actions.reduce(0) { $0 + $1.changes.count }
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Image(systemName: plan.achieved ? "scope" : "exclamationmark.triangle")
                    .foregroundStyle(plan.achieved ? theme.primary : Color.orange)
                Text(target).font(.headline)
                if gap > 1e-10 {
                    Text((zh ? "即使可调项全满分，仍差 " : "Even perfect scores fall short by ") + planGPA(gap))
                        .foregroundStyle(.orange)
                } else if actions.isEmpty && plan.achieved {
                    Text(zh ? "按当前预估即可达到" : "Already covered by the forecast")
                } else if !actions.isEmpty {
                    Text(zh ? "建议调整 \(actions.count) 门课的 \(count) 项分数" : "\(count) changes across \(actions.count) courses")
                }
                Spacer()
                if !actions.isEmpty {
                    Button(zh ? "采用建议" : "Apply changes") {
                        undo = goal
                        plan.apply(to: &goal)
                    }.buttonStyle(GradeActionStyle())
                }
            }
            if gap > 1e-10 {
                DisclosureGroup(zh ? "哪些课限制了上限？" : "What limits the forecast?") {
                    ForEach(plan.limits, id: \.id) { limit in
                        HStack {
                            Text(limit.name)
                            Spacer()
                            Text((zh ? "可达 " : "Reachable ") + scoreText(limit.points ?? 0) +
                                 (zh ? "  /  理论 " : "  /  Theoretical ") + scoreText(limit.maximumPoints ?? 0))
                        }
                    }
                    if plan.limits.isEmpty {
                        Text(zh ? "已到各科换算表或累计学分允许的上限。" : "At the limit of course scales or prior credits.")
                    }
                }
            }
            if !blocked.isEmpty {
                Text((zh ? "无法保住底线或原档位  " : "Unreachable floor or tier  ") + blocked).foregroundStyle(.orange)
            }
            if goal.options.goal == .courses && !models.contains(where: { GradePoints.number($0.settings.floor) != nil }) {
                Text(zh ? "展开课程填写总评底线，例如 90 表示这门课总评至少 90%。" : "Expand a course to set its minimum grade, such as 90%.")
            } else if minimum {
                Text(zh ? "按可调项共同的最低得分率推算，可能低于预估。请把整组分数一起看，整分计分时向上取整。" :
                     "Minimum mode can lower estimates. Use these scores together and round up for whole marks.")
            } else if actions.isEmpty {
                Text(zh ? "手填分数会自动固定。" : "Typed scores are pinned automatically.")
            }
            ForEach(Array(actions.prefix(showActions ? actions.count : 2))) { row in
                HStack(alignment: .firstTextBaseline) {
                    Text(row.before.name).fontWeight(.medium).frame(width: 154, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(row.actions.prefix(showActions ? row.actions.count : 2))) { input in
                            let title = input.id == RemainingCourse.finalID ? (zh ? "期末考试" : "Final exam") : input.item.title
                            let change = scoreText(input.score) + " → " + scoreText(row.changes[input.id] ?? input.score)
                            HStack {
                                Text(title).lineLimit(2).help(title)
                                Spacer()
                                Text(change + " / " + scoreText(input.item.maximum)).fontWeight(.medium).fixedSize()
                            }
                        }
                    }
                    Text((zh ? "绩点 " : "Pts ") + scoreText(row.before.points ?? 0) + " → " + scoreText(row.after.points ?? 0))
                        .frame(width: 137, alignment: .trailing)
                }
            }
            if actions.count > 2 || actions.contains(where: { $0.changes.count > 2 }) {
                Button(showActions ? (zh ? "收起建议" : "Show less") : (zh ? "查看全部 \(count) 项" : "Show all \(count) items")) {
                    showActions.toggle()
                }.buttonStyle(.borderless).foregroundStyle(theme.primary)
            }
        }.gradeInset()
    }

    private var tools: some View {
        HStack {
            Text(zh ? "各科明细" : "Course estimates").gradeHeading()
            let inputs = models.flatMap(\.inputs)
            let count = inputs.filter { !$0.exam }.count
            let finals = inputs.count - count
            let unknown = models.flatMap(\.unmatched).count
            Text(zh ? "平时 \(count) 项 · 期末 \(finals) 项" : "\(count) coursework · \(finals) finals").foregroundStyle(.secondary)
            if unknown > 0 {
                Text(zh ? "\(unknown) 项未归类" : "\(unknown) unmatched").foregroundStyle(.orange)
            }
            Spacer()
            if undo != nil {
                Button(zh ? "撤销" : "Undo") {
                    if let undo { goal = undo }
                    undo = nil
                }
            }
            Button {
                batch.toggle()
                if batch { comparing = false }
            } label: {
                Label(zh ? "批量预估" : "Set estimates", systemImage: "square.and.pencil")
            }.tint(batch ? theme.primary : nil)
            Button {
                comparing.toggle()
                if comparing { batch = false }
            } label: {
                let count = goal.plans?.count ?? 0
                Label((zh ? "保存与对比" : "Save & compare") + (count > 0 ? " (\(count))" : ""), systemImage: "square.stack")
            }.tint(comparing ? theme.primary : nil)
        }
    }

    private var batchControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(zh ? "平时" : "Coursework")
                TextField("0–100", text: $taskRate).frame(width: 63)
                Text("%")
                if goal.options.includeFinals {
                    Text(zh ? "期末" : "Finals")
                    TextField("0–100", text: $examRate).frame(width: 63)
                    Text("%")
                }
                Button(zh ? "填入" : "Apply") {
                    undo = goal
                    goal.fill(models, tasks: GradePoints.number(taskRate),
                              exams: goal.options.includeFinals ? GradePoints.number(examRate) : nil)
                }.disabled(!validRates)
                Button(zh ? "跟随均分" : "Use averages") {
                    undo = goal
                    goal.fill(models, tasks: nil, exams: nil, reset: true)
                }
                Spacer()
                Button(zh ? "清空当前试算" : "Clear draft") {
                    undo = goal
                    goal.remaining = nil
                    goal.lockedCourses = []
                    goal.protectTiers = false
                }
            }.textFieldStyle(.roundedBorder)
            Text(zh ? "填入 0–100 的得分率，留空不改。批量填入或跟随均分会跳过已固定项。" :
                 "Enter rates from 0 to 100. Blank fields stay unchanged. Pinned scores are skipped.")
                .foregroundStyle(.secondary)
        }
    }

    private var validRates: Bool {
        let rates = (goal.options.includeFinals ? [taskRate, examRate] : [taskRate]).filter { !$0.isEmpty }
        return !rates.isEmpty && rates.allSatisfy { (GradePoints.number($0) ?? 101) <= 100 }
    }

    private var comparison: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                TextField(zh ? "方案名，例如「数学测验失手」" : "Scenario name", text: $name).frame(width: 235).textFieldStyle(.roundedBorder)
                Button(zh ? "保存当前预估" : "Save forecast") {
                    undo = goal
                    goal.plans = [SavedPlan(goal, name: name)] + (goal.plans ?? [])
                    name = ""
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
                Text(zh ? "按最新成绩、学分和当前学期或累计口径重算" : "Recomputed with current grades, credits and period")
                    .foregroundStyle(.secondary)
            }
            ForEach(goal.plans ?? []) { saved in
                HStack {
                    Text(saved.name)
                    Text(saved.options.includeFinals ? (zh ? "含期末" : "With finals") : (zh ? "只算平时" : "Coursework"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(goal.prior.flatMap { saved.forecast(models, prior: $0) }.map(planGPA) ?? "—").fontWeight(.semibold)
                    Button(zh ? "载入" : "Load") { undo = goal; saved.restore(into: &goal) }
                    Button(zh ? "删除" : "Delete") { undo = goal; goal.plans?.removeAll { $0.id == saved.id } }
                }
            }
        }.gradeInset()
    }

    private func courses(_ plan: ScorePlan?) -> some View {
        let suggested = plan?.actions.isEmpty == false
        return VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text(zh ? "课程 · 展开填分" : "Course · expand to edit").frame(maxWidth: .infinity, alignment: .leading)
                Text(zh ? "计入项" : "Items").frame(width: 58)
                Text(zh ? "当前总评" : "Current").frame(width: 82, alignment: .trailing)
                Text(zh ? "预计总评" : "Forecast").frame(width: 172, alignment: .trailing)
                Text(zh ? "课程绩点" : "Course points").frame(width: 106, alignment: .trailing)
                if suggested { Text(zh ? "建议总评 / 绩点" : "Plan grade / pts").frame(width: 124, alignment: .trailing) }
                Color.clear.frame(width: 90, height: 1)
            }
            .gradeCaption().padding(.horizontal, 10).padding(.vertical, 9)
            .background(Color.primary.opacity(0.037), in: RoundedRectangle(cornerRadius: 5))
            ForEach(models) { model in
                let row = plan?.rows.first { $0.id == model.id }
                let estimate = model.forecast()
                let open = expanded == model.id
                HStack(spacing: 14) {
                    Button {
                        withAnimation(reduced ? nil : .easeOut(duration: 0.16)) {
                            expanded = open ? nil : model.id
                        }
                    } label: {
                        HStack(spacing: 14) {
                            HStack(spacing: 10) {
                                Image(systemName: "chevron.right").font(.caption.weight(.bold))
                                    .rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(.secondary)
                                Text(model.course.name).lineLimit(2).font(.system(size: 14, weight: .medium)).help(model.course.name)
                                if !model.unmatched.isEmpty || !model.settings.validFloor || estimate == nil || row?.blocked == true {
                                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Text(model.locked || !model.valid ? (zh ? "沿用" : "Held") : String(model.inputs.count))
                                .foregroundStyle(.secondary).frame(width: 58)
                            Text(model.course.percent.map(rateText) ?? "—").foregroundStyle(.secondary)
                                .frame(width: 82, alignment: .trailing)
                            HStack(spacing: 10) {
                                if let percent = estimate?.percent {
                                    GradeBar(fraction: percent / 100, previous: model.course.percent.flatMap {
                                        abs(percent - $0) >= 0.01 ? $0 / 100 : nil
                                    })
                                    Text(rateText(percent)).fontWeight(.semibold).frame(width: 67, alignment: .trailing)
                                } else { Text(verbatim: "—") }
                            }.frame(width: 172, alignment: .trailing)
                            pointsChange(model, projected: estimate?.points, tint: theme.primary)
                                .frame(width: 106, alignment: .trailing)
                            if suggested {
                                Text(row.map { $0.changes.isEmpty ? "—" : ($0.after.percent.map(rateText) ?? "—") + " / " + scoreText($0.after.points ?? 0) } ?? "—")
                                    .frame(width: 124, alignment: .trailing).foregroundStyle(theme.primary)
                            }
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Button { reverse(model.id) } label: {
                        HStack(spacing: 5) {
                            Text(zh ? "单科反推" : "Solve")
                            Image(systemName: "arrow.up.right").font(.caption)
                        }.foregroundStyle(theme.primary).padding(.vertical, 7).contentShape(Rectangle())
                    }.buttonStyle(.plain).frame(width: 90, alignment: .trailing)
                }
                .padding(.horizontal, 10)
                .background(theme.primary.opacity(open ? 0.055 : 0))
                .gradeHover()
                if open {
                    CourseScoreEditor(model: model, row: row, goal: $goal, reset: {
                        undo = goal
                        goal.setSettings(.init(), for: model.id)
                        goal.lockedCourses.remove(model.id)
                    }).id(model.id).padding(.bottom, 8)
                }
                Divider()
            }
        }
    }
}
