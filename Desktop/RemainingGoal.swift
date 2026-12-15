import Foundation

extension GoalCourse {
    var maximumPoints: Double? {
        scale?.steps.filter { $0.minimum <= 100 }.map(\.points).max().map { $0 + bonus }
    }

    static func maximum(_ courses: [Self], prior: GPACreditTotal = .init()) -> Double? {
        var total = prior
        guard !courses.isEmpty else { return nil }
        for course in courses {
            guard let points = course.maximumPoints, let credits = course.credits, credits > 0 else { return nil }
            total.add(points: points, credits: credits)
        }
        return total.average
    }
}

struct RemainingSettings: Codable, Equatable {
    var examShare = 50
    var taskRate: Int?
    var omitted: Set<String> = []
    var counts: [String: Int] = [:]
}

struct RemainingCourse: Identifiable {
    struct Group: Identifiable {
        let id: String
        let items: [RemainingItem]
        let count: Int
        let estimated: Bool
        let weight: Double
    }
    let course: GoalCourse
    var id: String { course.id }
    let settings: RemainingSettings
    let locked: Bool
    private(set) var groups: [Group] = []
    private(set) var unmatched: [RemainingItem] = []
    private(set) var finals: [RemainingItem] = []
    private(set) var combinedExam = false
    private(set) var examCategoryWeight = 0.0
    private(set) var valid = false
    private(set) var base = 0.0
    private(set) var examWeight = 0.0
    private(set) var taskWeight = 0.0
    var active: Bool { valid && !locked && (examWeight > 0 || taskWeight > 0) }
    var taskCount: Int { groups.flatMap(\.items).filter { !settings.omitted.contains($0.id) }.count }
    var fixedRate: Double? { examWeight > 0 && taskWeight > 0 ? settings.taskRate.map(Double.init) : nil }

    private static func isFinal(_ text: String) -> Bool {
        let key = text.lowercased().replacingOccurrences(of: "-", with: " ")
        guard !["通知", "复习", "模拟", "review", "practice", "mock", "notice"].contains(where: key.contains) else { return false }
        return key.contains("期末考试") || key == "期末" || key.contains("final exam") || key == "final"
    }

    private static func match(_ type: String, in parts: [SchoolGradeCategory]) -> String? {
        if let hit = parts.first(where: { $0.name == type || (!$0.englishName.isEmpty && $0.englishName == type) }) {
            return hit.name
        }
        let aliases: [String]
        switch type.lowercased() {
        case "作业", "家庭作业", "假期作业", "当堂作业", "课堂练习", "homework", "classwork":
            aliases = ["课堂任务/家庭作业", "classwork/homework", "homework"]
        case "课堂测试", "小测验", "quiz": aliases = ["小测试", "quiz"]
        case "考勤", "attendance": aliases = ["参与度", "participation"]
        case "实践活动", "project": aliases = ["项目学习", "project", "club task/activities"]
        default: return nil
        }
        let hits = parts.filter { aliases.contains($0.name.lowercased()) || aliases.contains($0.englishName.lowercased()) }
        return hits.count == 1 ? hits.first?.name : nil
    }

    init(course: GoalCourse, school: SchoolDynamicCourse?, items: [RemainingItem], records: [SchoolGrade],
         counts: [String: String] = [:], settings: RemainingSettings = .init(), locked: Bool = false,
         archived: Bool = false) {
        self.course = course
        self.settings = settings
        self.locked = locked
        guard !archived, let school, let parts = school.categories,
              CourseGrades(school: school, rule: GradingRule()) != nil, course.scale != nil else {
            unmatched = items
            return
        }
        let graded = records.filter { !$0.exempt && ($0.score != nil || $0.level != nil) }
        let exams = parts.filter { Self.isFinal($0.name) || Self.isFinal($0.englishName) || $0.name.contains("期末") }
        let exam = exams.count == 1 ? exams.first : nil
        let completed = graded.contains { Self.isFinal($0.category) || Self.isFinal($0.title) }
        var grouped: [String: [RemainingItem]] = [:]
        for item in items {
            if Self.isFinal(item.category) || Self.isFinal(item.title) || (item.project != nil && item.project == exam?.name) {
                if exam != nil && !completed { finals.append(item) } else { unmatched.append(item) }
            } else if let key = Self.match(item.project ?? item.category, in: parts), key != exam?.name,
                      parts.contains(where: { $0.name == key && ($0.weight ?? 0) > 0 }) {
                grouped[key, default: []].append(item)
            } else {
                unmatched.append(item)
            }
        }

        // Only categories with scores or modeled work participate in the denominator.
        var denominator = 0.0
        for part in parts {
            guard let weight = part.weight, weight > 0 else { continue }
            let score = part.score ?? 0
            if part.name == exam?.name && !completed {
                let combined = part.name.contains("期中") || (part.name + part.englishName).lowercased().contains("mid")
                if part.score == nil || combined {
                    combinedExam = combined && part.score != nil
                    let share = combinedExam ? Double(settings.examShare) / 100 : 1
                    examCategoryWeight = weight
                    examWeight = weight * share
                    base += weight * score * (1 - share)
                    denominator += weight
                    continue
                }
            }
            let tasks = grouped[part.name] ?? []
            let pending = tasks.filter { !settings.omitted.contains($0.id) }.count
            var n = 0
            if !tasks.isEmpty {
                let entered = counts[part.name].flatMap(Int.init).flatMap { (1...1_000_000).contains($0) ? $0 : nil }
                let known = settings.counts[part.name] ?? part.estimatedCount ?? entered
                if part.score != nil {
                    let observed = graded.filter { $0.points != nil && Self.match($0.category, in: parts) == part.name }.count
                    n = max(1, known ?? observed)
                }
                groups.append(Group(id: part.name, items: tasks, count: n,
                                    estimated: known == nil && n > 0, weight: weight))
            }
            if pending > 0 {
                let fraction = Double(pending) / Double(n + pending)
                taskWeight += weight * fraction
                base += weight * score * (1 - fraction)
            } else if part.score != nil {
                base += weight * score
            } else { continue }
            denominator += weight
        }
        guard denominator > 0 else { return }
        base /= denominator
        taskWeight /= denominator
        examWeight /= denominator
        valid = true
    }

    func percent(rate: Double) -> Double? {
        percent(tasks: fixedRate ?? rate, final: rate)
    }

    func percent(tasks: Double, final: Double) -> Double? {
        guard active else { return course.percent }
        return min(100, base + taskWeight * tasks + examWeight * final)
    }

    func points(rate: Double) -> Double? {
        guard active else { return course.points }
        return percent(rate: rate).flatMap { course.scale?.points(at: $0) }.map { $0 + course.bonus }
    }

    // Search in hundredths of a percent, using the school's actual rounding at every trial.
    func minimum(for points: Double) -> Double? {
        guard let top = self.points(rate: 100), top + 1e-10 >= points else { return nil }
        var low = 0, high = 10_000
        while low < high {
            let mid = (low + high) / 2
            if let value = self.points(rate: Double(mid) / 100), value + 1e-10 >= points { high = mid }
            else { low = mid + 1 }
        }
        return Double(low) / 100
    }
}

/// A scratch calculation. Task and exam inputs are percentages, even when
/// the published maximum is not 100. Empty overrides follow the shared values.
struct GradeTrial {
    var tasks = 90
    var exams = 90
    var taskInputs: [String: String] = [:]
    var examInputs: [String: String] = [:]

    init(rate: Int = 90) {
        tasks = rate
        exams = rate
    }

    init(plan: RemainingPlan) {
        for row in plan.rows where row.model.active {
            if row.model.taskWeight > 0 { taskInputs[row.id] = String(row.taskRate) }
            if row.model.examWeight > 0 { examInputs[row.id] = String(row.rate) }
        }
    }

    func rate(_ model: RemainingCourse, exam: Bool) -> Double? {
        let specific = (exam ? examInputs : taskInputs)[model.id] ?? ""
        let fallback = Double(exam ? exams : tasks)
        guard model.active, (exam ? model.examWeight : model.taskWeight) > 0,
              !specific.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return fallback }
        guard let value = GradePoints.number(specific), value <= 100 else { return nil }
        return value
    }

    func forecast(_ model: RemainingCourse) -> GoalCourse? {
        guard model.active else { return model.course }
        guard let tasks = rate(model, exam: false), let exam = rate(model, exam: true),
              let percent = model.percent(tasks: tasks, final: exam) else { return nil }
        return model.course.replacingPercent(percent)
    }

    func gpa(_ models: [RemainingCourse], prior: GPACreditTotal = .init()) -> Double? {
        let courses = models.compactMap(forecast)
        guard courses.count == models.count else { return nil }
        return GoalCourse.total(courses, prior: prior)?.average
    }

    // Try whole points on a 100-point final, holding every other score constant.
    func nextExamScore(_ model: RemainingCourse) -> (score: Int, points: Double)? {
        guard model.active, model.examWeight > 0, let before = forecast(model)?.points,
              let exam = rate(model, exam: true), exam < 100 else { return nil }
        var candidate = self
        for score in (Int(exam) + 1)...100 {
            candidate.examInputs[model.id] = String(score)
            if let points = candidate.forecast(model)?.points, points > before + 1e-10 {
                return (score, points)
            }
        }
        return nil
    }

    struct ExamSuggestion {
        let id, name: String
        let from: Double
        let score: Int
        let gpa: Double
    }

    // Compare the next reachable tier in each subject. For equal weighted gains,
    // prefer the smaller increase in the final exam score.
    func examSuggestion(_ models: [RemainingCourse], prior: GPACreditTotal = .init(),
                        focusedID: String? = nil) -> ExamSuggestion? {
        guard let current = gpa(models, prior: prior) else { return nil }
        var best: ExamSuggestion?
        for model in models where focusedID == nil || model.id == focusedID {
            guard let from = rate(model, exam: true), let next = nextExamScore(model) else { continue }
            var alternative = self
            alternative.examInputs[model.id] = String(next.score)
            guard let improved = alternative.gpa(models, prior: prior), improved > current + 1e-10 else { continue }
            if let best {
                if improved < best.gpa - 1e-10 { continue }
                if abs(improved - best.gpa) < 1e-10, Double(next.score) - from >= Double(best.score) - best.from { continue }
            }
            best = ExamSuggestion(id: model.id, name: model.course.name, from: from, score: next.score, gpa: improved)
        }
        return best
    }
}

struct RemainingPlan {
    struct Row: Identifiable {
        let model: RemainingCourse
        let rate, points: Double
        var id: String { model.id }
        var taskRate: Double { model.fixedRate ?? rate }
        var examMaximum: Double { model.finals.count == 1 ? model.finals[0].maximum : 100 }
        var examGoal: Double { min(examMaximum, ceil(needed(examMaximum, exam: true))) }
        func needed(_ maximum: Double, exam: Bool = false) -> Double {
            min(maximum, ceil(maximum * (exam ? rate : taskRate) - 1e-9) / 100)
        }
    }
    let rows: [Row]
    let projection, reachable: Double

    init?(courses: [RemainingCourse], target: Double, prior: GPACreditTotal = .init(), protect: Bool = false) {
        guard let total = GoalCourse.total(courses.map(\.course), prior: prior), target.isFinite else { return nil }
        var choices: [[Row]] = []
        for model in courses {
            guard let first = model.points(rate: 0), let last = model.points(rate: 100) else { return nil }
            var levels: Set<Double> = [first, last]
            if model.active, let scale = model.course.scale {
                for tier in scale.steps where tier.points + model.course.bonus > first {
                    levels.insert(tier.points + model.course.bonus)
                }
            }
            let options = levels.sorted().compactMap { tier -> Row? in
                guard let rate = model.minimum(for: tier), let points = model.points(rate: rate) else { return nil }
                return Row(model: model, rate: rate, points: points)
            }
            guard !options.isEmpty else { return nil }
            let floor = protect ? min(model.course.points ?? first, last) : first
            choices.append(options.filter { $0.points + 1e-10 >= floor })
        }
        func average(_ rows: [Row]) -> Double {
            let points = rows.reduce(prior.weightedPoints) { $0 + $1.points * ($1.model.course.credits ?? 0) }
            return points / total.credits
        }
        let best = choices.compactMap(\.last)
        reachable = average(best)
        let required = min(target, reachable)
        // Minimize the hardest required score across courses. Then remove excess tiers
        // in descending effort order while still meeting the weighted target.
        let limits = Set(choices.flatMap { $0.map(\.rate) }).sorted()
        func selection(_ limit: Double) -> [Row] {
            choices.compactMap { options in options.last { $0.rate <= limit } ?? options.first }
        }
        var low = 0, high = limits.count - 1
        while low < high {
            let mid = (low + high) / 2
            if average(selection(limits[mid])) + 1e-10 >= required { high = mid } else { low = mid + 1 }
        }
        var selected = selection(limits[low])
        let order = selected.indices.sorted {
            selected[$0].rate == selected[$1].rate ? selected[$0].id < selected[$1].id : selected[$0].rate > selected[$1].rate
        }
        for i in order {
            let current = average(selected)
            let credit = selected[i].model.course.credits ?? 0
            if let cheaper = choices[i].first(where: {
                current + ($0.points - selected[i].points) * credit / total.credits + 1e-10 >= required
            }) { selected[i] = cheaper }
        }
        rows = selected
        projection = average(selected)
    }
}
