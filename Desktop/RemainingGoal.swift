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
    var scores: [String: String]?
    var fixed: Set<String>?
    var categories: [String: String]?
    var added: [RemainingItem]?
    var floor: String?

    mutating func setScore(_ value: String, id: String, pin: Bool) {
        var inputs = scores ?? [:], pins = fixed ?? []
        inputs[id] = value.isEmpty ? nil : value
        if pin && !value.isEmpty { pins.insert(id) } else { pins.remove(id) }
        scores = inputs
        fixed = pins
    }

    // A reset in the uniform solver must not delete manual projects or scores.
    var resettingRates: Self {
        var copy = self
        copy.taskRate = nil
        copy.examShare = 50
        copy.counts.removeAll()
        copy.omitted.removeAll()
        return copy
    }

    var validFloor: Bool {
        guard let floor, !floor.isEmpty else { return true }
        return (GradePoints.number(floor) ?? 101) <= 100
    }
}

struct RemainingCourse: Identifiable {
    struct Group: Identifiable {
        let id: String
        let items: [RemainingItem]
        let count: Int
        let estimated: Bool
        let weight: Double
        let score: Double?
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
    var taskCount: Int { groups.flatMap(\.items).filter { !settings.omitted.contains($0.id) }.count }
    let rebuild: (RemainingSettings, Bool, Bool) -> RemainingCourse
    private(set) var inputs: [ScoreInput] = []
    private(set) var hasExam = false
    private(set) var includesExam = false
    static let finalID = "__planned_final__"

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
         archived: Bool = false, includeFinals: Bool = true) {
        self.course = course
        self.settings = settings
        self.locked = locked
        rebuild = { settings, locked, finals in
            RemainingCourse(course: course, school: school, items: items, records: records, counts: counts,
                            settings: settings, locked: locked, archived: archived, includeFinals: finals)
        }
        var seen = Set<String>()
        let all = (items + (settings.added ?? [])).filter { seen.insert($0.id).inserted }
        guard !archived, let school, let parts = school.categories,
              CourseGrades(school: school, rule: GradingRule()) != nil, course.scale != nil else {
            unmatched = all
            return
        }
        let graded = records.filter { !$0.exempt && ($0.score != nil || $0.level != nil) }
        let publishedIDs = Set(graded.map(\.id))
        let exams = parts.filter { Self.isFinal($0.name) || Self.isFinal($0.englishName) || $0.name.contains("期末") }
        let exam = exams.count == 1 ? exams.first : nil
        let combined = exam.map { $0.name.contains("期中") || ($0.name + $0.englishName).lowercased().contains("mid") } ?? false
        let completed = graded.contains {
            Self.isFinal($0.title) || (!combined && Self.isFinal($0.category)) || ($0.category != exam?.name && Self.isFinal($0.category) && !$0.category.contains("期中"))
        }
        hasExam = exam != nil && (exam?.weight ?? 0) > 0 && !completed && (combined || exam?.score == nil)
        var grouped: [String: [RemainingItem]] = [:]
        for item in all where !publishedIDs.contains(item.id) {
            guard item.maximum > 0, item.maximum.isFinite else { unmatched.append(item); continue }
            let assigned = settings.categories?[item.id]
            let key = Self.match(assigned ?? item.project ?? item.category, in: parts)
            if assigned == nil && (Self.isFinal(item.category) || Self.isFinal(item.title) || (key != nil && key == exam?.name)) {
                if hasExam { finals.append(item) } else { unmatched.append(item) }
            } else if let key, key != exam?.name, parts.contains(where: { $0.name == key && ($0.weight ?? 0) > 0 }) {
                grouped[key, default: []].append(item)
            } else { unmatched.append(item) }
        }
        if hasExam && finals.isEmpty {
            finals = [RemainingItem(id: Self.finalID, course: course.id, title: "Final exam", category: exam?.name ?? "", maximum: 100)]
        }
        let activeFinals = finals.filter { includeFinals && !settings.omitted.contains($0.id) }
        includesExam = !activeFinals.isEmpty
        // Normalize only after omitting unscored categories with no modeled items.
        // Resolve a category at most once per distinct label, and only if a
        // published category lacks a supplied count. Parsing every score inside
        // every category makes a switch proportional to categories × records.
        var observedCounts: [String: Int]?
        func observedCount(for name: String) -> Int {
            if let observedCounts { return observedCounts[name, default: 0] }
            let byLabel = Dictionary(grouping: graded, by: \.category)
            var result: [String: Int] = [:]
            for (label, rows) in byLabel {
                guard let category = Self.match(label, in: parts) else { continue }
                result[category, default: 0] += rows.reduce(0) { $0 + ($1.points == nil ? 0 : 1) }
            }
            observedCounts = result
            return result[name, default: 0]
        }
        var denominator = 0.0
        var pending: [(RemainingItem, Double, Double, Bool)] = []
        for part in parts {
            guard let weight = part.weight, weight > 0 else { continue }
            let score = part.score ?? 0
            if part.name == exam?.name {
                combinedExam = combined && part.score != nil
                examCategoryWeight = weight
                if !activeFinals.isEmpty {
                    let share = combinedExam ? Double(min(100, max(0, settings.examShare))) / 100 : 1
                    examWeight = weight * share
                    base += weight * score * (1 - share)
                    denominator += weight
                    for item in activeFinals where share > 0 {
                        pending.append((item, examWeight / Double(activeFinals.count), part.score ?? course.percent ?? 0, true))
                    }
                } else if let score = part.score {
                    base += weight * score
                    denominator += weight
                }
                continue
            }
            let tasks = grouped[part.name] ?? []
            let included = tasks.filter { !settings.omitted.contains($0.id) }
            let entered = counts[part.name].flatMap(Int.init)
            let known = [settings.counts[part.name], part.estimatedCount, entered].compactMap { $0 }.first { (1...1_000_000).contains($0) }
            let n = part.score == nil ? 0 : max(1, known ?? observedCount(for: part.name))
            groups.append(Group(id: part.name, items: tasks, count: n,
                                estimated: known == nil && n > 0, weight: weight, score: part.score))
            guard n + included.count > 0 else { continue }
            let unit = weight / Double(n + included.count)
            base += unit * Double(n) * score
            taskWeight += unit * Double(included.count)
            denominator += weight
            for item in included {
                pending.append((item, unit, part.score ?? course.percent ?? 0, false))
            }
        }
        guard denominator > 0 else { return }
        base /= denominator
        taskWeight /= denominator
        examWeight /= denominator
        valid = true
        if !locked {
            inputs = pending.map { item, weight, rate, exam in
                let legacy = exam ? nil : settings.taskRate
                let raw = settings.scores?[item.id]
                let fallback = min(item.maximum, (max(0, legacy.map(Double.init) ?? rate) * item.maximum).rounded() / 100)
                let score = raw.map { GradePoints.number($0) ?? -1 } ?? fallback
                let pinned = settings.fixed?.contains(item.id) == true || (legacy != nil && raw == nil)
                return ScoreInput(item: item, share: weight / denominator, exam: exam, score: score, pinned: pinned)
            }
        }
    }

    func forecast(_ scores: [String: Double] = [:]) -> GoalCourse? {
        guard !inputs.isEmpty else { return course }
        var value = base
        for input in inputs {
            let score = scores[input.id] ?? input.score
            guard (0...input.item.maximum).contains(score) else { return nil }
            value += input.share * (score / input.item.maximum * 100)
        }
        return course.replacingPercent(min(100, value))
    }
}

struct ScoreInput: Identifiable {
    let item: RemainingItem
    let share: Double
    let exam: Bool
    let score: Double
    let pinned: Bool
    var id: String { item.id }
    var valid: Bool { (0...item.maximum).contains(score) }
    var rate: Double { score / item.maximum * 100 }

    func adjustable(_ scope: PlanOptions.Scope) -> Bool {
        !pinned && (scope == .all || scope == (exam ? .exams : .tasks))
    }
}
