import Foundation

struct WidgetAssignment: Codable, Identifiable, Equatable {
    let id, title, subject: String
    let due: Date?
    let pending: Bool

    var url: URL {
        var components = URLComponents(url: WidgetSnapshot.assignmentURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "id", value: id)]
        return components.url ?? WidgetSnapshot.assignmentURL
    }
}

struct WidgetSnapshot: Codable {
    let theme, language: String
    let timetable: Timetable?
    let pins: [WidgetAssignment]
    let pinCount: Int

    var deadlines: [WidgetAssignment]?
    var gpa: WidgetGPA?
    var preferredContent: String?
    var secondContent: String?
    var slots: [String: WidgetSlotAppearance]?


    static let gradesURL = URL(string: "spassignments://grades")!
    static let timetableURL = URL(string: "spassignments://timetable")!
    static let assignmentURL = URL(string: "spassignments://assignments")!

    static func file(in root: URL) -> URL { root.appendingPathComponent("data/widgets.json") }

    // The sandboxed extension reads only the fixed mirror. Repair either copy
    // independently, even if the app's in-memory data hasn't changed.
    static func publish(_ data: Data, account: URL, mirror: URL) throws -> Bool {
        let local = try? Data(contentsOf: account)
        let shared = try? Data(contentsOf: mirror)
        for (path, previous) in [(account, local), (mirror, shared)] where previous != data {
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: path, options: .atomic)
        }
        return shared != local
    }

    // A timetable check alone shouldn't consume the reload budget of unrelated widgets.
    func changedKinds(since old: Self) -> Set<String> {
        let themeChanged = theme != old.theme
        let languageChanged = language != old.language
        let style = themeChanged || languageChanged
        let schedule = timetable?.startDay != old.timetable?.startDay ||
            timetable?.endDay != old.timetable?.endDay || timetable?.courses != old.timetable?.courses
        let pinned = pins != old.pins || pinCount != old.pinCount
        var kinds = Set<String>()
        if style || schedule { kinds.formUnion(["TimetableWidget", "NextClassWidget"]) }
        if style || pinned { kinds.insert("PinnedAssignmentsWidget") }
        for slot in ["1", "2"] {
            let page = slot == "1" ? preferredContent : secondContent
            let previous = slot == "1" ? old.preferredContent : old.secondContent
            let contentChanged: Bool
            switch page {
            case "timetable", "nextClass": contentChanged = schedule
            case "gpa": contentChanged = gpa != old.gpa
            case "pins": contentChanged = slots?[slot] != old.slots?[slot] || (slots?[slot] == nil && pinned)
            default: contentChanged = deadlines != old.deadlines
            }
            let color = slots?[slot]?.color
            let followsTheme = (color.flatMap(WidgetColor.init(rawValue:)) ?? .theme) == .theme
            if languageChanged || (themeChanged && followsTheme) || page != previous ||
                color != old.slots?[slot]?.color || contentChanged {
                kinds.insert("OverviewSlot" + slot)
            }
        }
        return kinds
    }

    func timelineDates(from now: Date, schedule: Bool, items: [WidgetAssignment]) -> [Date] {
        let horizon = now.addingTimeInterval(24 * 60 * 60)
        var dates = Set([now])
        let boundaries = schedule ? (timetable?.courses ?? []).flatMap { [$0.startAt, $0.endAt] }
                                  : items.compactMap { $0.pending ? $0.due : nil }
        for date in boundaries where date > now && date < horizon { dates.insert(date) }
        if let midnight = Beijing.calendar.dateInterval(of: .day, for: now)?.end { dates.insert(midnight) }
        return dates.sorted()
    }

    /// Widgets read the active account folder so one account never shows another's data.
    static func activeRoot() -> URL {
        guard let home = getpwuid(getuid())?.pointee.pw_dir else { return URL(fileURLWithPath: NSHomeDirectory()) }
        let base = URL(fileURLWithPath: String(cString: home), isDirectory: true)
            .appendingPathComponent("Library/Application Support/作业速览", isDirectory: true)
        guard let data = try? Data(contentsOf: base.appendingPathComponent("accounts.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["active"] as? String, !id.isEmpty else { return base }
        return base.appendingPathComponent("Users", isDirectory: true).appendingPathComponent(id, isDirectory: true)
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    static func decode(from data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: data)
    }
}

struct WidgetGPA: Codable, Equatable {
    var schoolValue: String?
    var checkedAt: Date?
}

struct WidgetSlotAppearance: Codable, Equatable {
    let color: String
    let pins: [WidgetAssignment]
    let count: Int
}
