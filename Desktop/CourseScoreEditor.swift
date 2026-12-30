import SwiftUI

struct CourseScoreEditor: View {
    @Environment(\.deskTheme) private var theme
    let model: RemainingCourse
    let row: ScorePlan.Row?
    @Binding var goal: GoalSettings
    let reset: () -> Void
    var showCourseControls = true
    @State private var title = ""
    @State private var maximum = "100"
    @State private var category = ""
    @Environment(\.locale) private var locale
    private var zh: Bool { locale.identifier.hasPrefix("zh") }
    private var settings: RemainingSettings { goal.remaining?[model.id] ?? .init() }

    private func edit(_ update: (inout RemainingSettings) -> Void) {
        var value = settings
        update(&value)
        goal.setSettings(value, for: model.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showCourseControls {
                HStack {
                    Text(zh ? "总评至少" : "Grade floor")
                    TextField("0–100", text: Binding(get: { settings.floor ?? "" }, set: { text in
                        edit { $0.floor = text.isEmpty ? nil : text }
                    })).frame(width: 64)
                    Text("%")
                    if !settings.validFloor { Text(zh ? "请输入 0–100" : "Enter 0–100").foregroundStyle(.orange) }
                    if let next = model.forecast()?.nextTier {
                        Text((zh ? "下一档 " : "Next tier ") + rateText(next.minimum) + " → " + scoreText(next.points + model.course.bonus))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text((zh ? "学分 " : "Credits ") + scoreText(model.course.credits ?? 0) + (model.course.assumedCredit ? (zh ? "（暂定）" : " (assumed)") : ""))
                    Toggle("Keep this grade unchanged", isOn: Binding(get: { model.locked }, set: { value in
                        if value { goal.lockedCourses.insert(model.id) } else { goal.lockedCourses.remove(model.id) }
                    }))
                    Button("Reset course", action: reset)
                }
            }
            if model.locked {
                Text("Unlock to recalculate this course.")
            } else if !model.valid {
                Text("Insufficient category data or archived grade. Keeping current points.")
            } else {
                Text(zh ? "按原满分填，留空沿用均分。手填后自动固定，点锁可解除，取消勾选则不计入。" :
                     "Use raw marks. Blanks follow the average. Typing pins a mark. Unlock to adjust or uncheck to exclude.")
                    .font(.callout).foregroundStyle(.secondary)
                if settings.taskRate != nil {
                    Button(zh ? "取消目标反推的平时得分率" : "Clear target coursework rate") { edit { $0.taskRate = nil } }
                }
                ForEach(model.groups.filter { !$0.items.isEmpty }) { group in
                    Divider()
                    HStack {
                        Text(group.id + " · " + rateText(group.weight)).fontWeight(.semibold).foregroundStyle(theme.primary)
                        if let score = group.score {
                            Text((zh ? "均分 " : "Average ") + rateText(score)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if group.estimated { Text("Estimated count").foregroundStyle(.orange) }
                        if group.count > 0 {
                            Stepper("Already scored \(group.count)", value: Binding(get: { group.count }, set: { n in
                                edit { $0.counts[group.id] = n }
                            }), in: 1...1_000_000)
                            if settings.counts[group.id] != nil {
                                Button(zh ? "自动" : "Auto") { edit { $0.counts[group.id] = nil } }
                            }
                        }
                    }
                    ForEach(group.items) { item in itemLine(item) }
                }
                if goal.options.includeFinals && model.hasExam {
                    Divider()
                    HStack {
                        Text((zh ? "考试类别 " : "Exam category ") + rateText(model.examCategoryWeight)).fontWeight(.semibold).foregroundStyle(theme.primary)
                        Spacer()
                        if model.combinedExam {
                            Stepper((zh ? "其中期末占 " : "Final share ") + "\(settings.examShare)%",
                                    value: Binding(get: { settings.examShare }, set: { n in edit { $0.examShare = n } }), in: 0...100)
                            Slider(value: Binding(get: { Double(settings.examShare) }, set: { n in edit { $0.examShare = Int(n) } }),
                                   in: 0...100, step: 1).frame(width: 124)
                        }
                        Text((zh ? "实际计入 " : "Effective ") + rateText(model.examWeight * 100)).foregroundStyle(.secondary)
                    }
                    ForEach(model.finals) { item in itemLine(item) }
                }
                if !model.unmatched.isEmpty {
                    Divider()
                    ForEach(model.unmatched) { item in
                        HStack {
                            Text((zh ? "未计入 · " : "Excluded · ") + item.title).foregroundStyle(.orange).lineLimit(2)
                            Spacer()
                            if item.maximum > 0 { assign(item) }
                            removeAdded(item)
                        }
                    }
                }
                if !model.groups.isEmpty { Divider(); addItem }
            }
        }.textFieldStyle(.roundedBorder).monospacedDigit().gradeInset()
    }

    private func itemLine(_ item: RemainingItem) -> some View {
        let synthetic = item.id == RemainingCourse.finalID
        let name = synthetic ? (zh ? "期末考试（预设）" : "Final exam (estimated)") : item.title
        let input = model.inputs.first { $0.id == item.id }
        return HStack(spacing: 9) {
            Toggle(isOn: Binding(get: { !settings.omitted.contains(item.id) }, set: { include in
                edit { if include { $0.omitted.remove(item.id) } else { $0.omitted.insert(item.id) } }
            })) { Text(name).lineLimit(2).help(name) }
            if !synthetic && input?.exam != true && !model.groups.isEmpty { assign(item) }
            removeAdded(item)
            Spacer()
            if let input {
                if !input.valid { Text(zh ? "分数超出范围" : "Invalid score").foregroundStyle(.orange) }
                Text(rateText(input.share * 100)).foregroundStyle(.secondary).help(zh ? "本项占课程总评" : "Share of course grade")
                TextField(input.valid ? scoreText(input.score) : "—", text: Binding(
                    get: { settings.scores?[item.id] ?? "" },
                    set: { value in edit { $0.setScore(value, id: item.id, pin: true) } }
                )).frame(width: 76).multilineTextAlignment(.trailing).accessibilityLabel(name)
                Text("/ " + scoreText(item.maximum)).frame(width: 60, alignment: .leading)
                Button {
                    let raw = settings.scores?[item.id] ?? String(input.score)
                    edit { $0.setScore(raw, id: item.id, pin: !input.pinned) }
                } label: {
                    Image(systemName: input.pinned ? "lock.fill" : "lock.open").foregroundStyle(input.pinned ? theme.primary : Color.secondary).frame(width: 24, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).help(input.pinned ? (zh ? "允许调整" : "Allow changes") : (zh ? "固定分数" : "Pin score"))
                if let change = row?.changes[item.id] {
                    Text((zh ? "建议 " : "Aim for ") + scoreText(change)).foregroundStyle(theme.primary).fontWeight(.medium)
                }
            }
        }
    }

    private func assign(_ item: RemainingItem) -> some View {
        Menu {
            Button(zh ? "自动匹配" : "Automatic") { edit { $0.categories?[item.id] = nil } }
            ForEach(model.groups) { group in
                Button(group.id) {
                    edit { value in
                        var map = value.categories ?? [:]
                        map[item.id] = group.id
                        value.categories = map
                    }
                }
            }
        } label: {
            Text(settings.categories?[item.id] != nil ? (zh ? "已指定" : "Assigned") :
                 item.project == nil ? (zh ? "选类别" : "Category") : (zh ? "换类别" : "Reassign"))
        }.fixedSize()
    }

    @ViewBuilder private func removeAdded(_ item: RemainingItem) -> some View {
        if settings.added?.contains(where: { $0.id == item.id }) == true {
            Button(zh ? "移除模拟项" : "Remove mock") {
                edit {
                    $0.added?.removeAll { $0.id == item.id }
                    $0.setScore("", id: item.id, pin: false)
                    $0.omitted.remove(item.id)
                    $0.categories?[item.id] = nil
                }
            }.buttonStyle(.borderless).foregroundStyle(theme.primary)
        }
    }

    private var addItem: some View {
        let group = model.groups.contains { $0.id == category } ? category : model.groups.first?.id ?? ""
        let max = GradePoints.number(maximum) ?? 0
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack {
            Text(zh ? "模拟新项目" : "Add scenario item").fontWeight(.medium)
            Picker(zh ? "类别" : "Category", selection: Binding(get: { group }, set: { category = $0 })) {
                ForEach(model.groups) { group in Text(group.id).tag(group.id) }
            }.labelsHidden().frame(maxWidth: 190)
            TextField(zh ? "例如 下次小测" : "e.g. Next quiz", text: $title)
            Text(zh ? "满分" : "Out of")
            TextField("100", text: $maximum).frame(width: 65)
            Button(zh ? "添加" : "Add") {
                let item = RemainingItem(id: UUID().uuidString, course: model.id, title: name, category: group, maximum: max, project: group)
                edit {
                    $0.added = ($0.added ?? []) + [item]
                    var map = $0.categories ?? [:]
                    map[item.id] = group
                    $0.categories = map
                }
                title = ""
            }.buttonStyle(GradeActionStyle()).disabled(max <= 0 || group.isEmpty || name.isEmpty)
        }
    }
}
