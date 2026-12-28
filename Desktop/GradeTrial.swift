import Foundation

// Both the quick preview and the uniform-rate target use the same raw marks,
// normalized weights and school rounding as the item-by-item planner.
extension RemainingCourse {
    // A saved coursework percentage is a preset for the uniform solver.
    // The preview can override it, but an explicit item lock always wins.
    var trialInputs: [ScoreInput] { inputs.filter { settings.fixed?.contains($0.id) != true } }
    var trialTasks: [ScoreInput] { trialInputs.filter { !$0.exam } }
    var trialExams: [ScoreInput] { trialInputs.filter(\.exam) }
    var active: Bool { !trialInputs.isEmpty }
    var fixedRate: Double? {
        guard !trialTasks.isEmpty, !trialExams.isEmpty else { return nil }
        return settings.taskRate.map { Double(min(100, max(0, $0))) }
    }

    func trialScores(tasks: Double, final: Double) -> [String: Double] {
        var scores = [String: Double]()
        for input in trialInputs {
            let rate = input.exam ? final : tasks
            let raw = input.item.maximum * rate / 100
            // Avoid displaying binary tails such as 11.762399999999998 in raw-mark fields.
            let rounded = (raw * 1e10).rounded() / 1e10
            scores[input.id] = min(input.item.maximum, abs(raw - rounded) < 1e-12 ? rounded : raw)
        }
        return scores
    }

    func percent(tasks: Double, final: Double) -> Double? {
        forecast(trialScores(tasks: tasks, final: final))?.percent
    }

    func percent(rate: Double) -> Double? {
        percent(tasks: fixedRate ?? rate, final: rate)
    }

    func points(rate: Double) -> Double? {
        forecast(trialScores(tasks: fixedRate ?? rate, final: rate))?.points
    }

    // Search in hundredths of a percent, using the school's actual rounding at every trial.
    func minimum(for points: Double, floor: Double = 0) -> Double? {
        let tasks = fixedRate
        func meets(_ rate: Double) -> Bool {
            guard let result = forecast(trialScores(tasks: tasks ?? rate, final: rate)),
                  let value = result.points else { return false }
            return value + 1e-10 >= points && (result.percent ?? 0) + 1e-10 >= floor
        }
        guard meets(100) else { return nil }
        var low = 0, high = 10_000
        while low < high {
            let mid = (low + high) / 2
            if meets(Double(mid) / 100) { high = mid }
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
            if !row.model.trialTasks.isEmpty { taskInputs[row.id] = String(row.taskRate) }
            if !row.model.trialExams.isEmpty { examInputs[row.id] = String(row.rate) }
        }
    }

    func rate(_ model: RemainingCourse, exam: Bool) -> Double? {
        let specific = (exam ? examInputs : taskInputs)[model.id] ?? ""
        let fallback = Double(exam ? exams : tasks)
        guard !(exam ? model.trialExams : model.trialTasks).isEmpty,
              !specific.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return fallback }
        guard let value = GradePoints.number(specific), value <= 100 else { return nil }
        return value
    }

    func forecast(_ model: RemainingCourse) -> GoalCourse? {
        guard let tasks = rate(model, exam: false), let exam = rate(model, exam: true) else { return nil }
        return model.forecast(model.trialScores(tasks: tasks, final: exam))
    }

    // Validate the whole preview before changing any saved assumptions. Retain
    // full precision so an exact threshold still maps to the same GPA tier.
    @discardableResult
    func apply(_ models: [RemainingCourse], to goal: inout GoalSettings) -> Bool {
        guard let prior = goal.prior, gpa(models, prior: prior) != nil else { return false }
        var updated = goal
        for model in models where model.active {
            guard let tasks = rate(model, exam: false), let exam = rate(model, exam: true) else { return false }
            var settings = model.settings
            for (id, score) in model.trialScores(tasks: tasks, final: exam) {
                settings.setScore(String(score), id: id, pin: false)
            }
            updated.setSettings(settings, for: model.id)
        }
        goal = updated
        return true
    }

    func gpa(_ models: [RemainingCourse], prior: GPACreditTotal = .init()) -> Double? {
        let courses = models.compactMap(forecast)
        guard courses.count == models.count else { return nil }
        return GoalCourse.total(courses, prior: prior)?.average
    }

    // Try whole points on a 100-point final, holding every other score constant.
    func nextExamScore(_ model: RemainingCourse) -> (score: Int, points: Double)? {
        guard !model.trialExams.isEmpty, let before = forecast(model)?.points,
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
        var examMaximum: Double { model.trialExams.count == 1 ? model.trialExams[0].item.maximum : 100 }
        var examGoal: Double { min(examMaximum, ceil(needed(examMaximum, exam: true))) }
        func needed(_ maximum: Double, exam: Bool = false) -> Double {
            min(maximum, ceil(maximum * (exam ? rate : taskRate) - 1e-9) / 100)
        }
    }
    let rows: [Row]
    let blocked: [String]
    let projection, reachable: Double

    init?(courses: [RemainingCourse], target: Double, prior: GPACreditTotal = .init(), protect: Bool = false) {
        guard let total = GoalCourse.total(courses.map(\.course), prior: prior), target.isFinite else { return nil }
        var choices: [[Row]] = []
        var blocked = [String]()
        for model in courses {
            guard let first = model.points(rate: 0), let last = model.points(rate: 100) else { return nil }
            var levels: Set<Double> = [first, last]
            if model.active, let scale = model.course.scale {
                for tier in scale.steps where tier.points + model.course.bonus > first {
                    levels.insert(tier.points + model.course.bonus)
                }
            }
            guard model.settings.validFloor else { return nil }
            let requested = GradePoints.number(model.settings.floor) ?? 0
            let highest = model.percent(rate: 100) ?? 0
            if requested > highest + 1e-10 || (protect && (model.course.points ?? 0) > last + 1e-10) {
                blocked.append(model.course.name)
            }
            let options = levels.sorted().compactMap { tier -> Row? in
                guard let rate = model.minimum(for: tier, floor: min(requested, highest)), let points = model.points(rate: rate) else { return nil }
                return Row(model: model, rate: rate, points: points)
            }
            guard !options.isEmpty else { return nil }
            let floor = protect ? min(model.course.points ?? first, last) : first
            let feasible = options.filter { $0.points + 1e-10 >= floor }
            guard !feasible.isEmpty else { return nil }
            choices.append(feasible)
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
        self.blocked = blocked
        rows = selected
        projection = average(selected)
    }
}
