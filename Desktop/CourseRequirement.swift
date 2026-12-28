import Foundation

enum CourseTarget: Hashable {
    case percent(Double)
    case points(Double)

    func reached(_ percent: Double, in course: GoalCourse?) -> Bool {
        switch self {
        case .percent(let value): return percent + 1e-10 >= value
        case .points(let value):
            guard let points = course?.replacingPercent(percent)?.points else { return false }
            return points + 1e-10 >= value
        }
    }

    func countNeeded(entry: GoalCourse?, data: CourseGrades, group: String, maximum: Double, expected: Double) -> Int? {
        if case .percent(let value) = self {
            return data.minimumCount(target: value, maximum: maximum, expected: expected, in: group)
        }
        guard maximum > 0, (0...maximum).contains(expected) else { return nil }
        func meets(_ count: Int) -> Bool {
            let points = GradePoints(earned: expected * Double(count), possible: maximum * Double(count))
            guard let value = data.percent(additional: points, to: group, count: count) else { return false }
            return reached(value, in: entry)
        }
        if meets(0) { return 0 }
        var low = 1, high = 1
        while !meets(high) {
            guard high < Int(Int32.max) else { return nil }
            high = min(high * 2, Int(Int32.max))
        }
        while low < high {
            let mid = (low + high) / 2
            if meets(mid) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}

/// Search the marks the student can actually enter. For a group the variable
/// is a common percentage, with each raw mark rounded up to the next cent.
struct CourseRequirement {
    let needed: Double?
    let maximum: Double
    let result: Double
    let ceiling: Double
    let scores: [String: Double]

    private init?(target: CourseTarget, entry: GoalCourse?, maximum: Double,
                  marks: (Double) -> [String: Double] = { _ in [:] },
                  project: (Double) -> Double?) {
        guard maximum.isFinite, maximum > 0, maximum <= 1_000_000,
              let ceiling = project(maximum) else { return nil }
        self.maximum = maximum
        self.ceiling = ceiling
        guard target.reached(ceiling, in: entry) else {
            needed = nil
            result = ceiling
            scores = [:]
            return
        }
        var lo = 0, hi = Int(ceil(maximum * 100))
        while lo < hi {
            let mid = (lo + hi) / 2
            guard let value = project(Double(mid) / 100) else { return nil }
            if target.reached(value, in: entry) { hi = mid } else { lo = mid + 1 }
        }
        let score = min(maximum, Double(lo) / 100)
        guard let value = project(score), target.reached(value, in: entry) else { return nil }
        needed = score
        result = value
        scores = marks(score)
    }

    init?(target: CourseTarget, model: RemainingCourse, selected: String? = nil) {
        let inputs = model.inputs.filter { !$0.pinned && (selected == nil || selected == $0.id) }
        guard !inputs.isEmpty, model.inputs.allSatisfy(\.valid) else { return nil }
        func marks(_ score: Double) -> [String: Double] {
            Dictionary(uniqueKeysWithValues: inputs.map { input in
                let raw = inputs.count == 1 ? score : min(input.item.maximum, ceil(input.item.maximum * score - 1e-9) / 100)
                return (input.id, raw)
            })
        }
        self.init(target: target, entry: model.course, maximum: inputs.count == 1 ? inputs[0].item.maximum : 100,
                  marks: marks, project: { model.forecast(marks($0))?.percent })
    }

    init?(target: CourseTarget, entry: GoalCourse?, data: CourseGrades, group: String, maximum: Double, count: Int = 1) {
        guard (1...200).contains(count) else { return nil }
        self.init(target: target, entry: entry, maximum: maximum) { score in
            let points = GradePoints(earned: score * Double(count), possible: maximum * Double(count))
            return data.percent(additional: points, to: group, count: count)
        }
    }
}
