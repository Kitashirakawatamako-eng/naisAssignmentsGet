import SwiftUI
import Charts

struct GradeTrend: View {
    @Environment(\.deskTheme) private var theme
    struct Point: Identifiable {
        let day: Date
        let group: String
        let value: Double
        var id: Date { day } // One point per day within the selected series.
    }

    let observations: [CategoryObservation]
    let records: [SchoolGrade]
    let preferences: GradePreferences
    @State private var choosePublished: Bool?
    @State private var category = ""
    @State private var selection: Date?

    static func taskSeries(_ rows: [SchoolGrade], preferences: GradePreferences) -> [Point] {
        var groups: [String: [String: GradePoints]] = [:]
        for row in rows where !row.exempt && !preferences.omitted.contains(row.id) {
            guard let day = row.day, let points = row.points else { continue }
            let group = preferences.groups[row.id] ?? row.group
            groups[group, default: [:]][day, default: .empty].add(points)
        }
        return groups.flatMap { group, days in
            days.compactMap { day, points in
                guard let date = Beijing.parseDay(day), let value = points.percent else { return nil }
                return Point(day: date, group: group, value: value)
            } as [Point]
        }
    }

    var body: some View {
        let observed = observations.compactMap { item -> Point? in
            guard let date = Beijing.parseDay(item.day) else { return nil }
            return Point(day: date, group: item.category.joined(separator: " › "), value: item.score)
        }
        let tasks = Self.taskSeries(records, preferences: preferences)
        let published = choosePublished ?? (tasks.isEmpty || Set(observed.map(\.day)).count > 1)
        let points = published ? observed : tasks
        let counts = Dictionary(grouping: points, by: \.group)
        let groups = counts.keys.sorted { a, b in
            let left = counts[a]!.count, right = counts[b]!.count
            return left == right ? a < b : left > right
        }
        let group = counts[category] != nil ? category : groups.first ?? ""
        let series = (counts[group] ?? []).sorted { $0.day < $1.day }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Category score history", systemImage: "chart.xyaxis.line").font(.headline)
                Spacer()
                Picker("History source", selection: Binding(get: { published }, set: { choosePublished = $0; selection = nil })) {
                    Text("Task scores").tag(false)
                    Text("School category average").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            if !groups.isEmpty {
                Picker("Category", selection: Binding(get: { group }, set: { category = $0; selection = nil })) {
                    ForEach(groups, id: \.self) { Text($0).tag($0) }
                }.fixedSize()
            }
            if let last = series.last {
                let point = selection.flatMap { date in series.min { abs($0.day.timeIntervalSince(date)) < abs($1.day.timeIntervalSince(date)) } } ?? last
                Text(verbatim: "\(Beijing.day(point.day))   \(point.value.formatted(.number.precision(.fractionLength(0...2))))%")
                    .font(.callout.monospacedDigit())
                let tickCount = min(5, series.count)
                let dates = (0..<tickCount).map { n in series[n * (series.count - 1) / max(1, tickCount - 1)].day }
                Chart(series) { sample in
                    LineMark(x: .value("Date", sample.day), y: .value("Score", sample.value))
                        .foregroundStyle(theme.primary).symbol(.circle)
                    if selection != nil && sample.day == point.day {
                        RuleMark(x: .value("Date", sample.day)).foregroundStyle(.secondary.opacity(0.5))
                    }
                }
                .chartXSelection(value: $selection)
                .chartXAxis { AxisMarks(values: dates) { AxisGridLine(); AxisValueLabel(format: .dateTime.month().day()) } }
                .chartXScale(range: .plotDimension(padding: 20))
                .environment(\.timeZone, Beijing.calendar.timeZone)
                .chartYScale(domain: min(0, series.map(\.value).min() ?? 0)...max(100, series.map(\.value).max() ?? 100))
                .frame(height: 155)
            } else {
                Text(published ? "Sync semester grades to record category averages." : "No dated numeric scores for this course.")
                    .foregroundStyle(.secondary)
            }
            Text(published ? "Each point is the last observed category average for that Beijing day."
                 : "By assignment date. Same-day items use total earned divided by total possible. Exempt and excluded items are omitted.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
