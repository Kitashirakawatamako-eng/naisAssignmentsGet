import SwiftUI

struct CourseCalculator: View {
    @Environment(\.deskTheme) private var theme
    let name: String
    let entry: GoalCourse?
    let model: RemainingCourse?
    let data: CourseGrades
    let initialTarget: Double?
    let fullSnapshot: Bool
    @Binding var goal: GoalSettings
    let editRules, showOverview: () -> Void
    var semester: [GoalCourse] = []

    private enum Aim: Hashable { case grade, points(Double) }
    private enum Source: Hashable { case item(String), all, next }
    @State private var aim: Aim?
    @State private var custom: String?
    @State private var source: Source?
    @State private var category: String?
    @State private var maxText = "100"
    @State private var history = ""
    @State private var repetitions = 2
    @State private var expected = ""
    @State private var showDetails = false
    @Environment(\.locale) private var locale
    private var zh: Bool { locale.identifier.hasPrefix("zh") }

    private var tiers: [Double] {
        guard let entry, let scale = entry.scale else { return [] }
        return Set(scale.steps.filter { $0.minimum <= 100 }.map { $0.points + entry.bonus }).sorted()
    }
    private var current: Double? { entry?.percent ?? data.percent() }
    private var selectedAim: Aim {
        if let aim { return aim }
        if initialTarget != nil || model?.settings.floor != nil { return .grade }
        if let points = entry?.points, let next = tiers.first(where: { $0 > points }) { return .points(next) }
        if let points = entry?.points, tiers.contains(points) { return .points(points) }
        return .grade
    }
    private var gradeText: String {
        if let custom { return custom }
        if let initialTarget { return scoreText(initialTarget, digits: 6) }
        return model?.settings.floor ?? scoreText(current ?? 90, digits: 4)
    }
    private var target: CourseTarget? {
        switch selectedAim {
        case .points(let value): return .points(value)
        case .grade:
            guard let value = GradePoints.number(gradeText), value <= 100 else { return nil }
            return .percent(value)
        }
    }
    private var available: [ScoreInput] {
        (model?.inputs ?? []).filter { !$0.pinned }.sorted { $0.share > $1.share }
    }
    private var selected: Source {
        if let source {
            switch source {
            case .item(let id) where available.contains(where: { $0.id == id }): return source
            case .all where available.count > 1: return source
            case .next: return source
            default: break
            }
        }
        if let exam = available.first(where: \.exam) { return .item(exam.id) }
        if available.count > 1 { return .all }
        return available.first.map { .item($0.id) } ?? .next
    }
    private func title(_ input: ScoreInput) -> String {
        input.id == RemainingCourse.finalID ? (zh ? "期末考试" : "Final exam") : input.item.title
    }
    private var groups: [String] {
        (data.weights ?? [:]).filter { $0.value > 0 }.keys.sorted()
    }
    private var group: String {
        if let category, groups.contains(category) { return category }
        return groups.first { !data.needsItemCount(in: $0) } ?? groups.first ?? CourseGrades.totalGroup
    }
    private var assumedCount: Int? {
        guard data.needsItemCount(in: group) else { return nil }
        if !history.isEmpty { return Int(history).flatMap { (1...1_000_000).contains($0) ? $0 : nil } }
        return model?.groups.first { $0.id == group && $0.count > 0 }?.count
    }
    private var baseline: CourseGrades {
        guard let assumedCount else { return data }
        return data.withCounts([group: String(assumedCount)])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                Text(name).font(.system(size: 21, weight: .semibold))
                Spacer(minLength: 0)
                if let current {
                    Text(zh ? "当前总评" : "Grade").gradeCaption()
                    GradeNumber(text: rateText(current), size: 21)
                }
                if let points = entry?.points {
                    Text(zh ? "绩点" : "Points").gradeCaption()
                    GradeNumber(text: planGPA(points), size: 21)
                }
            }
            Divider()
            aimRow
            if model?.locked == true {
                Text(zh ? "这门课已固定，解除后可以用待评分项目反推。" : "Unlock this course to use its pending items.")
                Button(zh ? "解除课程固定" : "Unlock course") {
                    if let model { goal.lockedCourses.remove(model.id) }
                }
            } else {
                sourceRow
                if let model, model.inputs.contains(where: \.pinned) {
                    Text(zh ? "已固定的项目不参与反推。要换算其中一项，请在下方点锁图标解除固定。" :
                         "Pinned items stay fixed. Unlock an item below to solve for it.").foregroundStyle(.secondary)
                }
                if selected == .next { nextFields }
                if let target {
                    if selected == .next { nextAnswer(target) }
                    else if let model { scheduledAnswer(model, target) }
                } else {
                    Text(zh ? "目标总评应在 0 到 100 之间。" : "Enter a grade from 0 to 100.").foregroundStyle(.orange)
                }
                if let model, model.valid {
                    if !fullSnapshot {
                        Text(zh ? "同步学期成绩后可以核对完整待评分列表。" : "Sync semester grades to check all pending work.").foregroundStyle(.orange)
                    }
                    if model.hasExam && !goal.options.includeFinals {
                        HStack {
                            Text(zh ? "当前只算平时，期末未计入。" : "Coursework only. The final is excluded.")
                            Button(zh ? "计入期末" : "Include finals") {
                                goal.options.includeFinals = true
                                source = nil
                            }
                        }
                    }
                    if !model.inputs.isEmpty || !model.groups.isEmpty {
                        Divider()
                        DisclosureGroup(zh ? "调整其他预估、固定分数和考试权重" : "Edit estimates, pinned marks and exam weights", isExpanded: $showDetails) {
                            CourseScoreEditor(model: model, row: nil, goal: $goal, reset: {
                                goal.setSettings(.init(), for: model.id)
                            }, showCourseControls: false).padding(.top, 8)
                        }
                    }
                }
            }
        }.textFieldStyle(.roundedBorder).monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var aimRow: some View {
        HStack(spacing: 10) {
            Text(zh ? "我想达到" : "I want").fontWeight(.medium).frame(width: 85, alignment: .leading)
            if !tiers.isEmpty {
                Picker(zh ? "目标" : "Goal", selection: Binding(get: { selectedAim }, set: { aim = $0 })) {
                    ForEach(tiers.reversed(), id: \.self) { points in
                        Text(tierName(points)).tag(Aim.points(points))
                    }
                    Text(zh ? "自定总评" : "Custom grade").tag(Aim.grade)
                }.labelsHidden().fixedSize()
            }
            if selectedAim == .grade {
                TextField("0–100", text: Binding(get: { gradeText }, set: { custom = $0 }))
                    .frame(width: 72).accessibilityLabel(zh ? "目标总评" : "Target grade")
                Text("%")
            }
            Spacer()
            if let points = entry?.points, tiers.contains(points) {
                Button(zh ? "保住当前绩点" : "Keep my points") { aim = .points(points) }
            }
            if let current {
                Button("Maintain Current Grade") { aim = .grade; custom = String(current) }
            }
        }
    }

    private func tierName(_ points: Double) -> String {
        let label = (zh ? "绩点 " : "Points ") + planGPA(points)
        if points == entry?.points { return label + (zh ? "（当前）" : " (current)") }
        if let entry, let next = entry.nextTier, points == next.points + entry.bonus {
            return label + (zh ? "（下一档）" : " (next)")
        }
        return label
    }

    private var sourceRow: some View {
        HStack(spacing: 10) {
            Text(zh ? "要算哪项" : "Solve for").fontWeight(.medium).frame(width: 85, alignment: .leading)
            if !available.isEmpty {
                Picker(zh ? "项目" : "Item", selection: Binding(get: { selected }, set: { source = $0 })) {
                    ForEach(available.filter(\.exam)) { item in Text(title(item)).tag(Source.item(item.id)) }
                    if available.count > 1 {
                        Text(zh ? "剩余 \(available.count) 项一起算" : "All \(available.count) remaining items").tag(Source.all)
                    }
                    Text(zh ? "下一次新任务" : "A new assignment").tag(Source.next)
                    if available.contains(where: { !$0.exam }) {
                        Divider()
                        ForEach(available.filter { !$0.exam }) { item in
                            Text(title(item) + "  / " + scoreText(item.item.maximum)).tag(Source.item(item.id))
                        }
                    }
                }.labelsHidden().frame(maxWidth: 355, alignment: .leading)
            } else {
                Text(zh ? "下一次新任务" : "A new assignment")
            }
            Spacer()
        }
    }

    @ViewBuilder private func scheduledAnswer(_ model: RemainingCourse, _ target: CourseTarget) -> some View {
        let id: String? = { if case .item(let id) = selected { return id }; return nil }()
        let single = model.inputs.first { $0.id == id }
        if let answer = CourseRequirement(target: target, model: model, selected: id) {
            let label = single.map(title) ?? (zh ? "剩余各项按相同得分率计算" : "Common rate across remaining items")
            result(answer, label: label, rate: single == nil)
            if answer.needed == nil, single != nil, available.count > 1,
               let combined = CourseRequirement(target: target, model: model) {
                if let rate = combined.needed {
                    Button(zh ? "其他项目也能调整？按 \(rateText(rate)) 一起算" : "Try all remaining items at \(rateText(rate))") { source = .all }
                } else {
                    Text((zh ? "所有可调项都拿满分，总评最高 " : "Perfect scores across all adjustable items give ") + rateText(combined.ceiling))
                }
            }
            if let single {
                let others = model.inputs.count - 1
                Text(zh ? "这一项占总评 \(rateText(single.share * 100))。其余 \(others) 项按当前预估计算，未填的参考类别均分或本课总评。"
                     : "Worth \(rateText(single.share * 100)) of the course. The other \(others) items use your estimates or the category or course average.")
                    .foregroundStyle(.secondary)
            } else if answer.needed != nil {
                ForEach(available) { item in
                    HStack {
                        Text(title(item)).lineLimit(2)
                        Spacer()
                        Text(scoreText(answer.scores[item.id] ?? 0) + " / " + scoreText(item.item.maximum)).fontWeight(.medium)
                    }
                }
            }
            if !answer.scores.isEmpty {
                Button(zh ? "把分数填入 GPA 试算" : "Use these marks in GPA forecast") {
                    var draft = model.settings
                    for (id, score) in answer.scores { draft.setScore(String(score), id: id, pin: false) }
                    goal.setSettings(draft, for: model.id)
                    showOverview()
                }.buttonStyle(GradeActionStyle())
            }
            let estimated = model.groups.filter { $0.estimated && $0.items.contains { !model.settings.omitted.contains($0.id) } }
            if !estimated.isEmpty {
                Text((zh ? "以下类别的已计分次数为估计值，可在下方修正。 " : "Estimated past counts, editable below. ") +
                     estimated.map { "\($0.id) × \($0.count)" }.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
            }
            if !model.unmatched.isEmpty {
                Text(zh ? "\(model.unmatched.count) 项未归类，暂不计入。" : "\(model.unmatched.count) unmatched items excluded.").foregroundStyle(.orange)
            }
        } else {
            Text(zh ? "请在下方检查分数是否超出满分，或缺少绩点换算规则。" : "Check the item scores and grade scale.").foregroundStyle(.orange)
        }
    }

    private func result(_ answer: CourseRequirement, label: String, rate: Bool) -> some View {
        let points = entry?.replacingPercent(answer.result)?.points
        return VStack(alignment: .leading, spacing: 12) {
            Divider()
            Text(label).gradeHeading().lineLimit(2)
            HStack(alignment: .center, spacing: 24) {
                VStack(alignment: .leading, spacing: 5) {
                    if let needed = answer.needed {
                        Text(zh ? "至少需要" : "Minimum score").gradeCaption()
                        GradeNumber(text: rate ? rateText(needed) : scoreText(needed) + " / " + scoreText(answer.maximum), size: 36)
                            .foregroundStyle(theme.primary)
                    } else {
                        Text(zh ? "满分仍不足" : "Full marks fall short").font(.title2.weight(.semibold)).foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 5) {
                    Text(answer.needed == nil ? (zh ? "最高总评" : "Best grade") : (zh ? "预计总评" : "Course grade")).gradeCaption()
                    GradeNumber(text: rateText(answer.result))
                }
                if let points {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(zh ? "课程绩点" : "Course points").gradeCaption()
                        GradeNumber(text: planGPA(points))
                    }
                }
            }
            if let needed = answer.needed, answer.maximum > 0 {
                GradeBar(fraction: needed / (rate ? 100 : answer.maximum))
            }
            if let needed = answer.needed, !rate && needed != ceil(needed) && ceil(needed) <= answer.maximum {
                Text(zh ? "按整数计分时至少需要 \(scoreText(ceil(needed))) 分。" : "For whole marks, aim for \(scoreText(ceil(needed))).")
                    .fontWeight(.medium)
            }
            if let points, let scale = entry?.scale, let bonus = entry?.bonus, let minimum = scale.minimumPercent(for: points - bonus),
               minimum > answer.result + 1e-9 {
                Text(zh ? "校宝按一位小数换算" : "Rounded to one decimal").gradeCaption()
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var nextFields: some View {
        if !groups.isEmpty {
            HStack {
                if data.rule.weighted {
                    Picker(zh ? "类别" : "Category", selection: Binding(get: { group }, set: { category = $0; history = "" })) {
                        ForEach(groups, id: \.self) { name in Text(name).tag(name) }
                    }.frame(maxWidth: 305)
                }
                Text(zh ? "满分" : "Out of")
                TextField("100", text: $maxText).frame(width: 68).accessibilityLabel(zh ? "任务满分" : "Maximum")
            }
            if data.needsItemCount(in: group) {
                HStack {
                    Text(zh ? "该类别已计分几次" : "Previously scored items")
                    TextField(assumedCount.map(String.init) ?? "—", text: $history).frame(width: 68)
                    Text(zh ? "校宝没有提供确切次数，可按实际修改。" : "The exact count was not published.").foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func nextAnswer(_ target: CourseTarget) -> some View {
        if !data.canProject {
            Text(zh ? "校宝的类别数据不足以复算这门课的总评，暂时无法给出可靠的分数。" :
                 "The published categories cannot reproduce the grade for this course.").foregroundStyle(.secondary)
        } else if groups.isEmpty {
            Text(zh ? "请先检查课程类别的权重，总计应为 100%。" : "Check the category weights. They must add up to 100%.")
            Button("Course Rules…", action: editRules)
        } else if baseline.needsItemCount(in: group) {
            Text(zh ? "填入已计分次数，就能算出下一项需要多少分。" : "Enter the past item count to calculate the next score.")
            if case .percent(let value) = target, let required = data.neededCategoryPercent(target: value, in: group) {
                Text((zh ? "这个类别的均分需达到 " : "Required category average ") + rateText(required))
            }
        } else if let maximum = GradePoints.number(maxText), maximum > 0,
                  let answer = CourseRequirement(target: target, entry: entry, data: baseline, group: group, maximum: maximum) {
            result(answer, label: zh ? "下一次新任务" : "Next assignment", rate: false)
            Text(zh ? "只在已公布成绩上加这一次，不计入其他待评分项目。要模拟已布置的任务，请直接选任务名。"
                 : "Adds one new item to posted grades only. Choose an existing item by name to include pending work.")
                .foregroundStyle(.secondary)
            DisclosureGroup(zh ? "如果还有多次同类任务" : "Several more assignments") {
                moreItems(target, maximum)
            }
        } else {
            Text(zh ? "请检查任务满分、已出分成绩及课程规则。" : "Check the maximum, published grades and course rules.")
            Button("Course Rules…", action: editRules)
        }
    }

    private func moreItems(_ target: CourseTarget, _ maximum: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Stepper(zh ? "还有 \(repetitions) 次，每次满分 \(scoreText(maximum))" :
                    "\(repetitions) more, each out of \(scoreText(maximum))", value: $repetitions, in: 1...200)
            if let answer = CourseRequirement(target: target, entry: entry, data: baseline, group: group,
                                              maximum: maximum, count: repetitions) {
                if let score = answer.needed {
                    Text(zh ? "每次平均至少拿 \(scoreText(score)) 分。" : "Average at least \(scoreText(score)) per item.").foregroundStyle(theme.primary)
                } else {
                    Text(zh ? "全部满分，总评最高 \(rateText(answer.ceiling))。" : "All perfect scores give \(rateText(answer.ceiling)).")
                }
            }
            HStack {
                Text(zh ? "如果每次拿" : "If each earns")
                TextField(scoreText(maximum), text: $expected).frame(width: 74)
                Text("/ " + scoreText(maximum))
            }
            let prediction = expected.isEmpty ? maximum : GradePoints.number(expected)
            if let score = prediction, score <= maximum {
                let n = Double(repetitions)
                if let projected = baseline.percent(additional: .init(earned: score*n, possible: maximum*n), to: group, count: repetitions) {
                    HStack {
                        Text((zh ? "预计总评 " : "Projected grade ") + rateText(projected))
                        if let course = entry?.replacingPercent(projected), let points = course.points {
                            Text((zh ? "课程绩点 " : "Points ") + planGPA(points))
                            if let average = GoalCourse.total(semester.map { $0.id == course.id ? course : $0 })?.average {
                                Text((zh ? "预计学期 GPA " : "Semester GPA ") + planGPA(average))
                            }
                        }
                    }
                }
                if let n = target.countNeeded(entry: entry, data: baseline, group: group, maximum: maximum, expected: score) {
                    Text(n == 0 ? (zh ? "当前总评已达标。" : "Already at goal.") :
                         (zh ? "按这个分数，至少还要 \(n) 次。" : "At least \(n) more at this score."))
                } else {
                    Text(zh ? "按这个分数，增加次数也无法达标。" : "More items at this score cannot reach the goal.")
                }
            } else {
                Text(zh ? "预计得分应在 0 和满分之间。" : "Use a score between zero and the maximum.").foregroundStyle(.orange)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10)
    }
}
