import SwiftUI
import WidgetKit

struct DesktopWidgetSettings: View {
    @Environment(\.deskTheme) private var theme
    @ObservedObject var store: AssignmentStore
    @AppStorage("showTimetableInMenuBar") private var showTimetableInMenuBar = false
    @State private var showingPreview = false
    @State private var checking = false
    @State private var status: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Show timetable in menu bar", isOn: $showTimetableInMenuBar)
            Label("Desktop Widgets", systemImage: "rectangle.3.group").font(.headline)
            Text("Right-click your desktop → Edit Widgets → Assignment Overview. Choose Pinned Assignments, Timetable, or Next Class.")
                .font(.callout).foregroundStyle(.secondary)
            WidgetContentPicker(slot: .first, store: store)
            WidgetContentPicker(slot: .second, store: store)
            Text("Add either widget by name from Edit Widgets. Each follows its own selection here.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(showingPreview ? "Hide Preview" : "Preview Widgets") { showingPreview.toggle() }
                Button("Check and refresh widgets") { Task { await checkWidgets(refresh: true) } }
                    .disabled(checking || store.loading)
                if checking { ProgressView().controlSize(.small) }
            }
            if let status {
                Text(status).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if showingPreview {
                VStack(alignment: .leading, spacing: 10) {
                    preview("Pinned Assignments", icon: "pin.fill") {
                        if let task = store.pinnedTasks.first {
                            Text(task.title).font(.headline).lineLimit(2)
                            Text(task.subject).font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Pin an assignment in the app to see it here.").font(.callout)
                        }
                    }
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        HStack(alignment: .top, spacing: 10) {
                            preview("Timetable", icon: "calendar") {
                                if let lesson = store.snapshot.timetable?.current(at: context.date) {
                                    Text(lesson.title).font(.headline).lineLimit(2)
                                    Text(lesson.timeRange).font(.caption).monospacedDigit()
                                } else {
                                    Text("No Class Now").font(.callout)
                                }
                            }
                            preview("Next Class", icon: "clock") {
                                if let lesson = store.snapshot.timetable?.next(after: context.date) {
                                    Text(lesson.title).font(.headline).lineLimit(2)
                                    Text(lesson.compactStart(relativeTo: context.date)).font(.caption).monospacedDigit()
                                } else {
                                    Text("No Upcoming Class").font(.callout)
                                }
                            }
                        }
                    }
                    Text("Previews use your current data and theme. Desktop layout varies with widget size and macOS color settings.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }.task { await checkWidgets(refresh: false) }
    }

    @MainActor private func checkWidgets(refresh: Bool) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        if refresh {
            guard await WidgetRegistration.shared.ensureRegistered() else {
                status = "Could not verify the widget extension. Reopen the app from Applications and try again."
                return
            }
            store.publishWidgets(force: true)
        }
        do {
            let items: [WidgetInfo] = try await withCheckedThrowingContinuation { continuation in
                WidgetCenter.shared.getCurrentConfigurations { continuation.resume(with: $0) }
            }
            if items.isEmpty {
                status = "No widgets are placed. Right-click the desktop, choose Edit Widgets and search for Assignment Overview."
            } else if refresh {
                status = "Refresh requested for \(items.count) widgets. macOS schedules the update."
            } else {
                status = "macOS reports \(items.count) widgets in use."
            }
        } catch {
            status = "macOS could not report the current widgets. Try checking again."
        }
    }

    private func preview<Content: View>(_ title: LocalizedStringKey, icon: String,
                                       @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.caption.weight(.semibold)).foregroundStyle(theme.primary)
            content()
        }
        .frame(maxWidth: .infinity, minHeight: 70, alignment: .topLeading)
        .padding(12)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(theme.primary.opacity(0.18)))
    }
}

enum EditableWidgetSlot: Int, Identifiable {
    case first = 1, second = 2
    var id: Int { rawValue }
}

struct WidgetContentPicker: View {
    @Environment(\.deskTheme) private var theme
    let slot: EditableWidgetSlot
    @ObservedObject var store: AssignmentStore
    @AppStorage("widgetContent") private var first = "deadlines"
    @AppStorage("secondWidgetContent") private var second = "gpa"

    @AppStorage private var color: String
    @AppStorage private var pinScope: String
    @AppStorage private var selectedTask: String

    init(slot: EditableWidgetSlot, store: AssignmentStore) {
        self.slot = slot
        self.store = store
        let suffix = String(slot.rawValue)
        _color = AppStorage(wrappedValue: "theme", "widgetColor" + suffix)
        _pinScope = AppStorage(wrappedValue: "all", "widgetPinScope" + suffix)
        _selectedTask = AppStorage(wrappedValue: "", "widgetTask" + suffix)
    }

    var body: some View {
        let selection = slot == .first ? $first : $second
        let title: LocalizedStringKey = slot == .first ? "My Overview" : "My Second Overview"
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Show", selection: selection) {
                    Text("Homework Deadlines").tag("deadlines")
                    Text("Semester GPA").tag("gpa")
                    Text("Timetable").tag("timetable")
                    Text("Next Class").tag("nextClass")
                    Text("Pinned Assignments").tag("pins")
                }
                HStack {
                    Picker("Widget color", selection: $color) {
                        ForEach(WidgetColor.allCases, id: \.rawValue) { shade in Text(shade.title).tag(shade.rawValue) }
                    }
                    let sample = (WidgetColor(rawValue: color) ?? .theme).palette(theme: theme)
                    Capsule().fill(sample.surface).overlay(Capsule().stroke(sample.accent)).frame(width: 28, height: 14)
                        .accessibilityHidden(true)
                }
                if selection.wrappedValue == "pins" {
                    Picker("Show pins", selection: $pinScope) {
                        Text("All visible pins").tag("all")
                        Text("Global pins only").tag("global")
                        Text("Current filter pins only").tag("filtered")
                        Text("One assignment").tag("single")
                    }
                    if pinScope == "single" {
                        Picker("Assignment", selection: $selectedTask) {
                            Text("Choose an assignment").tag("")
                            ForEach(store.snapshot.tasks) { task in Text(verbatim: task.subject + " · " + task.title).tag(task.id) }
                        }
                    }
                }
            }.padding(4)
        } label: { Text(title).font(.headline) }
        .onChange(of: [selection.wrappedValue, color, pinScope, selectedTask]) { _, _ in store.publishWidgets() }
    }
}
