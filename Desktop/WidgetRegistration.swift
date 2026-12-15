import Foundation
import WidgetKit

/// Reloading a timeline alone cannot bring back a missing PlugInKit registration.
/// Check this app's extension only. Never reset the widget gallery or change user elections.
actor WidgetRegistration {
    static let shared = WidgetRegistration()
    private let identifier = "local.spassignments.desktop.timetable"

    func ensureRegistered() -> Bool {
        guard let plugin = Bundle.main.builtInPlugInsURL?.appendingPathComponent("TimetableWidget.appex"),
              Bundle(url: plugin)?.bundleIdentifier == identifier else { return false }
        let query = ["-m", "-A", "-D", "-v", "-i", identifier]
        guard let current = run(query) else { return false }
        if Self.contains(plugin.path, in: current) { return true }
        guard run(["-a", plugin.path]) != nil, let result = run(query),
              Self.contains(plugin.path, in: result) else { return false }
        WidgetCenter.shared.reloadAllTimelines()
        return true
    }

    static func contains(_ path: String, in listing: String) -> Bool {
        listing.split(separator: "\n").contains { line in
            line.split(separator: "\t").last.map(String.init) == path
        }
    }

    private func run(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
