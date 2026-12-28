import Foundation

struct PlanOptions: Codable, Equatable {
    enum Goal: String, Codable { case custom, hold, gain, best, courses }
    enum Scope: String, Codable { case all, tasks, exams }
    enum Strategy: String, Codable { case fewest, balanced, minimum }
    var goal: Goal = .hold
    var gain = "0.10"
    var includeFinals = true
    var scope: Scope = .all
    var strategy: Strategy = .fewest

    func target(current: Double, custom: Double?, limit: Double) -> Double? {
        switch goal {
        case .custom: return custom
        case .hold: return current
        case .best: return limit
        case .courses: return 0
        case .gain:
            guard let amount = GradePoints.number(gain), amount <= 10 else { return nil }
            return current + amount
        }
    }
}

struct SavedPlan: Identifiable, Codable, Equatable {
    var id = UUID()
    let name: String
    let settings: [String: RemainingSettings]?
    let locked: Set<String>
    let options: PlanOptions
    let custom: String
    let protect: Bool

    init(_ goal: GoalSettings, name: String) {
        self.name = name
        settings = goal.remaining
        locked = goal.lockedCourses
        options = goal.options
        custom = goal.target
        protect = goal.protectTiers == true
    }

    func restore(into goal: inout GoalSettings) {
        goal.remaining = settings
        goal.lockedCourses = locked
        goal.options = options
        goal.target = custom
        goal.protectTiers = protect
    }

    func forecast(_ models: [RemainingCourse], prior: GPACreditTotal) -> Double? {
        let results = models.compactMap { model in
            model.rebuild(settings?[model.id] ?? .init(), locked.contains(model.id), options.includeFinals).forecast()
        }
        guard results.count == models.count else { return nil }
        return GoalCourse.total(results, prior: prior)?.average
    }
}

struct ScorePlan {
    struct Row: Identifiable {
        let model: RemainingCourse
        let before, after: GoalCourse
        let changes: [String: Double]
        let effort: Int
        let blocked: Bool
        var id: String { model.id }
        var gain: Double { ((after.points ?? 0) - (before.points ?? 0)) * (after.credits ?? 0) }
        var actions: [ScoreInput] { model.inputs.filter { changes[$0.id] != nil } }
    }
    let forecast, reachable, projection, target: Double
    let rows: [Row]
    let limits: [GoalCourse]
    var achieved: Bool { projection + 1e-10 >= target && !rows.contains(where: \.blocked) }
    var actions: [Row] {
        rows.filter { !$0.changes.isEmpty }.sorted { a, b in
            a.gain == b.gain ? a.id < b.id : a.gain > b.gain
        }
    }

    func apply(to goal: inout GoalSettings) {
        for row in actions {
            var settings = goal.remaining?[row.id] ?? .init()
            for (id, score) in row.changes {
                settings.setScore(String(score), id: id, pin: false)
            }
            goal.setSettings(settings, for: row.id)
        }
    }

    init?(_ models: [RemainingCourse], goal: GoalSettings) {
        guard let prior = goal.prior, let total = GoalCourse.total(models.map(\.course), prior: prior),
              let current = total.average else { return nil }
        let options = goal.options
        let choices = models.compactMap { offers($0, options: options, protect: goal.protectTiers == true) }
        guard choices.count == models.count else { return nil }
        func average(_ rows: [Row]) -> Double {
            (prior.weightedPoints + rows.reduce(0.0) { $0 + ($1.after.points ?? 0) * ($1.after.credits ?? 0) }) / total.credits
        }
        let best = choices.compactMap(\.last)
        let limit = average(best)
        guard let requested = options.target(current: current, custom: goal.targetValue, limit: limit),
              let baseline = GoalCourse.total(best.map(\.before), prior: prior)?.average else { return nil }
        forecast = baseline
        limits = best.map(\.after).filter { ($0.points ?? 0) < ($0.maximumPoints ?? 0) - 1e-10 }
        reachable = limit
        target = requested
        let required = min(limit, requested)
        var selected = best
        if options.strategy == .fewest {
            // At each item budget keep the highest credit-weighted result.
            func selection(cap: Int, budget: Int) -> [Row]? {
                var states = [0: [Row]()]
                for alternatives in choices {
                    var next = [Int: [Row]]()
                    for cost in states.keys.sorted() {
                        guard let prefix = states[cost] else { continue }
                        for offer in alternatives where offer.effort <= cap {
                            let count = cost + offer.changes.count
                            guard count <= budget else { continue }
                            let candidate = prefix + [offer]
                            if let old = next[count], average(old) >= average(candidate) - 1e-10 { continue }
                            next[count] = candidate
                        }
                    }
                    states = next
                }
                return states.keys.sorted().compactMap { states[$0] }.first { average($0) + 1e-10 >= required }
            }
            selected = selection(cap: 10000, budget: Int.max) ?? best
            let budget = selected.reduce(0) { $0 + $1.changes.count }
            let costs = Set(choices.flatMap { $0.map(\.effort) }).sorted()
            var low = 0, high = costs.count - 1
            while low < high {
                let mid = (low + high) / 2
                if let feasible = selection(cap: costs[mid], budget: budget) {
                    high = mid
                    selected = feasible
                } else { low = mid + 1 }
            }
        } else {
            // Find the smallest common increase (or absolute rate for minimum mode).
            let limits = Set(choices.flatMap { $0.map(\.effort) }).sorted()
            for cap in limits {
                let selection = choices.map { list in list.last { $0.effort <= cap } ?? list[0] }
                if average(selection) + 1e-10 >= required { selected = selection; break }
            }
        }
        // Remove unnecessary jumps, starting with the most demanding course.
        let order = selected.indices.sorted { selected[$0].effort > selected[$1].effort }
        for index in order {
            let row = selected[index]
            let base = average(selected)
            if let cheaper = choices[index].first(where: {
                $0.effort <= row.effort && base + ($0.gain - row.gain) / total.credits + 1e-10 >= required
            }) { selected[index] = cheaper }
        }
        rows = selected
        projection = average(selected)
    }
}

private func offers(_ model: RemainingCourse, options: PlanOptions, protect: Bool) -> [ScorePlan.Row]? {
    guard let before = model.forecast(), let original = before.points, model.settings.validFloor else { return nil }
    let floor = GradePoints.number(model.settings.floor)
    let protected = protect ? (model.course.points ?? 0) : 0
    let minimum = options.strategy == .minimum && (options.goal != .courses || floor != nil || protect)
    let inputs = model.inputs.filter { $0.adjustable(options.scope) && (minimum || $0.rate < 100) }.sorted {
        let left = $0.share * (100 - $0.rate), right = $1.share * (100 - $1.rate)
        return left == right ? $0.id < $1.id : left > right
    }
    func candidate(_ count: Int, _ effort: Int, blocked: Bool = false) -> ScorePlan.Row? {
        var changes = [String: Double]()
        for input in inputs.prefix(count) {
            let rate = (minimum ? 0 : input.rate) + Double(effort) / 100
            let raw = min(input.item.maximum, ceil(input.item.maximum * rate - 1e-9) / 100)
            let score = minimum ? raw : (effort == 0 ? input.score : max(input.score, raw))
            if score != input.score { changes[input.id] = score }
        }
        guard let after = model.forecast(changes) else { return nil }
        return .init(model: model, before: before, after: after, changes: changes, effort: effort, blocked: blocked)
    }
    guard let highest = candidate(inputs.count, 10000)?.after, let upper = highest.points else { return nil }
    let blocked = upper + 1e-10 < protected || (floor.map { (highest.percent ?? -1) + 1e-10 < $0 } ?? false)
    let minimumPoints = max(minimum ? 0 : original, min(upper, protected))
    let minimumPercent = min(floor ?? 0, highest.percent ?? 0)
    var tiers: Set<Double> = [minimumPoints, upper]
    for step in model.course.scale?.steps ?? [] {
        let points = step.points + model.course.bonus
        if points > minimumPoints && points < upper { tiers.insert(points) }
    }
    var rows = [ScorePlan.Row]()
    for tier in tiers.sorted() {
        if let last = rows.last?.after.points, last + 1e-10 >= tier { continue }
        func meets(_ row: ScorePlan.Row?) -> Bool {
            guard let result = row?.after, let points = result.points else { return false }
            return points + 1e-10 >= tier && (result.percent ?? 0) + 1e-10 >= minimumPercent
        }
        var count = inputs.count
        if options.strategy == .fewest {
            // The k biggest remaining contributions maximize the grade for k edits.
            guard let first = (0...inputs.count).first(where: { meets(candidate($0, 10000)) }) else { continue }
            count = first
        }
        var low = 0, high = 10000
        while low < high {
            let mid = (low + high) / 2
            if meets(candidate(count, mid)) { high = mid } else { low = mid + 1 }
        }
        if let row = candidate(count, low, blocked: blocked), meets(row) { rows.append(row) }
    }
    return rows.isEmpty ? nil : rows
}
