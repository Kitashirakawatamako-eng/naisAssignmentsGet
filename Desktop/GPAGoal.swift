import Foundation

extension GradingRule {
    var planningCredits: Double? {
        if credits.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return 1 }
        guard let value = GradePoints.number(credits), value > 0 else { return nil }
        return value
    }
}

struct GoalCourse: Identifiable {
    let id, name: String
    let percent, points, credits: Double?
    let scale: GPAScale?
    let bonus: Double
    var assumedCredit = false

    func replacingPercent(_ value: Double) -> Self? {
        guard (0...100.000000001).contains(value), let mapped = scale?.points(at: min(value, 100)) else { return nil }
        return Self(id: id, name: name, percent: min(value, 100), points: mapped + bonus, credits: credits,
                    scale: scale, bonus: bonus, assumedCredit: assumedCredit)
    }

    func forecastText(_ value: Double) -> String {
        let text = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), value)
        if let rounded = Double(text), scale?.points(at: rounded) == scale?.points(at: value) {
            return String(rounded)
        }
        return String(value)
    }

    var nextTier: GPAScale.Step? {
        guard let percent, let points else { return nil }
        return scale?.thresholds.first { $0.minimum > percent && $0.minimum <= 100 && $0.points + bonus > points + 1e-9 }
    }

    var holdPercent: Double? {
        guard let points else { return nil }
        return scale?.thresholds.first { $0.points + bonus >= points - 1e-9 }?.minimum
    }

    static func total(_ courses: [Self], prior: GPACreditTotal = GPACreditTotal()) -> GPACreditTotal? {
        guard !courses.isEmpty else { return nil }
        var result = prior
        for course in courses {
            guard let points = course.points, let credits = course.credits, credits > 0 else { return nil }
            result.add(points: points, credits: credits)
        }
        return result
    }
}

struct SemesterGoal {
    struct Change: Identifiable {
        let course: GoalCourse
        let threshold, points, currentPercent, weightedGain: Double
        var rise: Double { threshold - currentPercent }
        var id: String { course.id }
    }
    let current, ceiling, projection: Double
    let changes: [Change]

    init?(courses: [GoalCourse], target: Double, locked: Set<String> = [],
          prior: GPACreditTotal = GPACreditTotal(), fewestCourses: Bool = false) {
        guard target.isFinite, target >= 0, let baseline = GoalCourse.total(courses, prior: prior) else { return nil }
        var tiers: [[Change]] = []
        var gains: Set<Double> = [0]
        for course in courses where !locked.contains(course.id) {
            guard let points = course.points, let credit = course.credits,
                  let percent = course.percent, let scale = course.scale else { continue }
            var choices: [Change] = []
            var previous = points
            for step in scale.thresholds where step.minimum > percent && step.minimum <= 100 {
                let next = step.points + course.bonus
                guard next > previous + 1e-9 else { continue }
                choices.append(Change(course: course, threshold: step.minimum, points: next,
                                      currentPercent: percent, weightedGain: (next - points) * credit))
                gains.insert(step.minimum - percent)
                previous = next
            }
            if !choices.isEmpty { tiers.append(choices) }
        }
        let base = baseline.weightedPoints, credits = baseline.credits
        let required = target * credits
        let tolerance = 1e-10 * credits
        func total(_ choices: [Change]) -> Double { base + choices.reduce(0) { $0 + $1.weightedGain } }
        func ranked(_ choices: [Change]) -> [Change] {
            choices.sorted {
                if $0.weightedGain != $1.weightedGain { return $0.weightedGain > $1.weightedGain }
                return $0.rise == $1.rise ? $0.id < $1.id : $0.rise < $1.rise
            }
        }
        let maximum = ranked(tiers.compactMap(\.last))
        current = base / credits
        ceiling = total(maximum) / credits
        if base + tolerance >= required || total(maximum) + tolerance < required {
            changes = []
            projection = current
            return
        }
        // At a fixed rise limit, the k largest attainable gains give the
        // exact feasibility test for a plan changing at most k courses.
        var limit = maximum.count
        if fewestCourses {
            var sum = base
            for (index, choice) in maximum.enumerated() {
                sum += choice.weightedGain
                if sum + tolerance >= required { limit = index + 1; break }
            }
        }
        func selected(_ rise: Double) -> [Change] {
            let choices = tiers.compactMap { $0.last { $0.rise <= rise } }
            return Array(ranked(choices).prefix(limit))
        }
        let rises = gains.sorted()
        var low = 0, high = rises.count - 1
        while low < high {
            let mid = (low + high) / 2
            if total(selected(rises[mid])) + tolerance >= required { high = mid } else { low = mid + 1 }
        }
        var plan = selected(rises[low])
        var sum = total(plan)
        let options = Dictionary(grouping: tiers.flatMap { $0 }, by: \.id)
        for index in plan.indices.reversed() {
            let choice = plan[index]
            let without = sum - choice.weightedGain
            if without + tolerance >= required {
                plan.remove(at: index)
                sum = without
            } else if let cheaper = options[choice.id]?.first(where: { without + $0.weightedGain + tolerance >= required }) {
                plan[index] = cheaper
                sum = without + cheaper.weightedGain
            }
        }
        changes = plan.sorted { $0.rise == $1.rise ? $0.id < $1.id : $0.rise < $1.rise }
        projection = sum / credits
    }
}

// A scenario keeps untouched courses at their published points, even if
// the school didn't provide enough category detail to forecast those courses.
struct TaskProjection {
    struct Course: Identifiable {
        let goal: GoalCourse
        let grades: CourseGrades
        var id: String { goal.id }
        var categories: [String] { goal.scale == nil ? [] : grades.scenarioCategories }
    }

    let courses: [Course]
    let items: [String: [PlannedGrade]]
    let prior: GPACreditTotal

    init?(courses: [Course], items: [PlannedGrade], prior: GPACreditTotal) {
        guard !items.isEmpty else { return nil }
        let grouped = Dictionary(grouping: items, by: \.course)
        guard Set(grouped.keys).isSubset(of: Set(courses.map(\.id))) else { return nil }
        for course in courses {
            for item in grouped[course.id] ?? [] {
                guard course.categories.contains(item.category),
                      let score = GradePoints(earned: item.expected, possible: item.maximum),
                      score.earned <= score.possible, !course.grades.needsItemCount(in: item.category) else { return nil }
            }
        }
        self.courses = courses
        self.items = grouped
        self.prior = prior
    }

    func projected(fraction: Double? = nil) -> [GoalCourse]? {
        var result: [GoalCourse] = []
        for course in courses {
            guard let planned = items[course.id] else { result.append(course.goal); continue }
            var additions: [String: GradePoints] = [:]
            for item in planned {
                guard var score = GradePoints(earned: item.expected, possible: item.maximum) else { return nil }
                if let fraction { score.earned = score.possible * fraction }
                additions[item.category, default: .empty].add(course.grades.itemTotals(score))
            }
            guard let percent = course.grades.percent(additions: additions),
                  let changed = course.goal.replacingPercent(percent) else { return nil }
            result.append(changed)
        }
        return result
    }

    func average(fraction: Double? = nil) -> Double? {
        guard let forecast = projected(fraction: fraction) else { return nil }
        return GoalCourse.total(forecast, prior: prior)?.average
    }

    // Search in the same 0.01% units shown to the student.
    func minimumShare(target: Double) -> Double? {
        guard let best = average(fraction: 1), best + 1e-10 >= target else { return nil }
        var low = 0, high = 10000
        while low < high {
            let mid = (low + high) / 2
            guard let value = average(fraction: Double(mid) / 10000) else { return nil }
            if value + 1e-10 >= target { high = mid } else { low = mid + 1 }
        }
        return Double(low) / 100
    }
}
