import AppKit
import Foundation
import SwiftUI
@main struct AssistantChecks {
    @MainActor static func main() async throws {
        let content = try HomeworkAIRequest.content(title: "Math", subject: "Algebra", instructions: "Solve x + 2 = 5", files: [])
        assert(content.count == 1 && content[0]["type"] as? String == "text")
        let answer = try HomeworkAIRequest.output(["status":"completed", "steps":[["type":"thought","content":[["type":"text","text":"hidden"]]], ["type":"model_output","content":[["type":"text","text":"x = 3"]]]]])
        assert(answer == "x = 3")
        for response: [String: Any] in [["status":"incomplete"], ["status":"requires_continuation"], ["status":"failed"], ["status":"completed","steps":[["type":"model_output","content":[["type":"refusal"]]]]], ["status":"completed","steps":[]]] {
            do { _ = try HomeworkAIRequest.output(response); fatalError("Invalid response accepted") } catch is AssistantError {}
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let txt = dir.appendingPathComponent("questions.txt")
        try "Question 1: 2+2?".write(to: txt, atomically: true, encoding: .utf8)
        let items = try HomeworkAIRequest.content(title:"Test",subject:"Math",instructions:"See file",files:[txt])
        assert(items.count == 2 && (items[1]["text"] as? String)?.contains("2+2") == true)
        let markdownURL = dir.appendingPathComponent("数学.MD")
        let formula = #"第 1 题：$y = \frac{x_1}{2}$"#
        try formula.write(to: markdownURL, atomically: true, encoding: .utf16)
        assert(MarkdownFile.accepts(markdownURL))
        let markdownParts = try HomeworkAIRequest.content(title: "Math", subject: "Algebra", instructions: "Read", files: [markdownURL])
        assert((markdownParts.last?["text"] as? String)?.contains(formula) == true)
        let message = ["content": formula]
        let complete = try HomeworkAIRequest.openAIOutput(["choices": [["message": message, "finish_reason": "stop"]]])
        assert(complete == formula)
        do {
            _ = try HomeworkAIRequest.openAIOutput(["choices": [["message": message, "finish_reason": "length"]]])
            fatalError("Truncated Markdown accepted")
        } catch is AssistantError {}
        let docx = dir.appendingPathComponent("assignment questions.docx")
        let makeDocx = Process()
        makeDocx.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        makeDocx.arguments = ["-convert", "docx", "-output", docx.path, txt.path]
        try makeDocx.run()
        makeDocx.waitUntilExit()
        assert(makeDocx.terminationStatus == 0)
        let word = try HomeworkAIRequest.content(title: "T", subject: "S", instructions: "I", files: [docx])
        assert(word.count == 2 && word[1]["type"] as? String == "text")
        assert((word[1]["text"] as? String)?.contains("Question 1: 2+2?") == true)
        let imageFile = dir.appendingPathComponent("questions.jpg"); try Data([1,2,3]).write(to: imageFile)
        let imageParts = try HomeworkAIRequest.content(title:"T",subject:"S",instructions:"I",files:[imageFile])
        let attachment = imageParts.last!
        assert(attachment["type"] as? String == "image")
        assert(attachment["mime_type"] as? String == "image/jpeg")
        assert(Data(base64Encoded: attachment["data"] as! String) == Data([1,2,3]))
        let size = PageImages.pagesPerBatch
        let pages = (0..<(2 * size + 1)).map { _ in PageImages.Item.image(Data([1]), "image/jpeg") }
        assert(PageImages.batches(pages).map(\.count) == [size, size, 3])
        for (name, data) in [("questions.zip", Data([1,2])), ("broken.docx", Data([1,2])), ("huge.pdf", Data(repeating:0, count:10_000_001))] {
            let bad = dir.appendingPathComponent(name); try data.write(to: bad)
            do { _ = try HomeworkAIRequest.content(title:"T",subject:"S",instructions:"I",files:[bad]); fatalError("Invalid file accepted") } catch is AssistantError {}
        }
        try await checkAnswerWorkflow(in: dir)
        try checkDraftHistory(in: dir)
        checkDeadlinesAndTimetable()
        checkSemesterTimeline()
        try checkWidgetAndAttachmentLibrary(in: dir)
        checkGradeAnalysis()
        checkGradeQueue()
        checkGoalPlanner()
        checkRemainingGoal()
        checkQuickPlan()
        try checkGradeImport(in: dir)
        checkAppearance()
        if let path = CommandLine.arguments.dropFirst().first {
            guard let app = Bundle(path: path) else { fatalError("Invalid app path for icon checks") }
            checkIconVariants(in: app)
            checkAppearanceTransitions()
            checkRetainedPages()
        }
        print("Passed: Gemini payloads, DOCX text and invalid files, due-date filters, reminder eligibility and capacity, same-day and next-day timetable formatting.")
    }

    static func checkGradeImport(in root: URL) throws {
        let sample = "\u{feff}科目,项目,类别,日期,得分,满分,项目ID\r\n" +
            #"进阶数学,"Quiz, ""A""",测验,2026-11-03,0,20,one"# + "\r\n" +
            "进阶数学,Homework,作业,2026-11-05,18,20,two\r\n" +
            "进阶数学,Old,作业,2026-01-05,19,20,old\r\n"
        let input = try GradeCSV.parse(Data(sample.utf8))
        assert(input.count == 3 && input[0].entry.grade.score == "0")
        assert(input[0].entry.grade.title == #"Quiz, "A""#)
        let incomplete = SchoolGrade(id: "one", course: "Advanced Math", subject: "进阶数学", title: "Quiz, A", category: "测验",
                                     day: "2026-11-03", score: "0", total: nil, level: nil, exempt: false)
        let aliases: [String: Set<String>] = ["进阶数学": ["Advanced Math"]]
        let plan = GradeCSV.plan(input, school: [incomplete], stored: [], aliases: aliases,
                                 start: "2026-08-01", end: "2027-01-01")
        assert(plan.preview.map(\.disposition) == [.supplement, .add, .outside])
        let stored = GradeImportStorage(terms: ["t": plan.records])
        try stored.save(in: root)
        assert(GradeImportStorage.read(in: root).terms["t"] == plan.records)
        let joined = GradeCSV.merged(school: [incomplete], imported: plan.records)
        assert(joined.count == 2 && joined.first(where: { $0.id == "one" })?.total == "20")
        let repeated = GradeCSV.plan(input, school: joined, stored: plan.records, aliases: aliases,
                                     start: "2026-08-01", end: "2027-01-01")
        assert(repeated.preview.map(\.disposition) == [.same, .same, .outside])
        let malformed = Data("course,title,score\nmath,\"Unclosed,2".utf8)
        do { _ = try GradeCSV.parse(malformed); fatalError("Malformed CSV accepted") } catch is GradeCSV.ImportError {}
        let conflicting = try GradeCSV.parse(Data("course,title,score,id\nMath,Quiz,12,same\nMath,Quiz,14,same".utf8))
        let conflicts = GradeCSV.plan(conflicting, school: [], stored: [], aliases: [:], start: nil, end: nil)
        assert(conflicts.records.isEmpty && conflicts.preview.map(\.disposition) == [.conflict, .conflict])
        let oldPreferences = Data("{\"rules\":{},\"groups\":{},\"omitted\":[],\"scale\":\"\"}".utf8)
        let upgraded = try JSONDecoder().decode(GradePreferences.self, from: oldPreferences)
        assert(upgraded.reported == nil && upgraded.scenarios == nil)
        print("Passed: grade CSV, merge preview, zero score, idempotency, local storage, semester boundaries and settings migration.")
    }

    static func checkGradeQueue() {
        for operation in ["sync", "poll", "timetable", "submit", "import-grade-dump"] {
            var phase = GradeSyncPhase.idle
            assert(!phase.request(busy: true) && phase == .queued)
            assert(!phase.request(busy: true))
            assert(phase.finish(operation: operation, requiresLogin: false))
            assert(phase.request(busy: false) && phase == .summary)
            assert(!phase.request(busy: true))
            phase = .records
            assert(!phase.finish(operation: "grades", requiresLogin: false) && phase == .idle)
            assert(!phase.finish(operation: "poll", requiresLogin: false))
        }
        var blocked = GradeSyncPhase.queued
        assert(!blocked.finish(operation: "sync", requiresLogin: true) && blocked == .idle)
        print("Passed: manual grade sync, queue, duplicate suppression and login failure.")
    }

    static func checkRemainingGoal() {
        let scale = GPAScale("0=0\n60=2\n80=3\n90=4")!
        let entry = GoalCourse(id: "a", name: "A", percent: 80, points: 3, credits: 2, scale: scale, bonus: 1)
        let regular = GoalCourse(id: "b", name: "B", percent: 90, points: 4, credits: 1, scale: scale, bonus: 0)
        assert(near(GoalCourse.maximum([entry,regular]), 14.0/3))
        let parts = [SchoolGradeCategory(name: "项目学习", englishName: "Project", weight: 60, score: 80,
                                         level: nil, children: [], estimatedCount: 2),
                     SchoolGradeCategory(name: "期中/期末", englishName: "", weight: 40, score: 80,
                                         level: nil, children: [], estimatedCount: nil)]
        let course = SchoolDynamicCourse(id: "a", name: "A", englishName: "", className: "A", percent: 80,
                                         points: 3, level: nil, ranges: [], categories: parts, includedInGpa: true)
        let project = RemainingItem(id: "1", course: "A", title: "Final Project", category: "作业", maximum: 12, project: "项目学习")
        let exam = RemainingItem(id: "2", course: "A", title: "Final exam", category: "Exam", maximum: 80)
        func model(_ settings: RemainingSettings = .init(), locked: Bool = false) -> RemainingCourse {
            RemainingCourse(course: entry, school: course, items: [project, exam], records: [], settings: settings, locked: locked)
        }
        let m = model()
        assert(m.finals.count == 1 && m.taskCount == 1 && near(m.taskWeight, 0.2) && near(m.examWeight, 0.2))
        assert(near(m.forecast()?.percent, 80) && near(m.forecast(["1": 12, "2": 80])?.percent, 88))
        assert(model(.init(omitted: ["1"])).taskWeight == 0 && near(model(.init(examShare: 75)).examWeight, 0.3))
        let finalOnly = CourseRequirement(target: .points(4), model: m, selected: "2")!
        assert(finalOnly.needed == 64 && finalOnly.maximum == 80 && near(finalOnly.ceiling, 84))
        assert(m.forecast(["2": 63.99])?.points == 3)
        let projectOnly = CourseRequirement(target: .percent(82), model: m, selected: "1")!
        assert(near(projectOnly.needed, 10.8) && near(projectOnly.result, 82))
        let impossible = CourseRequirement(target: .percent(86), model: m, selected: "2")!
        assert(impossible.needed == nil && impossible.scores.isEmpty && near(impossible.result, 84))
        let together = CourseRequirement(target: .percent(86), model: m)!
        assert(together.scores.count == 2 && near(m.forecast(together.scores)?.percent, together.result))
        assert(together.result >= 86 && together.result < 86.02)
        assert(CourseRequirement(target: .percent(0), model: m, selected: "1")?.needed == 0)
        assert(CourseRequirement(target: .points(4), model: model(locked: true)) == nil)
        assert(CourseRequirement(target: .percent(80), model: model(.init(omitted: ["1"])), selected: "1") == nil)
        let data = CourseGrades(school: course, rule: GradingRule())!
        assert(near(CourseRequirement(target: .percent(82), entry: entry, data: data,
                                      group: "项目学习", maximum: 12)?.needed, 10.8))
        assert(CourseRequirement(target: .percent(90), entry: entry, data: data, group: "项目学习", maximum: 0) == nil)
        assert(CourseTarget.points(4).countNeeded(entry: entry, data: data, group: "项目学习", maximum: 12, expected: 12) == 0)
        assert(CourseTarget.points(5).countNeeded(entry: entry, data: data, group: "项目学习", maximum: 12, expected: 12) == 10)
        assert(CourseTarget.points(5).countNeeded(entry: entry, data: data, group: "项目学习", maximum: 12, expected: 10) == nil)
        print("Passed: raw score thresholds, single-course goals, grouped recovery, locked and excluded items.")
        var goal = GoalSettings(target: "5")
        goal.options = PlanOptions(goal: .custom, strategy: .minimum)
        let plan = ScorePlan([m], goal: goal)!
        assert(plan.reachable == 4 && plan.projection == 4 && !plan.achieved)
        assert(near(plan.rows[0].after.percent, 80))
        assert(near(m.inputs.first?.score, 9.6) && near(m.inputs.last?.score, 64))
        let preset = model(.init(taskRate: 95))
        goal.target = "4"
        let targeted = ScorePlan([preset], goal: goal)!
        assert(near(targeted.rows[0].changes["2"], 52) && targeted.rows[0].changes["1"] == nil)
        assert(preset.forecast(["2": 51.99])?.points == 3)
        let noFinal = m.rebuild(.init(), false, false)
        assert(noFinal.inputs.count == 1 && near(noFinal.forecast(["1": 12])?.percent, 84))
        var entered = RemainingSettings()
        entered.setScore("８。４", id: "1", pin: true)
        entered.setScore("80.01", id: "2", pin: true)
        assert(model(entered).forecast() == nil && model(entered, locked: true).forecast()?.points == 3)
        entered.setScore("0", id: "2", pin: true)
        assert(near(model(entered).forecast()?.percent, 62))
        assert(ScorePlan([model(entered)], goal: goal)!.reachable == 3)
        entered.setScore("", id: "2", pin: false)
        let pinned = model(entered)
        assert(CourseRequirement(target: .points(4), model: pinned, selected: "1") == nil)
        assert(CourseRequirement(target: .points(4), model: pinned)?.scores == ["2": 72])
        goal.setSettings(entered, for: m.id)
        goal.options.strategy = .fewest
        var batch = goal
        batch.fill([model(entered)], tasks: 87.5, exams: 92)
        assert(batch.remaining?["a"]?.scores?["1"] == "８。４")
        assert(near(GradePoints.number(batch.remaining?["a"]?.scores?["2"]), 73.6))
        let recovery = ScorePlan([model(entered)], goal: goal)!
        assert(recovery.rows[0].changes == ["2": 72] && recovery.achieved)
        recovery.apply(to: &goal)
        let saved = SavedPlan(goal, name: "Recovery")
        assert(saved.forecast([m], prior: .init()) == recovery.projection)
        goal.plans = [saved]
        let stored = try! JSONEncoder().encode(goal)
        assert(try! JSONDecoder().decode(GoalSettings.self, from: stored) == goal)
        goal.options.scope = .tasks
        assert(ScorePlan([model(entered)], goal: goal)!.reachable == 3)
        goal.options.scope = .all
        entered.floor = "89"
        let floor = ScorePlan([model(entered)], goal: goal)!
        assert(!floor.achieved && floor.rows[0].blocked && floor.projection == 4)
        entered.floor = "81"
        goal.options.goal = .courses
        assert(near(ScorePlan([model(entered)], goal: goal)?.rows[0].after.percent, 81))
        entered.floor = "101"
        assert(ScorePlan([model(entered)], goal: goal) == nil)
        saved.restore(into: &goal)
        assert(goal.options.goal == .custom && goal.options.scope == .all)
        let fixed = RemainingCourse(course: regular, school: nil, items: [], records: [])
        assert(ScorePlan([model(locked: true)], goal: goal)!.reachable == 3)
        goal = GoalSettings(cumulative: true, pastAverage: "2", pastCredits: "3")
        goal.options.goal = .gain
        goal.options.gain = "0.50"
        let cumulative = ScorePlan([m, fixed], goal: goal)!
        assert(near(cumulative.target, 16.0/6 + 0.5) && cumulative.reachable == 3 && !cumulative.achieved)
        goal = GoalSettings(target: "0")
        goal.options = PlanOptions(goal: .custom, strategy: .minimum)
        assert(ScorePlan([m, fixed], goal: goal)!.projection == 2)
        goal.protectTiers = true
        assert(ScorePlan([m], goal: goal)!.projection == 3)
        let examGrade = SchoolGrade(id: "2", course: "A", subject: "A", title: "Final exam", category: "期中/期末",
                                    day: nil, score: "0", total: "80", level: nil, exempt: false)
        let completed = RemainingCourse(course: entry, school: course, items: [project], records: [examGrade])
        assert(!completed.hasExam && completed.inputs.count == 1)
        let synced = RemainingCourse(course: entry, school: course, items: [project, exam], records: [examGrade])
        assert(synced.inputs.count == 1 && synced.unmatched.isEmpty)
        let hypothetical = RemainingItem(id: "new", course: "A", title: "Test", category: "?", maximum: 5)
        var draft = RemainingSettings(added: [hypothetical])
        assert(model(draft).unmatched.count == 1)
        draft.categories = ["new": "项目学习"]
        assert(model(draft).unmatched.isEmpty && model(draft).taskCount == 2)
        draft.setScore("4.25", id: "new", pin: true)
        let second = RemainingCourse(course: regular, school: course, items: [project, exam], records: [])
        for strategy in [PlanOptions.Strategy.balanced, .fewest, .minimum] {
            for scope in [PlanOptions.Scope.all, .exams, .tasks] {
                for target in ["0", "3.1", "3.5", "3.9", "5"] {
                    var config = GoalSettings(target: target, remaining: [m.id: draft])
                    config.options = PlanOptions(goal: .custom, scope: scope, strategy: strategy)
                    let models = [model(draft), second]
                    let solution = ScorePlan(models, goal: config)!
                    assert(solution.projection + 1e-9 >= min(solution.reachable, solution.target))
                    assert(solution.rows[0].changes["new"] == nil)
                    solution.apply(to: &config)
                    assert(near(SavedPlan(config, name: "Test").forecast(models, prior: .init()), solution.projection))
                }
            }
        }
        print("Passed: item forecasts, recovery, pinned scores, custom floors, cumulative targets and scenario replay.")
    }

    static func checkQuickPlan() {
        let scale = GPAScale("0=0\n60=2\n80=3\n90=4")!
        let entry = GoalCourse(id: "a", name: "A", percent: 80, points: 3, credits: 2, scale: scale, bonus: 1)
        let regular = GoalCourse(id: "b", name: "B", percent: 90, points: 4, credits: 1, scale: scale, bonus: 0)
        assert(near(GoalCourse.maximum([entry,regular]), 14.0/3))
        let parts = [SchoolGradeCategory(name: "项目学习", englishName: "Project", weight: 60, score: 80,
                                         level: nil, children: [], estimatedCount: 2),
                     SchoolGradeCategory(name: "期中/期末", englishName: "", weight: 40, score: 80,
                                         level: nil, children: [], estimatedCount: nil)]
        let course = SchoolDynamicCourse(id: "a", name: "A", englishName: "", className: "A", percent: 80,
                                         points: 3, level: nil, ranges: [], categories: parts, includedInGpa: true)
        let project = RemainingItem(id: "1", course: "A", title: "Final Project", category: "作业", maximum: 12, project: "项目学习")
        let exam = RemainingItem(id: "2", course: "A", title: "Final exam", category: "Exam", maximum: 80)
        func model(_ settings: RemainingSettings = .init(), locked: Bool = false) -> RemainingCourse {
            RemainingCourse(course: entry, school: course, items: [project, exam], records: [], settings: settings, locked: locked)
        }
        let m = model()
        assert(m.finals.count == 1 && m.taskCount == 1 && near(m.taskWeight, 0.2) && near(m.examWeight, 0.2))
        assert(near(m.percent(rate: 100), 88) && near(m.percent(rate: 80), 80))
        assert(model(.init(taskRate: 95)).minimum(for: 4) == 65)
        assert(model(.init(omitted: ["1"])).taskWeight == 0 && model(.init(examShare: 75)).examWeight == 0.3)
        let plan = RemainingPlan(courses: [m], target: 5)!
        assert(plan.reachable == 4 && plan.projection == 4 && plan.rows[0].rate == 80)
        assert(plan.rows[0].needed(12) == 9.6 && plan.rows[0].needed(80, exam: true) == 64)
        assert(plan.rows[0].examGoal == 64 && plan.rows[0].examMaximum == 80)
        assert(RemainingPlan.Row(model: m, rate: 80.01, points: 4).examGoal == 65)
        assert(GradeTrial(plan: plan).gpa([m]) == plan.projection)
        let preset = model(.init(taskRate: 95))
        let targeted = RemainingPlan(courses: [preset], target: 4)!
        var scratch = GradeTrial(plan: targeted)
        assert(scratch.rate(preset, exam: true) == 65 && scratch.rate(preset, exam: false) == 95)
        assert(scratch.gpa([preset]) == targeted.projection)
        scratch.examInputs["a"] = "64.99"
        assert(scratch.gpa([preset]) == 3)
        assert(scratch.nextExamScore(preset)?.score == 65 && scratch.nextExamScore(preset)?.points == 4)
        assert(GradeTrial(rate: 100).nextExamScore(preset) == nil)
        scratch.taskInputs["a"] = "101"
        assert(scratch.gpa([preset]) == nil && scratch.gpa([model(locked: true)]) == 3)
        scratch.taskInputs["a"] = ""
        scratch.examInputs["a"] = "８０"
        assert(near(scratch.forecast(preset)?.percent, 82))
        assert(scratch.gpa([m]) == 4 && preset.settings.taskRate == 95)
        assert(RemainingPlan(courses: [model(locked: true)], target: 5)!.reachable == 3)
        let fixed = RemainingCourse(course: regular, school: nil, items: [], records: [])
        var prior = GPACreditTotal()
        prior.add(points: 2, credits: 3)
        assert(RemainingPlan(courses: [m, fixed], target: 4, prior: prior)!.reachable == 3)
        assert(GradeTrial(rate: 100).gpa([m, fixed], prior: prior) == 3)
        assert(GradeTrial(rate: 0).gpa([m, fixed]) == 2)
        let second = RemainingCourse(course: regular, school: course, items: [project, exam], records: [])
        var draft = GradeTrial(rate: 75)
        draft.examInputs["b"] = "84"
        let suggestion = draft.examSuggestion([m, second], prior: prior)!
        assert(suggestion.id == "a" && suggestion.score == 85 && suggestion.from == 75)
        assert(draft.examSuggestion([m, second], focusedID: "b")?.score == 85)
        draft.examInputs[suggestion.id] = String(suggestion.score)
        assert(draft.gpa([m, second], prior: prior) == suggestion.gpa)
        assert(draft.examSuggestion([m, second], prior: prior)?.id == "b")
        assert(draft.examSuggestion([m, fixed], prior: prior) == nil)
        draft.taskInputs["a"] = "invalid"
        assert(draft.examSuggestion([m, second]) == nil)
        assert(RemainingPlan(courses: [m], target: 0, protect: true)!.projection == 3)
        print("Passed: weighted GPA limit, finals, project assignments, locked and omitted scores, fixed-rate and cumulative planning.")

        // Preferences written by the public 1.23 build have no per-item or strategy keys.
        let legacy = #"{"lockedCourses":[],"cumulative":false,"pastAverage":"","pastCredits":"","target":"3.70","remaining":{"a":{"examShare":45,"taskRate":95,"omitted":[],"counts":{"项目学习":3}}},"forecasts":{"b":"89"}}"#
        let migrated = try! JSONDecoder().decode(GoalSettings.self, from: Data(legacy.utf8))
        assert(migrated.options.goal == .custom && migrated.options.includeFinals)
        assert(migrated.targetValue == 3.7 && migrated.forecasts?["b"] == "89")
        let priorSettings = migrated.remaining!["a"]!
        assert(model(priorSettings).fixedRate == 95 && model(priorSettings).groups.first?.count == 3)

        var detailed = RemainingSettings()
        detailed.added = [RemainingItem(id: "new", course: "A", title: "Practice", category: "?", maximum: 7)]
        detailed.categories = ["new": "项目学习"]
        detailed.setScore("8.4", id: "1", pin: true)
        detailed.floor = "81"
        let shared = model(detailed)
        assert(shared.trialTasks.map(\.id) == ["new"] && shared.trialExams.map(\.id) == ["2"])
        var settings = GoalSettings(remaining: [shared.id: detailed])
        let scenario = SavedPlan(settings, name: "Before")
        settings.plans = [scenario]
        var preview = GradeTrial(rate: 80)
        preview.taskInputs["a"] = "87.25"
        preview.examInputs["a"] = "92.33"
        let before = preview.forecast(shared)!
        assert(preview.apply([shared], to: &settings))
        let applied = settings.remaining!["a"]!
        assert(applied.scores?["1"] == "8.4" && applied.fixed == ["1"] && applied.categories == detailed.categories)
        assert(near(GradePoints.number(applied.scores?["new"]), 6.1075) && near(GradePoints.number(applied.scores?["2"]), 73.864))
        assert(near(model(applied).forecast()?.percent, before.percent!) && model(applied).forecast()?.points == before.points)
        assert(settings.plans == [scenario] && applied.added == detailed.added && applied.floor == "81")
        assert(applied.resettingRates.scores == applied.scores && applied.resettingRates.added == applied.added)
        let validSettings = settings
        preview.examInputs["a"] = "101"
        assert(!preview.apply([shared], to: &settings) && settings == validSettings)
        let coursework = shared.rebuild(applied, false, false)
        assert(coursework.trialExams.isEmpty && preview.nextExamScore(coursework) == nil)
        assert(preview.apply([coursework], to: &settings))
        assert(settings.remaining?["a"]?.scores?["2"] == applied.scores?["2"])
        var omitted = applied
        omitted.omitted = ["new"]
        omitted.setScore("0", id: "2", pin: true)
        let allPinned = model(omitted)
        assert(!allPinned.active && GradeTrial(rate: 100).forecast(allPinned)?.percent == allPinned.forecast()?.percent)
        assert(GradeTrial(rate: 0).forecast(allPinned)?.points == GradeTrial(rate: 100).forecast(allPinned)?.points)
        assert(RemainingPlan(courses: [allPinned], target: 0)!.blocked == ["A"])
        assert(GradeTrial(rate: 100).nextExamScore(allPinned) == nil)
        let isolated = RemainingCourse(course: entry, school: course, items: [project, exam], records: [], archived: true)
        assert(!isolated.active && preview.forecast(isolated)?.percent == entry.percent)
        let ranges = [SchoolGPARange(minimum: 0, maximum: 80, includesMinimum: true, includesMaximum: false, level: "C", points: 2),
                      SchoolGPARange(minimum: 80, maximum: 100, includesMinimum: true, includesMaximum: true, level: "B", points: 3)]
        let graded = GoalCourse(id: "b", name: "B", percent: 80, points: 3, credits: 1, scale: GPAScale(ranges: ranges), bonus: 0)
        let other = RemainingCourse(course: graded, school: course, items: [project, exam], records: [])
        for includeFinals in [false, true] {
            for locked in [false, true] {
                let rows = [shared.rebuild(detailed, false, includeFinals), other.rebuild(.init(), locked, includeFinals)]
                for threshold in [0.0, 2.75, 3.0, 4.1] {
                    var goal = GoalSettings(lockedCourses: locked ? ["b"] : [], cumulative: true,
                                            pastAverage: "2", pastCredits: "3", remaining: ["a": detailed])
                    goal.options.includeFinals = includeFinals
                    let plan = RemainingPlan(courses: rows, target: threshold, prior: prior)!
                    let draft = GradeTrial(plan: plan)
                    assert(near(draft.gpa(rows, prior: prior), plan.projection))
                    assert(draft.apply(rows, to: &goal))
                    assert(near(SavedPlan(goal, name: "Round trip").forecast(rows, prior: prior), plan.projection))
                    let first = rows[0].rebuild(goal.remaining!["a"]!, false, includeFinals)
                    assert(first.forecast()!.percent! + 1e-10 >= 81 && first.settings.scores?["1"] == "8.4")
                    if locked { assert(goal.remaining?["b"] == nil) }
                }
            }
        }
        print("Passed: old settings, custom items, pinned zero, omitted work, raw mark conversion and 16 target-to-preview-to-saved GPA scenarios.")
    }

    static func checkGoalPlanner() {
        let scale = GPAScale("0=0\n60=2\n80=3\n90=4")!
        let a = GoalCourse(id: "a", name: "A", percent: 89, points: 3, credits: 1, scale: scale, bonus: 0)
        let b = GoalCourse(id: "b", name: "B", percent: 79, points: 2, credits: 2, scale: scale, bonus: 0)
        let plan = SemesterGoal(courses: [a,b], target: 3.3)!
        assert(plan.changes.map(\.id).sorted() == ["a", "b"] && abs(plan.projection - 10.0/3) < 1e-8)
        assert(SemesterGoal(courses: [a,b], target: 3.5, locked: ["b"])!.ceiling < 3.5)
        assert(SemesterGoal(courses: [a,b], target: 2)!.changes.isEmpty)
        var prior = GPACreditTotal()
        prior.add(points: 2, credits: 3)
        assert(SemesterGoal(courses: [a,b], target: 3.1, prior: prior)!.ceiling == 3)
        assert(GradingRule().planningCredits == 1)
        let fixed = GoalCourse(id: "c", name: "C", percent: nil, points: nil, credits: 1, scale: nil, bonus: 0)
        assert(SemesterGoal(courses: [a,fixed], target: 3) == nil)
        let c = GoalCourse(id: "c", name: "C", percent: 79, points: 2, credits: 1, scale: scale, bonus: 0)
        let balanced = SemesterGoal(courses: [a, c], target: 3.5)!
        let focused = SemesterGoal(courses: [a, c], target: 3.5, fewestCourses: true)!
        assert(balanced.changes.map(\.rise) == [1, 1])
        assert(focused.changes.map(\.id) == ["c"] && focused.changes[0].threshold == 90)
        assert(focused.projection == 3.5 && balanced.projection == 3.5)
        assert(a.holdPercent == 80 && a.nextTier?.minimum == 90)
        let old = #"{"lockedCourses":[],"cumulative":false,"pastAverage":"","pastCredits":"","target":"3.75"}"#
        var settings = try! JSONDecoder().decode(GoalSettings.self, from: Data(old.utf8))
        assert(settings.targetValue == 3.75 && settings.forecast(a)?.points == 3)
        settings.setForecast("９０．５", for: a.id)
        assert(settings.forecast(a)?.points == 4)
        settings.setForecast("101", for: a.id)
        assert(settings.forecast(a) == nil)
        settings.lockedCourses.insert(a.id)
        assert(settings.forecast(a)?.points == 3)
        settings.cumulative = true
        assert(settings.prior == nil)
        settings.pastAverage = "3.20"
        settings.pastCredits = "5"
        assert(near(GoalCourse.total([a], prior: settings.prior!)?.average, 19.0 / 6))
        let earlier = GradingRule(pastPoints: ["": GradePoints(earned: 340, possible: 400)])
        let math = CourseGrades(records: [], rule: earlier)
        let model = TaskProjection.Course(goal: a, grades: math)
        let tasks = [PlannedGrade(course: "a"), PlannedGrade(course: "a")]
        let trial = TaskProjection(courses: [model], items: tasks, prior: GPACreditTotal())!
        assert(trial.minimumShare(target: 4) == 100 && trial.minimumShare(target: 3) == 70)
        assert(trial.average(fraction: 0) == 0 && trial.average() == 3 && trial.average(fraction: 1) == 4)
        assert(trial.minimumShare(target: 4.1) == nil)
        let combined = TaskProjection(courses: [model], items: tasks, prior: prior)!
        assert(combined.average(fraction: 1) == 2.5 && combined.minimumShare(target: 2.5) == 100)
        assert(TaskProjection(courses: [model], items: [PlannedGrade(course: "absent")], prior: prior) == nil)
    }

    static func checkGradeAnalysis() {
        // A single result must not collapse the axis. Include both the estimate and target.
        let close = gradeAxis([3.92, 4, 4.06], step: 0.25)
        assert(close == 3.75...4.25)
        assert(gradeAxis([0], step: 5) == 0...5)
        assert(gradeAxis([95, 95], step: 5) == 90...100)
        assert(gradeAxis([.nan, .infinity], step: 5) == 0...1)
        assert(gradeAxis([0, 100, 105], step: 5).contains(105))

        let score = SchoolGrade(id: "1", course: "math", subject: "Math", title: "Grade", category: "Work",
                                day: "2026-11-20", score: "340", total: "400", level: nil, exempt: false)
        var preferences = GradePreferences()
        let actual = OverallEstimate(records: [score], courses: ["math", "art"], term: "fall", preferences: preferences)
        assert(actual.total.average == 3 && actual.total.courses == 1 && actual.eligible == 2)
        assert(actual.maximum == 5)
        let ap = SchoolGrade(id: "ap", course: "AP物理", subject: "Physics", title: "Exam", category: "",
                             day: nil, score: "85", total: "100", level: nil, exempt: false)
        assert(OverallEstimate(records: [score, ap], courses: [], term: "fall", preferences: preferences).total.average == 3.5)
        preferences.weightedEstimate = false
        assert(OverallEstimate(records: [score, ap], courses: [], term: "fall", preferences: preferences).total.average == 3)
        preferences.weightedEstimate = true
        let key = "fall\u{1f}math"
        let plan = [GradeSectionInput(weight: "60", score: "100"), GradeSectionInput(weight: "40", score: "75")]
        preferences.sectionPlans = [key: plan]
        let projected = OverallEstimate(records: [score], courses: ["math"], term: "fall", preferences: preferences, projected: true)
        assert(projected.valid && projected.total.average == 4)
        assert(projected.cumulative(prior: PriorGPA(average: "3", credits: "3")) == 3.25)
        let observed = OverallEstimate(records: [score], courses: [], term: "fall", preferences: preferences)
        assert(observed.total.average == 3)
        preferences.sectionPlans = [key: Array(plan.prefix(1))]
        assert(!OverallEstimate(records: [score], courses: [], term: "fall", preferences: preferences, projected: true).valid)
        let points = CourseGrades(records: [score], rule: GradingRule())
        assert(points.percent() == 85)
        assert(near(points.requiredScore(target: 85, addedMaximum: 100, in: ""), 85))
        assert(near(points.requiredScore(target: 90, addedMaximum: 100, in: ""), 110))
        assert(points.minimumCount(target: 90, maximum: 100, expected: 100, in: "") == 2)
        assert(points.minimumCount(target: 90, maximum: 100, expected: 95, in: "") == 4)
        assert(points.minimumCount(target: 90, maximum: 100, expected: 90, in: "") == nil)

        let zero = SchoolGrade(id: "2", course: "math", subject: "Math", title: "Zero", category: "Quiz",
                               day: nil, score: "0", total: "100", level: nil, exempt: false)
        assert(CourseGrades(records: [score, zero], rule: GradingRule()).percent() == 68)
        assert(CourseGrades(records: [score, zero], rule: GradingRule(), excluded: [zero.id]).percent() == 85)
        var weighted = GradingRule()
        weighted.weighted = true
        weighted.weights = ["Work": "60", "Quiz": "40"]
        weighted.pastPoints = ["Quiz": GradePoints(earned: 80, possible: 100), "": GradePoints(earned: 5, possible: 100)]
        let course = CourseGrades(records: [score], rule: weighted)
        assert(near(course.percent(), 83))
        assert(near(course.requiredScore(target: 84.8, addedMaximum: 100, in: "Work"), 100))
        weighted.weights["Quiz"] = "35"
        assert(CourseGrades(records: [score], rule: weighted).percent() == nil)

        weighted.weights = ["Work": "20", "Quiz": "15", "Project": "20", "Exam": "30", "Participation": "15"]
        weighted.pastPoints = [
            "Work": GradePoints(earned: 96, possible: 100),
            "Quiz": GradePoints(earned: 100, possible: 100),
            "Exam": GradePoints(earned: 98, possible: 100),
            "Participation": GradePoints(earned: 100, possible: 100)
        ]
        assert(CourseGrades(records: [], rule: weighted).percent() == nil)
        weighted.ignoreUngradedCategories = true
        let missingProject = CourseGrades(records: [], rule: weighted)
        assert(near(missingProject.percent(), 98.25))
        assert(near(missingProject.percent(additional: GradePoints(earned: 90, possible: 100), to: "Project"), 96.6))
        assert(near(missingProject.requiredScore(target: 97, addedMaximum: 100, in: "Project"), 92))
        assert(near(missingProject.requiredScore(target: 98.75, addedMaximum: 100, in: "Work"), 100))
        assert(missingProject.minimumCount(target: 98.75, maximum: 100, expected: 100, in: "Work") == 1)
        weighted.pastPoints["Project"] = GradePoints(earned: 0, possible: 100)
        assert(near(CourseGrades(records: [], rule: weighted).percent(), 78.6))

        let schoolJSON = """
        {"id":"c","name":"Synthetic","englishName":"","className":"","percent":88.2,"points":3.3,
         "ranges":[{"minimum":87,"maximum":89.9,"includesMinimum":true,"includesMaximum":true,"level":"B+","points":3.3},
                   {"minimum":90,"maximum":100,"includesMinimum":true,"includesMaximum":true,"level":"A","points":4}],
         "categories":[{"name":"Work","englishName":"","weight":60,"score":86,"children":[],"estimatedCount":4},
                       {"name":"Exam","englishName":"","weight":40,"score":91.5,"children":[]}]}
        """
        let school = try! JSONDecoder().decode(SchoolDynamicCourse.self, from: Data(schoolJSON.utf8))
        let reconciled = CourseGrades(school: school, rule: GradingRule())!
        assert(near(reconciled.percent(), 88.2))
        assert(near(reconciled.percent(additional: GradePoints(earned: 9, possible: 10), to: "Work"), 88.68))
        assert(near(reconciled.percent(additional: GradePoints(earned: 90, possible: 100), to: "Work"), 88.68))
        assert(near(reconciled.requiredScore(target: 90, addedMaximum: 20, in: "Work", count: 2), 19))
        assert(reconciled.minimumCount(target: 90, maximum: 10, expected: 9.5, in: "Work") == 2)
        assert(reconciled.requiredScore(target: 90, addedMaximum: 100, in: "Exam") == nil)
        assert(near(reconciled.neededCategoryPercent(target: 90, in: "Exam"), 96))
        assert(school.scale?.points(at: 89.94) == 3.3 && school.scale?.points(at: 89.96) == 4)
        assert(school.scale?.minimumPercent(for: 4) == 90)
        let threshold = school.scale!.thresholds.first { $0.points == 4 }!.minimum
        assert(school.scale?.points(at: threshold) == 4)
        assert(school.scale?.points(at: (threshold * 100 - 1).rounded() / 100) == 3.3)
        assert(near(reconciled.finalPercent(overrides: ["Exam": "100"]), 91.6))
        assert(near(reconciled.finalPercent(overrides: ["Work": "0"]), 36.6))
        assert(reconciled.finalPercent(overrides: ["Exam": "110"]) == nil)
        assert(near(reconciled.withCounts(["Exam": "2"]).percent(additional: GradePoints(earned: 20, possible: 20),
                                                                  to: "Exam"), 89.33333333333))

        let work = PlannedGrade(course: "c", category: "Work", maximum: "10", expected: "10")
        let secondWork = PlannedGrade(course: "c", category: "Work", maximum: "100", expected: "95")
        let exam = PlannedGrade(course: "c", category: "Exam", maximum: "20", expected: "20")
        let single = reconciled.impact(of: [work])!
        assert(near(single.categories[0].before, 86) && near(single.categories[0].after, 88.8))
        assert(near(single.coursePercent, 89.88))
        assert(reconciled.impact(of: [work, exam]) == nil)
        let combined = reconciled.impact(of: [work, secondWork, exam], assumedCounts: ["Exam": 2])!
        assert(combined.categories.map(\.id) == ["Exam", "Work"])
        assert(near(combined.categories[0].after, 94.33333333333333))
        assert(near(combined.categories[1].after, 89.83333333333333))
        assert(near(combined.coursePercent, 91.63333333333333))
        assert(school.scale?.points(at: combined.coursePercent) == 4)
        let missing = PlannedGrade(course: "c", category: "Work", maximum: "10", expected: "0")
        assert(near(reconciled.impact(of: [missing])?.categories.first?.after, 68.8))
        let invalid = PlannedGrade(course: "c", category: "Manual label", maximum: "10", expected: "9")
        assert(reconciled.impact(of: [invalid]) == nil)

        let scale = GPAScale("90=4.0\n85=3.5\n80=3.0\n0=0")!
        assert(scale.points(at: 89.999) == 3.5 && scale.points(at: 90) == 4)
        assert(GPAScale("0=4\n90=3") == nil)
        var other = GPACreditTotal()
        other.add(points: 3, credits: 3)
        other.add(points: 4, credits: 3)
        assert(scale.minimumPercent(for: other.pointsNeeded(to: 3.7, courseCredits: 4)) == 90)
        other.add(points: 3.5, credits: 4)
        assert(other.average == 3.5)
        print("Passed: GPA thresholds, honors rules inputs, weighted categories, published zero, next score and minimum count.")
    }

    static func near(_ value: Double?, _ target: Double) -> Bool {
        value.map { abs($0 - target) < 1e-8 } ?? false
    }

    @MainActor static func checkAppearance() {
        let suite = "appearance-checks." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        AppIconChoice.prepare(prefs)
        assert(prefs.string(forKey: "appearanceTheme") == "otter")
        assert(prefs.string(forKey: "appearanceIcon") == "bookOtter")
        assert(prefs.bool(forKey: "iconBackgroundEnabled"))
        prefs.set(false, forKey: "iconBackgroundEnabled")
        prefs.set("rose", forKey: "widgetColor1")
        prefs.set("unknown", forKey: "widgetColor2")
        for theme in DeskTheme.allCases {
            prefs.set(theme.rawValue, forKey: "appearanceTheme")
            for icon in AppIconChoice.allCases {
                prefs.set(icon.rawValue, forKey: "appearanceIcon")
                AppIconChoice.prepare(prefs)
                assert(prefs.string(forKey: "appearanceIcon") == icon.rawValue)
                assert(prefs.string(forKey: "appearanceTheme") == theme.rawValue)
                assert(!prefs.bool(forKey: "iconBackgroundEnabled"))
            }
            prefs.set("unknown", forKey: "appearanceIcon")
            AppIconChoice.prepare(prefs)
            assert(prefs.string(forKey: "appearanceIcon") == theme.icon.rawValue)
        }
        prefs.set("unknown", forKey: "appearanceTheme")
        prefs.set("bad value", forKey: "iconBackgroundEnabled")
        AppIconChoice.prepare(prefs)
        assert(prefs.string(forKey: "appearanceTheme") == "otter" && prefs.bool(forKey: "iconBackgroundEnabled"))
        assert(prefs.string(forKey: "widgetColor1") == "rose" && prefs.string(forKey: "widgetColor2") == "theme")

        for scheme in [ColorScheme.light, .dark] {
            var env = EnvironmentValues()
            env.colorScheme = scheme
            func luminance(_ color: Color) -> Double {
                let value = color.resolve(in: env)
                return 0.2126 * Double(value.linearRed) + 0.7152 * Double(value.linearGreen) + 0.0722 * Double(value.linearBlue)
            }
            func verify(_ color: Color, over background: Color) {
                let a = luminance(color), b = luminance(background)
                let ratio = (max(a, b) + 0.05) / (min(a, b) + 0.05)
                assert(ratio >= 4.5, "Contrast \(ratio) for \(color) / \(background) in \(scheme)")
            }
            for theme in DeskTheme.allCases {
                verify(theme.selectionText(in: scheme), over: theme.primary)
                verify(theme.primary, over: theme.background)
                verify(theme.systemAccent(in: scheme), over: scheme == .dark ? Color(white: 0.18) : .white)
                for shade in WidgetColor.allCases {
                    let colors = shade.palette(theme: theme)
                    verify(colors.accent, over: colors.surface)
                    verify(colors.accent, over: colors.card)
                }
            }
        }
        print("Passed: theme and icon restoration, invalid preferences and light/dark contrast for all widget colors.")
    }

    @MainActor static func checkIconVariants(in bundle: Bundle) {
        for choice in AppIconChoice.allCases {
            let transparent = choice.image(background: false, bundle: bundle)!
            let backdrop = choice.image(background: true, bundle: bundle)!
            for image in [transparent, backdrop] {
                assert(image.isValid && !image.isTemplate && image.size.width == image.size.height)
                assert(image.size == NSSize(width: 512, height: 512))
                assert(image.representations.contains { $0.pixelsWide == 1024 && $0.pixelsHigh == 1024 })
                for x in [0.0, 0.99] {
                    for y in [0.0, 0.99] {
                        assert(alpha(of: image, x: x, y: y) == 0, "Opaque corner on \(choice)")
                    }
                }
            }
            assert((transparent !== backdrop) == choice.supportsBackground)
            guard choice.supportsBackground else { continue }
            let corner = alpha(of: backdrop, x: 0, y: 0)
            let tile = alpha(of: backdrop, x: 0.50, y: 0.13)
            let revealsBackground = [0.15, 0.25, 0.50, 0.75, 0.85].contains { x in
                [0.15, 0.25, 0.50, 0.75, 0.85].contains { y in
                    alpha(of: backdrop, x: x, y: y) >= 250 && alpha(of: transparent, x: x, y: y) < 15
                }
            }
            assert(corner == 0 && tile >= 250 && revealsBackground, "Invalid background for \(choice)")

        }
        let classic = AppIconChoice.classic.image(background: false, bundle: bundle)!
        assert(alpha(of: classic, x: 0, y: 0) == 0)
        assert(alpha(of: classic, x: 0.10, y: 0.10) == 0)
        assert(alpha(of: classic, x: 0.50, y: 0.50) > 250)
        let bundled = NSImage(contentsOf: bundle.url(forResource: "AppIcon", withExtension: "icns")!)!
        assert(alpha(of: bundled, x: 0, y: 0) == 0, "Bundled Finder icon must have transparent corners")
        print("Passed: separate themed icon backgrounds, fully transparent corners, and original icon.")
    }

    private struct ThemeSample: View {
        @Environment(\.deskTheme) var theme
        var body: some View { theme.background }
    }

    @MainActor static func checkRetainedPages() {
        typealias Pages = RetainedPages<DeskPage, Int, Text>
        let container = Pages.Container(frame: NSRect(x: 0, y: 0, width: 980, height: 600))
        var builds = 0
        func visit(_ page: DeskPage, revision: Int = 1, theme: DeskTheme = .otter, locale: String = "zh-Hans") {
            let stamp = Pages.Stamp(theme: theme, scheme: .light, locale: Locale(identifier: locale), revision: revision)
            container.show(page, stamp: stamp) {
                builds += 1
                return AnyView(Text(verbatim: page.rawValue))
            }
            assert(container.subviews.filter { !$0.isHidden }.count == 1)
            assert(container.visible?.frame == container.bounds)
        }
        visit(.grades)
        let first = container.visible
        visit(.planner)
        assert(first?.isHidden == true)
        container.setFrameSize(NSSize(width: 1120, height: 710))
        visit(.grades)
        assert(first === container.visible && builds == 2)
        visit(.grades, revision: 2)
        visit(.grades, revision: 2, theme: .ocean)
        visit(.grades, revision: 2, theme: .ocean, locale: "en")
        visit(.grades, revision: 2, theme: .ocean, locale: "en")
        assert(builds == 5 && container.subviews.count == 2)
        print("Passed: page reuse, current page sizing and data, theme and language invalidation.")
    }

    // With an app bundle argument, also exercise the real window environment.
    // Changing NSApplication.appearance only affects this test process.
    @MainActor static func checkAppearanceTransitions() {
        let app = NSApplication.shared
        let original = app.appearance
        let suite = "appearance-transitions." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { app.appearance = original; prefs.removePersistentDomain(forName: suite) }
        app.appearance = NSAppearance(named: .darkAqua)
        prefs.set("otter", forKey: "appearanceTheme")
        let view = NSHostingView(rootView: ThemeSample().modifier(AppearanceSurface()).defaultAppStorage(prefs))
        let rect = NSRect(x: 0, y: 0, width: 48, height: 48)
        let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
        view.sizingOptions = []
        view.frame = rect
        window.contentView = view
        func waitForColor(_ test: (NSColor) -> Bool) {
            let end = Date().addingTimeInterval(2)
            repeat {
                RunLoop.main.run(until: Date().addingTimeInterval(0.04))
                view.layoutSubtreeIfNeeded()
                let image = view.bitmapImageRepForCachingDisplay(in: rect)!
                view.cacheDisplay(in: rect, to: image)
                if let c = image.colorAt(x: 20, y: 20)?.usingColorSpace(.sRGB), c.alphaComponent > 0.9, test(c) { return }
            } while Date() < end
            fatalError("The existing child view kept the wrong palette")
        }
        waitForColor { $0.blueComponent > $0.redComponent + 0.03 }
        prefs.set("paleo", forKey: "appearanceTheme")
        waitForColor { $0.redComponent > $0.blueComponent + 0.03 }
        prefs.set("classic", forKey: "appearanceTheme")
        waitForColor { $0.redComponent < 0.4 }
        app.appearance = NSAppearance(named: .aqua)
        waitForColor { $0.redComponent > 0.8 }
        print("Passed: live theme changes and restoration of system dark and light appearance.")
    }

    static func alpha(of image: NSImage, x: Double, y: Double) -> UInt8 {
        let width = 128
        var bytes = [UInt8](repeating: 0, count: width * width * 4)
        let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let ctx = CGContext(data: &bytes, width: width, height: width, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: width))
        return bytes[(Int(y * Double(width)) * width + Int(x * Double(width))) * 4 + 3]
    }

    static func checkWidgetAndAttachmentLibrary(in root: URL) throws {
        let path = "/Applications/作业速览.app/Contents/PlugIns/TimetableWidget.appex"
        assert(WidgetRegistration.contains(path, in: "  local.spassignments.desktop.timetable(1)\tid\tdate\t" + path + "\n (1 plug-in)"))
        assert(!WidgetRegistration.contains(path, in: "test\t/tmp" + path))
        assert(!WidgetRegistration.contains(path, in: "  (no matches)"))
        let when = Beijing.parse("2026-11-20T10:00:00+08:00")!
        let pin = WidgetAssignment(id: "task & review/2", title: "Review notes", subject: "Math", due: when, pending: true)
        let day = Beijing.day(when)
        let widget = WidgetSnapshot(theme: "paleo", language: "en",
                                    timetable: Timetable(checkedAt: when, startDay: day, endDay: day, courses: []),
                                    pins: [pin], pinCount: 1)
        let restored = try WidgetSnapshot.decode(from: widget.encoded())
        assert(restored.theme == "paleo" && restored.timetable?.covers(when) == true && restored.pins.first?.due == when)
        assert(URLComponents(url: pin.url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == pin.id)

        // Old snapshots omit both slot settings and GPA; they must still load after upgrading.
        assert(restored.preferredContent == nil && restored.secondContent == nil && restored.gpa == nil)
        var configuredSnapshot = restored
        configuredSnapshot.preferredContent = "deadlines"
        configuredSnapshot.secondContent = "gpa"
        configuredSnapshot.deadlines = [pin]
        configuredSnapshot.gpa = WidgetGPA(schoolValue: "3.65")
        configuredSnapshot.slots = [
            "1": WidgetSlotAppearance(color: "blue", pins: [pin], count: 1),
            "2": WidgetSlotAppearance(color: "lavender", pins: [], count: 0)
        ]
        let saved = try WidgetSnapshot.decode(from: configuredSnapshot.encoded())
        assert(saved.slots?["1"]?.pins.first?.id == pin.id && saved.slots?["1"]?.color == "blue")
        assert(saved.slots?["2"]?.count == 0 && saved.slots?["2"]?.color == "lavender")
        assert(saved.preferredContent == "deadlines" && saved.secondContent == "gpa")
        assert(saved.deadlines?.first?.id == pin.id && saved.gpa?.schoolValue == "3.65")

        let standard = Set(["TimetableWidget", "NextClassWidget", "PinnedAssignmentsWidget"])
        var switched = WidgetSnapshot(theme: "classic", language: saved.language, timetable: saved.timetable,
            pins: saved.pins, pinCount: saved.pinCount, deadlines: saved.deadlines, gpa: saved.gpa,
            preferredContent: saved.preferredContent, secondContent: saved.secondContent, slots: saved.slots)
        assert(switched.changedKinds(since: saved) == standard)
        switched.slots?["1"] = WidgetSlotAppearance(color: "theme", pins: [pin], count: 1)
        var following = saved
        following.slots = switched.slots
        assert(following.changedKinds(since: saved) == ["OverviewSlot1"])
        assert(switched.changedKinds(since: following) == standard.union(["OverviewSlot1"]))

        func simulated(_ lessons: [SchoolLesson]) -> WidgetSnapshot {
            let schedule = Timetable(checkedAt: when.addingTimeInterval(300), startDay: day, endDay: day, courses: lessons)
            return WidgetSnapshot(theme: saved.theme, language: saved.language, timetable: schedule,
                                  pins: saved.pins, pinCount: saved.pinCount, deadlines: saved.deadlines,
                                  gpa: saved.gpa, preferredContent: saved.preferredContent,
                                  secondContent: saved.secondContent, slots: saved.slots)
        }
        var updated = simulated([])
        assert(updated.changedKinds(since: saved).isEmpty)
        updated.gpa = WidgetGPA(schoolValue: "3.75", checkedAt: when)
        assert(updated.changedKinds(since: saved) == ["OverviewSlot2"])
        let lesson = SchoolLesson(id: "lesson", title: "Quiz", startAt: when, endAt: when.addingTimeInterval(600),
                                  room: nil, teacher: nil, temporary: true)
        let latestGPA = updated.gpa
        updated = simulated([lesson])
        updated.gpa = latestGPA
        updated.preferredContent = "nextClass"
        assert(updated.changedKinds(since: saved) == ["OverviewSlot1", "OverviewSlot2", "TimetableWidget", "NextClassWidget"])
        let start = when.addingTimeInterval(-60)
        let dates = updated.timelineDates(from: start, schedule: true, items: [])
        assert(dates.prefix(3) == [start, when, lesson.endAt] && Beijing.clock(dates.last!) == "00:00")
        assert(updated.timelineDates(from: start, schedule: false, items: [pin]).contains(when))
        let local = WidgetSnapshot.file(in: root.appendingPathComponent("account"))
        let mirror = WidgetSnapshot.file(in: root.appendingPathComponent("shared"))
        let encoded = try updated.encoded()
        _ = try WidgetSnapshot.publish(encoded, account: local, mirror: mirror)
        try saved.encoded().write(to: mirror)
        let repaired = try WidgetSnapshot.publish(encoded, account: local, mirror: mirror)
        let mirrored = try WidgetSnapshot.decode(from: Data(contentsOf: mirror))
        assert(repaired && mirrored.gpa?.checkedAt == when && mirrored.gpa?.schoolValue == "3.75")
        print("Passed: targeted widget refresh, class and deadline boundaries, and stale mirror repair.")

        let files = FileManager.default
        let filenames = ["data/tasks/sample/one/notes.txt", "data/tasks/sample/two/notes.txt"]
        for filename in filenames {
            let url = root.appendingPathComponent(filename)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(filename.utf8).write(to: url)
        }
        let attachments = (filenames + ["questions.txt"]).map {
            Attachment(name: "notes.txt", url: nil, localPath: $0, downloadStatus: nil)
        }
        let task = Assignment(id: pin.id, course: "math", subject: "Math", title: pin.title, brief: pin.title,
                              kind: "assignment", status: "未提交", submissionBucket: "unsubmitted",
                              originalTitle: "../ Review: 剩余练习", original: "", taskType: "", submission: nil, grade: nil,
                              assignedDay: day, due: nil, actions: [], attachments: attachments, pending: true,
                              translated: false, detailPending: false)
        let base = root.appendingPathComponent("Selected Folder", isDirectory: true)
        let copies = AttachmentLibrary.copies(for: task, in: root, to: base)
        assert(copies.count == 2 && Set(copies.map(\.destination)).count == 2)
        assert(copies.allSatisfy { $0.folder.deletingLastPathComponent() == base && $0.folder.lastPathComponent.hasPrefix(day) })
        for copy in copies {
            try AttachmentLibrary.makeCopy(copy, in: base)
            assert(AttachmentLibrary.readableCopy(copy, in: base) == copy.destination)
            let saved = try Data(contentsOf: copy.destination)
            assert(saved == (try? Data(contentsOf: copy.source)))
        }
        let edited = Data("local edits".utf8)
        try edited.write(to: copies[0].destination)
        try AttachmentLibrary.makeCopy(copies[0], in: base)
        let after = try Data(contentsOf: copies[0].destination)
        assert(after == edited)

        let redirectedBase = root.appendingPathComponent("Redirected Folder", isDirectory: true)
        let redirected = AttachmentLibrary.copies(for: task, in: root, to: redirectedBase)[0]
        try files.createDirectory(at: redirectedBase, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: redirected.folder, withDestinationURL: root)
        do {
            try AttachmentLibrary.makeCopy(redirected, in: redirectedBase)
            fatalError("A symlink redirected the export outside its folder")
        } catch let error as CocoaError { assert(error.code == .fileWriteNoPermission) }
        print("Passed: widget snapshot and deep-link round-trip; attachment folder, duplicate names, local edits and traversal checks.")
    }

    @MainActor static func checkAnswerWorkflow(in root: URL) async throws {
        let task = Assignment(id: "123", course: "Math", subject: "数学", title: "测验", brief: "",
                              kind: "assignment", status: "已提交", submissionBucket: "submitted", originalTitle: "Quiz",
                              original: "Answer the questions", taskType: "", submission: nil, grade: nil, assignedDay: nil,
                              due: nil, actions: [], attachments: [], pending: true, translated: false, detailPending: false)
        let first = root.appendingPathComponent("questions.txt")
        let other = root.appendingPathComponent("part [2]_#1.txt")
        try "Other question".write(to: other, atomically: true, encoding: .utf8)
        let files = [first, other]
        let firstTask = Assignment(id: "456", course: "Math", subject: "数学", title: "题目", brief: "",
                                   kind: "assignment", status: "未提交", submissionBucket: "unsubmitted", originalTitle: "New",
                                   original: "", taskType: "", submission: nil, grade: nil, assignedDay: nil, due: nil,
                                   actions: [], attachments: [], pending: true, translated: false, detailPending: false)
        let firstPlan = SubmissionDraft().plan(task: firstTask, staged: files, receipt: nil)
        assert(firstPlan.valid && !firstPlan.resubmitting && firstPlan.files == files)
        assert(firstPlan.request(root: root)["keep_ids"] == nil && firstPlan.request(root: root)["revision"] == nil)
        assert(SchoolSubmission(task: firstTask, files: [], text: "new").valid)
        assert(!SchoolSubmission(task: firstTask, files: [], text: "  \n").valid)
        let data = Data(#"{"submitted":true,"graded":false,"revision":"old","answer":"phone","checked_at":100,"files":[{"id":"1","name":"q.pdf","size":101},{"id":"2","name":"q.pdf","size":204}]}"#.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let old = try decoder.decode(SubmissionReceipt.self, from: data)
        let draft = SubmissionDraft()
        let unchanged = draft.plan(task: task, staged: files, receipt: old)
        let fromPhone = draft.plan(task: firstTask, staged: files, receipt: old)
        assert(fromPhone.resubmitting && fromPhone.files.isEmpty && fromPhone.kept == old.files)
        assert(unchanged.kept.count == 2 && unchanged.answer == "phone" && unchanged.files.isEmpty && !unchanged.valid)
        assert(!draft.plan(task: task, staged: files, receipt: nil).valid)
        draft.keep(false, document: "2", in: old)
        let justRemove = draft.plan(task: task, staged: files, receipt: old)
        assert(justRemove.valid && justRemove.kept.map(\.id) == ["1"] && justRemove.files.isEmpty)
        draft.select(other, true)
        let mixed = draft.plan(task: task, staged: files, receipt: old)
        let request = mixed.request(root: root)
        assert(mixed.valid && mixed.resubmitting && mixed.fileCount == 2)
        assert(request["keep_ids"] as? [String] == ["1"] && request["revision"] as? String == "old")
        assert(request["remark"] as? String == "phone" && request["files"] as? [String] == [other.lastPathComponent])
        assert(request["overwrite"] == nil && request["url"] == nil)
        let saved = SubmissionReceipt(submitted: true, graded: false, revision: "saved", answer: "phone",
                                      files: [old.files[0], .init(id: "9", name: other.lastPathComponent, size: 10)], checkedAt: 150)
        assert(mixed.matches(saved) && !mixed.matches(old) && !mixed.matches(nil))
        draft.saved(mixed)
        let afterSave = draft.plan(task: task, staged: files, receipt: saved)
        assert(!afterSave.valid && afterSave.files.isEmpty && afterSave.kept.count == 2)
        draft.edit("Mac", against: old)
        draft.keep(false, document: "1", in: old)
        let latest = SubmissionReceipt(submitted: true, graded: false, revision: "new", answer: "Mobile",
                                       files: old.files, checkedAt: 200)
        assert(draft.needsChoice(latest) && draft.excluded(latest).isEmpty)
        draft.edit("Mac", against: latest)
        assert(!draft.needsChoice(latest))
        draft.edit("", against: latest)
        assert(draft.answer(latest).isEmpty)
        assert(!SchoolSubmission(task: task, files: [], text: "", receipt: old, removedIDs: ["1", "2"]).valid)
        let onlyText = SchoolSubmission(task: task, files: [], text: "  第一题\r\n第二题", receipt: old, removedIDs: ["1", "2"])
        assert(onlyText.valid && onlyText.resubmitting && onlyText.answer == "  第一题\n第二题")
        assert(onlyText.request(root: root)["keep_ids"] as? [String] == [])
        assert(SchoolSubmission(task: task, files: Array(repeating: first, count: 8), text: "x", receipt: old).valid)
        assert(!SchoolSubmission(task: task, files: Array(repeating: first, count: 9), text: "x", receipt: old).valid)
        assert(!SchoolSubmission(task: task, files: [], text: "  \t\n", receipt: old, removedIDs: ["1", "2"]).valid)
        let onlyFiles = SchoolSubmission(task: task, files: files, text: " ", receipt: old)
        assert(onlyFiles.valid && onlyFiles.request(root: root)["files"] as? [String] == files.map(\.lastPathComponent))
        assert(onlyFiles.request(root: root)["remark"] as? String == "")
        assert(SchoolSubmission(task: task, files: [], text: String(repeating: "🌍", count: 500), receipt: old).valid)
        assert(!SchoolSubmission(task: task, files: files, text: String(repeating: "🌍", count: 500) + "a", receipt: old).valid)
        assert(SchoolSubmission.uploadName(URL(fileURLWithPath: "Photo.HEIC")) == "Photo.jpg")
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let source = AnswerSource(task, files: files)
        var memory = AnswerMemory()
        memory.savePrompt("   ")
        assert(memory.savedPrompts.isEmpty)
        memory.savePrompt(" 保留原题编号\n")
        memory.savePrompt("保留原题编号")
        memory.savePrompt("删掉我")
        memory.removePrompt("删掉我")
        memory.remember(AnswerTurn(id: "start", parent: nil, created: now, source: source, prompt: "first request"))
        memory.remember(AnswerTurn(id: "child", parent: "start", created: now + 1200, source: source, prompt: "second request"))
        memory.remember(AnswerTurn(id: "fork", parent: "start", created: now + 60, source: source, prompt: "other branch"))
        memory.remember(AnswerTurn(id: "separate", parent: nil, created: now, source: source, prompt: "same title"))
        try memory.write(in: root)
        let reloaded = try AnswerMemory.load(in: root, at: now + 3599)
        let independent = try AnswerMemory.load(in: root.appendingPathComponent("other-account"), at: now + 3599)
        assert(independent.turns.isEmpty && independent.savedPrompts.isEmpty)
        let thread = reloaded.thread(for: "child", at: now + 3599)
        assert(thread.map(\.id) == ["start", "child"])
        assert(reloaded.thread(for: "start", at: now - 1).isEmpty)
        assert(reloaded.thread(for: "start", at: now + 3600).isEmpty)
        assert(reloaded.thread(for: "child", at: now + 3600).map(\.id) == ["child"])
        let expired = try AnswerMemory.load(in: root, at: now + 4800)
        assert(expired.turns.isEmpty && expired.savedPrompts == ["保留原题编号"])
        let disk = try AnswerMemory.load(in: root, at: now + 3599)
        assert(disk.turns.isEmpty)
        let layout = AnswerDocument(source: source, language: "Chinese")
        let pages = try PageImages.prepare(files)
        assert(pages.map(\.file) == [1, 2] && pages.map(\.number) == [1, 1])
        let markdown = try await layout.generate(pages: pages, prompt: "in order", progress: { _ in }) { parts in
            let header = parts.first!["text"] as! String
            assert(header.contains("File 2: part [2]_#1.txt") && header.contains("in order") && !header.contains(root.path))
            assert(parts[1]["text"] as? String == "File 1 · page 1" && parts[3]["text"] as? String == "File 2 · page 1")
            let payload = try HomeworkAIRequest.openAIBody(model: "local-test", system: layout.system, parts: parts)
            let messages = payload["messages"] as! [[String: Any]]
            assert(messages.count == 2 && !(messages[0]["content"] as! String).contains("in order\n"))
            return "## File 2\n**1** answer B\n\n## File 1\n### Algebra\n\n**2(a)** answer A"
        }
        assert(markdown.contains("## 目录") && markdown.contains("(#文件-1)") && markdown.contains(##"part \[2\]\_\#1.txt"##))
        assert(markdown.range(of: "answer A")!.lowerBound < markdown.range(of: "answer B")!.lowerBound)
        assert(!markdown.contains("## File 2") && !markdown.contains("in order"))
        let selected = HomeworkDraft(file: first, base: root, modified: now, document: markdown)
        let preview = selected.excerpt(matching: "")!
        assert(!preview.contains("目录") && !preview.contains("#文件-") && preview.contains("answer A"))
        let revision = try await layout.generate(pages: [], prompt: "fix 2(a)", previous: selected.body, thread: thread,
                                                 progress: { _ in }) { parts in
            let prompt = parts.first!["text"] as! String
            assert(parts.count == 1 && prompt.contains("answer A") && prompt.contains("answer B"))
            assert(prompt.contains("first request") && prompt.contains("second request") && prompt.contains("fix 2(a)"))
            assert(!prompt.contains("other branch") && !prompt.contains("same title"))
            return "## File 1\n**2(a)** fixed A\n\n## File 2\n**1** answer B"
        }
        assert(revision.contains("fixed A") && revision.contains("answer B") && !revision.contains("answer A"))
        assert(revision.components(separatedBy: "## 目录").count == 2)
        do {
            var missing = layout
            try missing.append("## File 1\nx", for: [1, 2])
            fatalError("Missing file incorrectly accepted")
        } catch is AssistantError {}
        let long = (1...10).map { PageImages.Page(file: 1, number: $0, item: .text("page \($0)")) }
        let single = AnswerDocument(source: AnswerSource(task, files: [first]), language: "English")
        var calls = 0
        let continuous = try await single.generate(pages: long, prompt: "", progress: { _ in }) { parts in
            calls += 1
            if calls == 1 { return "### Test\n\n**7** done\n\n**8** last answer" }
            assert((parts[0]["text"] as! String).contains("**8** last answer"))
            assert(parts[1]["text"] as? String == "File 1 · page 8")
            return "### Test\n\n**8** last answer\n\n**9** next answer"
        }
        assert(continuous.components(separatedBy: "**8**").count == 2 && continuous.contains("**9**"))
        assert(continuous.components(separatedBy: "### Test").count == 2 && !continuous.contains("---") && !continuous.contains("## Contents"))
        var deferred = layout
        try deferred.append("## 文件 1：题目\n**1.** complete\n## File 2\n[[CONTINUE]]", for: [1, 2], continuedFile: 2)
        try deferred.append("**2.** now complete", for: [2])
        let joined = try deferred.markdown()
        assert(joined.contains("now complete") && !joined.contains("CONTINUE"))
        let longText = root.appendingPathComponent("long.txt")
        try String(repeating: "a", count: DocumentText.maxCharacters + 1).write(to: longText, atomically: true, encoding: .utf8)
        do {
            _ = try PageImages.prepare([longText])
            fatalError("Silently omitted a text question")
        } catch is AssistantError {}
        let noFiles = AnswerDocument(source: AnswerSource(task, files: []), language: "English")
        let standalone = try await noFiles.generate(pages: [], prompt: "", progress: { _ in }) { parts in
            assert(parts.count == 1)
            return "**1.** Text only"
        }
        assert(standalone.contains("Text only") && !standalone.contains("## Contents"))
        do {
            _ = try PageImages.prepare(Array(repeating: first, count: PageImages.maxPages + 1))
            fatalError("Silently omitted files")
        } catch is AssistantError {}
        print("Passed: native submission, answer-specific revisions, one-hour expiry, prompt isolation, linked contents and continuation.")
    }

    static func checkDraftHistory(in root: URL) throws {
        let manager = FileManager.default
        let base = root.appendingPathComponent("AI Homework")
        assert(DraftArchive.scan(root: root).entries.isEmpty)
        let now = Beijing.parse("2026-03-09T00:30:00+08:00")!
        func save(_ path: String, _ text: String, _ age: Double) throws {
            let url = base.appendingPathComponent(path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            try manager.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        try save("Math/Quiz/2026-03-09-xyzz12.md", "# Quiz\n\nAI 生成草稿，请核对后再提交。\n\n## 第二题\n**式子**\n" +
                 String(repeating: "推导内容 ", count: 100) + "极值点", 0)
        try save("Math/Quiz/old.md", "# Quiz\n\nAI-generated draft • Review before submitting\n\n- First attempt", 3600)
        try save("Science/Quiz/quiz.mdown", "# Quiz\n\nExperiment", 7200)
        try save("Math/Geometry/2011-01-01-random.MD", "Legacy document", 8000)
        try save("Math/Quiz/notes.txt", "Excluded", 9000)
        try save("Math/Quiz/.hidden.md", "Excluded", 9000)
        let invalid = base.appendingPathComponent("Math/Old/invalid.md")
        try save("Math/Old/invalid.md", "", 9100)
        try Data([0xff,0x80,0xaa]).write(to: invalid)
        try manager.setAttributes([.modificationDate: now.addingTimeInterval(-9100)], ofItemAtPath: invalid.path)
        try manager.createSymbolicLink(at: base.appendingPathComponent("link.md"),
                                       withDestinationURL: root.appendingPathComponent("数学.MD"))
        let archive = DraftArchive.scan(root: root)
        assert(!archive.incomplete && archive.entries.count == 5 && archive.subjects == ["Math", "Science"])
        let latest = archive.entries[0]
        assert(latest.day == "2026-03-09" && latest.time == "00:30" && archive.entries[1].day == "2026-03-08")
        assert(latest.title == "Quiz" && latest.total == 2 && latest.version == 2 && archive.entries[1].version == 1)
        assert(archive.entries[2].total == 1 && archive.entries[3].title == "Geometry")
        assert(!latest.readerTitle.contains("xyzz12") && latest.exportName.hasSuffix("v2.md"))
        assert(archive.entries.contains { $0.unreadable })
        assert(archive.search("  ").first?.preview.hasPrefix("第二题 式子") == true)
        assert(archive.search("极值点").first?.preview.contains("极值点") == true)
        assert(archive.search("review before").isEmpty && archive.search("AI 生成").isEmpty)
        assert(archive.search("quiz").count == 3 && archive.search("  MATH ").count == 4)
        assert(archive.search("2026-03-09").count == 1 && archive.search("quiz", subject: "Science").count == 1)
        let task = Assignment(id: "Q", course: "Math", subject: "数学", title: "测验", brief: "",
                              kind: "assignment", status: "", submissionBucket: "", originalTitle: "Quiz",
                              original: "", taskType: "", submission: nil, grade: nil, assignedDay: nil,
                              due: nil, actions: [], attachments: [], pending: true, translated: false, detailPending: false)
        let matches = archive.count(for: task)
        assert(matches == 2 && archive.search("", assignment: task).count == matches)
        let focused = DraftHistoryFilters.forAssignment(count: matches)
        assert(focused.onlyCurrent && focused.subject.isEmpty && focused.text.isEmpty)
        assert(!DraftHistoryFilters.forAssignment(count: 0).onlyCurrent)
        assert(!focused.valid(in: archive, currentCount: 0).onlyCurrent)
        var stale = DraftHistoryFilters(text: "first", subject: "Missing", onlyCurrent: false)
        assert(stale.valid(in: archive, currentCount: matches) == DraftHistoryFilters(text: "first"))
        stale.subject = "Science"
        stale.onlyCurrent = true
        assert(stale.valid(in: archive, currentCount: matches).subject.isEmpty)
        assert(archive.search("first", assignment: task).first?.preview == "First attempt")
        assert(archive.search("experiment", assignment: task).isEmpty)
        try manager.removeItem(at: latest.url)
        let refreshed = DraftArchive.scan(root: root)
        assert(refreshed.entries.count == 4 && refreshed.entries[0].total == 1)
        print("Passed: local answer history, filters, Markdown excerpts, versions, legacy files and refresh.")
    }

    static func checkSemesterTimeline() {
        let now = Beijing.parse("2026-12-29T00:00:00+08:00")!
        func sample(_ id: String, _ seconds: TimeInterval? = nil, course: String = "math",
                    assigned: String? = nil, pending: Bool = true, kind: String = "assignment",
                    grade: String? = nil, status: String? = nil) -> Assignment {
            let due = seconds.map { ISO8601DateFormatter().string(from: now.addingTimeInterval($0)) }
            return Assignment(id: id, course: course, subject: course, title: id, brief: id, kind: kind,
                              status: status ?? (pending ? "未提交" : "已提交"), submissionBucket: pending ? "unsubmitted" : "submitted",
                              originalTitle: id, original: "", taskType: "", submission: nil, grade: grade,
                              assignedDay: assigned, due: due, actions: [], attachments: [],
                              pending: pending, translated: false, detailPending: false)
        }
        let limit = 72.0 * 3600
        let tasks = [
            sample("overdue", -1), sample("today", 0, assigned: "2026-09-01"),
            sample("limit", limit, course: "science"), sample("later", limit + 1),
            sample("submitted", 10, pending: false), sample("graded", 10, grade: "0 / 100"),
            sample("done", 30).resolvingCompletion(true),
            sample("record", 10, assigned: "2026-09-02", kind: "record"),
            sample("fallback", assigned: "2026-12-29"), sample("unknown", assigned: "0001-01-01")
        ]
        let index = SemesterIndex(tasks.reversed() + [tasks[0]])
        var view = SemesterSelection()
        func timeline(_ date: Date = now) -> SemesterTimeline {
            SemesterTimeline(index: index, startDay: "2026-09-01", endDay: "2026-12-31", selection: view, now: date)
        }
        let term = timeline()
        assert(term.total == tasks.count && term.shown == term.total && term.undated == 1)
        assert(term.pending == 6 && term.urgent == 3 && timeline(now.addingTimeInterval(1)).urgent == 4)
        assert(term.days.first?.id == "2026-09-02" && term.days.last?.id == "undated")
        assert(term.days.last?.entries.first?.id == "unknown")
        assert(term.days.first { $0.id == "2026-12-29" }?.entries.last?.id == "fallback")
        assert(term.initialDay(now: now, selection: view) == "2026-12-29")
        assert(Beijing.day(term.end) == "2027-01-01" && term.cells.reduce(0) { $0 + $1.count } == 9)
        assert(term.cells.reduce(0) { $0 + $1.urgent } == term.urgent)
        // Tuesday 1 September through Friday 1 January, padded with no
        // interactive dates outside the semester. Count each calendar day once.
        assert(term.cells.count == 123 && term.weeks == 18 && term.leadingDays == 1)
        assert(term.cell(week: 0, weekday: 0) == nil && term.cell(week: 0, weekday: 1)?.date == term.start)
        assert(term.cell(week: 0, weekday: 1)?.level == 0 && term.cell(week: 0, weekday: 2)?.level == 1)
        assert(term.cell(week: 17, weekday: 4)?.date == term.end && term.cell(week: 17, weekday: 5) == nil)
        let allDates = (0..<term.weeks).flatMap { week in
            (0..<7).compactMap { term.cell(week: week, weekday: $0)?.date }
        }
        assert(allDates == term.cells.map(\.date) && Set(allDates).count == term.cells.count)
        let today = term.cell(week: 17, weekday: 1)!
        assert(today.date == now && today.level == 4 && today.count == 5 && today.pending == 2 && today.urgent == 1)
        // Includes a zero grade, a local completion and an undated pending item with an assigned day.
        assert(today.bands.map(\.marker) == [.today, .pending, .submitted, .completed, .graded])
        assert(term.cell(week: 0, weekday: 1)!.bands.isEmpty)
        assert(term.cell(week: 0, weekday: 2)!.bands.map(\.marker) == [.other])
        assert(term.cell(week: 17, weekday: 0)!.bands.map(\.marker) == [.overdue])
        assert(term.cell(week: 17, weekday: 4)!.bands.map(\.marker) == [.soon, .pending])
        let advanced = timeline(now.addingTimeInterval(1))
        assert(advanced.cell(week: 17, weekday: 1)!.bands.first?.marker == .overdue)
        assert(advanced.cell(week: 17, weekday: 4)!.bands == [.init(marker: .soon, count: 2)])
        assert(term.cells.allSatisfy { cell in
            cell.bands.reduce(0) { $0 + $1.count } == cell.count &&
            cell.bands.filter(\.marker.urgent).reduce(0) { $0 + $1.count } == cell.urgent
        })
        let archived = sample("archive", -1, pending: false, status: "已归档")
        let graded = sample("marked", -1, pending: false, status: "已批改")
        assert(TimelineTask(archived).marker(at: now) == .other)
        assert(TimelineTask(graded).marker(at: now) == .graded)
        for task in tasks + [archived, graded, tasks[0].resolvingCompletion(true), tasks[4].resolvingCompletion(false)] {
            let sidebar = AssignmentMarker(task, priority: task.deadlinePriority(at: now))
            assert(TimelineTask(task).marker(at: now) == sidebar)
        }
        assert(Set(AssignmentMarker.allCases.map(\.color)).count == AssignmentMarker.allCases.count)
        let busyDay = [sample("late", -2)] + (0..<9).map { sample("g\($0)", -2, grade: "92") }
        let mixed = SemesterTimeline(index: SemesterIndex(busyDay), startDay: nil, endDay: nil, selection: view, now: now)
        assert(mixed.cells.first?.bands == [.init(marker: .overdue, count: 1), .init(marker: .graded, count: 9)])
        // Collapsing displays one grid column without narrowing the term's agenda.
        assert(term.previewWeek(around: now.addingTimeInterval(86399)) == 17)
        assert(term.previewWeek(around: .distantPast) == 0 && term.previewWeek(around: .distantFuture) == 17)
        assert(term.previewWeek(around: Beijing.parseDay("2026-09-06")!) == 0)
        assert(term.previewWeek(around: Beijing.parseDay("2026-09-07")!) == 1)
        assert(term.shown == tasks.count && view == SemesterSelection())
        view.lastTask = "today"
        view.toggleDay(today.date)
        assert(view.lastTask == nil && view.scale == .semester && view.focus == today.date)
        assert(timeline().shown == 5 && timeline().days.count == 1 && timeline().cells.map(\.count) == term.cells.map(\.count))
        view.toggleDay(term.start)
        assert(timeline().previewWeek(around: now) == 0)
        assert(timeline().days.isEmpty && timeline().selected?.count == 0)
        view.toggleDay(term.start)
        assert(view.focus == nil && timeline().shown == tasks.count)
        view.lastTask = "record"
        assert(timeline().initialDay(now: now, selection: view) == "2026-09-02")
        view.lastTask = nil
        view.filter = .urgent
        let urgent = timeline()
        assert(urgent.cell(week: 17, weekday: 1)!.bands.map(\.marker) == [.today])
        assert(urgent.cell(week: 17, weekday: 4)!.bands.map(\.marker) == [.soon])
        assert(urgent.days.flatMap(\.entries).map(\.id) == ["overdue", "today", "limit"])
        assert(urgent.initialDay(now: now, selection: view) == "2026-12-28")
        view.course = "science"
        assert(timeline().total == 1 && timeline().days.first?.id == "2027-01-01")
        assert(timeline().cells.flatMap(\.bands).map(\.marker) == [.soon])
        view.course = nil
        view.filter = .undated
        assert(timeline().shown == 1)
        view.show(.month)
        let december = timeline()
        assert(view.filter == .all && december.shown == 6 && december.cells.count == 31)
        assert(december.cell(week: 4, weekday: 1)?.entries.map(\.id) == today.entries.map(\.id))
        assert(december.cell(week: 4, weekday: 1)?.bands == today.bands)
        assert(december.previous && december.next)
        view.step(1, from: december.start)
        let january = timeline()
        assert(january.shown == 2 && january.previous && !january.next)
        assert(january.previewWeek(around: now) == 0 && january.cell(week: 0, weekday: 3) == nil)
        assert(january.cell(week: 0, weekday: 4)?.urgent == 1)
        view.focus = january.cells.first?.date
        view.show(.week)
        let week = timeline()
        assert(Beijing.day(week.start) == "2026-12-28" && Beijing.day(week.end) == "2027-01-03")
        assert(week.cells.count == 7 && week.total == 8 && week.urgent == 3)
        assert(week.previewWeek(around: now) == 0 && week.previewWeek(around: week.end) == 0)
        assert(week.cell(week: 0, weekday: 1)?.level == today.level)
        assert(week.cell(week: 0, weekday: 1)?.bands == today.bands)
        view.focus = week.cells[1].date
        view.filter = .pending
        let tuesday = timeline()
        assert(tuesday.days.count == 1 && tuesday.days.first?.entries.map(\.id) == ["today", "fallback"])
        assert(tuesday.total == 5 && tuesday.shown == 2 && tuesday.selected?.urgent == 1)
        assert(tuesday.selected?.bands.map(\.marker) == [.today, .pending])
        assert(tuesday.cells.reduce(0) { $0 + $1.count } == 5)
        view = SemesterSelection(scale: .month, anchor: Beijing.parseDay("2028-01-31"))
        view.step(1, from: timeline().start)
        assert(timeline().cells.count == 29 && Beijing.day(timeline().end) == "2028-02-29")
        view.anchor = Beijing.parseDay("2027-05-01")
        assert(timeline().weeks == 6 && timeline().cell(week: 5, weekday: 0)?.date == Beijing.parseDay("2027-05-31"))
        let empty = SemesterTimeline(index: SemesterIndex([]), startDay: nil, endDay: nil, selection: .init(), now: now)
        assert(empty.days.isEmpty && empty.nearestDay(to: now) == nil)
        print("Passed: semester timeline, deadline boundaries, status and date fallbacks, week/month navigation and filters.")
    }

    static func checkDeadlinesAndTimetable() {
        let now = Beijing.parse("2026-11-19T12:00:00+08:00")!
        func sample(_ id: String, _ due: Date?, _ pending: Bool = true, grade: String? = nil,
                    status: String = "未提交") -> Assignment {
            let date = due.map { ISO8601DateFormatter().string(from: $0) }
            return Assignment(id: id, course: "math", subject: "Math", title: id, brief: id,
                              kind: "assignment", status: status, submissionBucket: "unsubmitted",
                              originalTitle: id, original: "", taskType: "", submission: nil, grade: grade,
                              assignedDay: "2026-11-18", due: date, actions: [], attachments: [],
                              pending: pending, translated: false, detailPending: false)
        }
        var courseTask = sample("sample", nil)
        courseTask.courseEnglish = "Algebra"
        func layout(_ chinese: Bool, theme: DeskTheme = .classic,
                    courses: [(String, String)] = [("math", "Math")]) -> AssignmentFilterLayout {
            AssignmentFilterLayout(chinese: chinese, theme: theme, maxHeight: 510, courses: courses, tasks: [courseTask])
        }
        let initialLayout = layout(false)
        assert(initialLayout.courses.first?.title == "Math" && initialLayout.courses.first?.help == "math · Algebra")
        assert(layout(true).courses.first?.title == "math")
        assert(layout(false, theme: .paleo) != initialLayout)
        assert(layout(false, courses: [("math", "Math"), ("math2", "Math")]).courses.map(\.title) == ["math", "math2"])
        courseTask.courseEnglish = "Geometry"
        assert(layout(false) != initialLayout)
        let yesterday = sample("due-today", now.addingTimeInterval(3_600))
        let tick = now.addingTimeInterval(4)
        var clock = AssignmentSnapshot(tasks: [yesterday])
        assert(clock.nextClockChange(after: now) == now.addingTimeInterval(60))
        assert(!clock.needsClockUpdate(from: now, to: tick))
        assert(clock.needsClockUpdate(from: tick, to: now.addingTimeInterval(60)))
        assert(clock.needsClockUpdate(from: tick, to: now))
        clock.tasks = [sample("boundary", tick), sample("done", now.addingTimeInterval(1), false)]
        assert(clock.nextClockChange(after: now) == tick)
        assert(clock.nextClockChange(after: tick) > tick)
        assert(clock.needsClockUpdate(from: now, to: tick))
        assert(clock.needsClockUpdate(from: tick, to: tick.addingTimeInterval(4)))
        clock.tasks = [sample("soon", tick.addingTimeInterval(72 * 3600))]
        assert(clock.nextClockChange(after: now) == tick)
        assert(clock.needsClockUpdate(from: now, to: tick))
        clock.tasks = []
        clock.retryAt = "2026-11-19T12:01:03+08:00"
        assert(clock.nextClockChange(after: now) == tick)
        clock.retryAt = "2026-11-19T12:00:14+08:00"
        assert(clock.nextClockChange(after: now) == tick)
        assert(clock.nextClockChange(after: now.addingTimeInterval(13)) == now.addingTimeInterval(14))
        assert(clock.needsClockUpdate(from: now, to: tick))
        clock.retryAt = nil
        clock.timetable = Timetable(checkedAt: now, startDay: "2026-11-19", endDay: "2026-11-20",
            courses: [SchoolLesson(id: "short", title: "Test", startAt: tick, endAt: tick.addingTimeInterval(8),
                                   room: nil, teacher: nil, temporary: false)])
        assert(clock.needsClockUpdate(from: now, to: tick))
        assert(clock.nextClockChange(after: now) == tick)
        assert(clock.nextClockChange(after: tick) == tick.addingTimeInterval(8))
        assert(!clock.needsClockUpdate(from: tick, to: tick.addingTimeInterval(4)))
        assert(clock.needsClockUpdate(from: tick, to: tick.addingTimeInterval(8)))
        assert(DateRange.three.contains("2026-11-17", relativeTo: now))
        assert(!DateRange.seven.contains("2026-11-12", relativeTo: now))
        assert(DateRange.month.contains(nil, relativeTo: now))
        assert(!DateRange.yesterday.contains("2026-11-19", relativeTo: now))
        for source in [sample("zero", now.addingTimeInterval(-1), grade: "0 / 100"),
                       sample("future", now.addingTimeInterval(60), grade: "100 / 100"),
                       sample("level", nil, grade: "A"),
                       sample("graded", now, status: "已批改")] {
            for override in [true, false, nil] {
                let task = source.resolvingCompletion(override)
                assert(task.isGraded && task.statusLabel == "Graded")
                assert(!task.pending && task.localCompletion == nil)
                assert(!task.overdue(at: now) && !task.dueToday(at: now))
                assert(task.deadlinePriority(at: now) == nil)
                assert(HomeworkReminders.upcoming([task], at: now).isEmpty)
                assert(SidebarSort.urgency.sections(rows: [task], pins: [], now: now).first?.id == "Other assignments")
            }
        }
        assert(!sample("review", now, false, status: "批改中").isGraded)
        assert(yesterday.resolvingCompletion(true).pending == false)
        assert(yesterday.deadlinePriority(at: now) == .today)
        assert(sample("late", now.addingTimeInterval(-1)).deadlinePriority(at: now) == .overdue)
        assert(sample("soon", now.addingTimeInterval(72 * 3600)).deadlinePriority(at: now) == .soon)
        assert(sample("later", now.addingTimeInterval(72 * 3600 + 1)).deadlinePriority(at: now) == .later)
        assert(sample("done", now.addingTimeInterval(-1), false).deadlinePriority(at: now) == nil)
        var offline = yesterday
        offline.pending = false
        var local = offline
        local.localCompletion = true
        let earlier = sample("a", now.addingTimeInterval(-3600))
        let sameTime = sample("b", now.addingTimeInterval(-3600))
        let overdue = sample("c", now.addingTimeInterval(-60))
        let soon = sample("soon", now.addingTimeInterval(72 * 3600))
        let later = sample("later", now.addingTimeInterval(72 * 3600 + 1))
        let undated = sample("undated", nil)
        let schoolDone = sample("submitted", now.addingTimeInterval(-7200), false)
        var pinnedDone = sample("pinned", nil, false)
        pinnedDone.localCompletion = true
        let rows = [local, schoolDone, later, undated, soon, overdue, sameTime, earlier, pinnedDone]
        let deadlines = TaskDay.deadlineGroups([earlier, overdue, undated, local, schoolDone])
        assert(deadlines.map(\.id) == ["2026-11-19", "No due date", "Completed"])
        assert(deadlines.flatMap(\.tasks).map(\.id) == [earlier.id, overdue.id, undated.id, local.id, schoolDone.id])
        let sections = SidebarSort.urgency.sections(rows: rows + [sample("today", now)], pins: [pinnedDone], now: now)
        assert(sections.map(\.id) == ["Pinned", "Overdue", "Due Today", "Within 72 hours", "Later",
                                      "No due date", "Other assignments", "Marked complete"])
        assert(sections.flatMap(\.tasks).map(\.id) ==
               ["pinned", "a", "b", "c", "today", "soon", "later", "undated", "submitted", local.id])
        let advanced = SidebarSort.urgency.sections(rows: [soon], pins: [], now: now.addingTimeInterval(73 * 3600))
        assert(advanced.map(\.id) == ["Overdue"])
        assert(CompletionFilter(rawValue: "Done locally")?.label == "Marked complete")
        var selected = AssignmentFilters().semesterSearch
        assert(selected.activeCount == 0 && AssignmentFilters().activeCount == 0)
        selected.submissions = [.submitted, .unsubmitted]
        assert(selected.activeCount == 2)
        selected.types = [.homework, .records]
        assert(selected.activeCount == 4)
        selected.types = []
        selected.submissions = []
        assert(selected.activeCount == 0)
        var localOnly = AssignmentFilters().semesterSearch
        localOnly.completion = .local
        assert(localOnly.apply(to: [offline, local, yesterday], now: now).count == 1)
        assert(localOnly.apply(to: [offline, local, yesterday], now: now).first?.localCompletion == true)
        var completion = AssignmentFilters()
        completion.range = .all
        completion.completion = .unfinished
        assert(completion.apply(to: [offline], now: now).isEmpty)
        completion.completion = .finished
        assert(completion.apply(to: [offline], now: now).first?.submissionBucket == "unsubmitted")
        assert(HomeworkReminders.upcoming([offline], at: now).isEmpty)
        assert(HomeworkReminders.upcoming([yesterday], at: now).count == 1)
        var filters = AssignmentFilters()
        assert(filters.effectiveRange == .today && filters.apply(to: [yesterday], now: now).isEmpty)
        filters.quickFilters = [.dueToday]
        assert(filters.effectiveRange == .all && filters.apply(to: [yesterday], now: now).map(\.id) == [yesterday.id])
        let export = MarkdownChecklist.text(tasks: filters.apply(to: [yesterday], now: now), range: filters.effectiveRange, now: now)
        assert(export.contains("All Dates") && export.contains("- [ ] **Math**: due-today"))
        let chineseExport = MarkdownChecklist.text(tasks: [yesterday], range: .all, now: now, inChinese: true)
        assert(chineseExport.hasPrefix("# 作业待办\n") && chineseExport.contains("截止 2026-11-19 13:00"))
        filters.quickFilters = []
        filters.deadlineView = true
        assert(filters.usesAllAssignedDates && filters.apply(to: [yesterday], now: now).count == 1)
        filters.deadlineView = false
        assert(filters.effectiveRange == .today)

        let past = (1...50).map { sample("past-\($0)", now.addingTimeInterval(-Double($0))) }
        let future = (1...50).reversed().map { sample("future-\($0)", now.addingTimeInterval(Double($0))) }
        let excluded = [sample("completed", now.addingTimeInterval(1), false), sample("due-now", now)]
        assert(HomeworkReminders.upcoming(past + future + excluded, at: now).map(\.task.id) == (1...48).map { "future-\($0)" })

        let next = Beijing.parse("2026-11-20T08:00:00+08:00")!
        let lesson = SchoolLesson(id: "math", title: "Math", startAt: next, endAt: next.addingTimeInterval(2700),
                                  room: nil, teacher: nil, temporary: false)
        assert(lesson.compactStart(relativeTo: now) == Beijing.shortDay(next) + " 08:00")
        assert(lesson.compactStart(relativeTo: next) == "08:00")
        let before = next.addingTimeInterval(-600)
        assert(Timetable.menuSummary(covered: true, current: nil, next: lesson, now: before, chinese: true) == "下节 08:00 Math")
        assert(Timetable.menuSummary(covered: true, current: nil, next: lesson, now: now, chinese: false) == "Next: Nov 20 08:00 Math")
        assert(Timetable.menuSummary(covered: true, current: lesson, next: nil, now: next, chinese: true) == "本节 Math")
        assert(Timetable.menuSummary(covered: true, current: nil, next: nil, now: now, chinese: true) == "暂无课程")
        assert(Timetable.menuSummary(covered: false, current: nil, next: lesson, now: now, chinese: true) == "课表待更新")
        let preferences = UserDefaults.standard
        let original = preferences.object(forKey: "interfaceLanguage")
        defer { preferences.set(original, forKey: "interfaceLanguage") }
        preferences.set("zh-Hans", forKey: "interfaceLanguage")
        assert(Beijing.dayLabel(now) == "11月19日 星期四" && Beijing.dueLabel(next, relativeTo: now) == "明天 08:00")
        preferences.set("en", forKey: "interfaceLanguage")
        assert(Beijing.dayLabel(now) == "Nov 19, Thursday" && Beijing.dueLabel(next, relativeTo: now) == "Tomorrow 08:00")
    }
}
