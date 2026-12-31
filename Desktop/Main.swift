import AppKit
import Darwin
import SwiftUI

@MainActor
private final class AppLifecycle: NSObject, NSApplicationDelegate {
    weak var store: AssignmentStore?
    let timetablePanel = TimetablePanelController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppIconChoice.restore()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
            name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func didWake(_ notification: Notification) {
        store?.refreshVisiblePage(woke: true)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        store?.refreshVisiblePage()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        timetablePanel.stop()
        store?.stop()
    }
}

@main
@MainActor
struct HomeworkApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycle.self) private var lifecycle
    @AppStorage("interfaceLanguage") private var interfaceLanguage = "zh-Hans"
    @AppStorage("appearanceTheme") private var theme: DeskTheme = .otter
    @AppStorage("showTimetableInMenuBar") private var showTimetableInMenuBar = false
    @State private var widgetEditor: EditableWidgetSlot?
    @State private var planning = SemesterSelection()
    @StateObject private var store: AssignmentStore
    @StateObject private var assistant: HomeworkAssistant
    @Environment(\.openWindow) private var openWindow

    init() {
        signal(SIGPIPE, SIG_IGN)
        let preferences = UserDefaults.standard
        preferences.register(defaults: ["interfaceLanguage": "zh-Hans"])
        AppIconChoice.prepare(preferences)
        Accounts.prepare()
        let instance = AssignmentStore(root: Accounts.activeRoot, resources: Bundle.main.resourceURL)
        _store = StateObject(wrappedValue: instance)
        _assistant = StateObject(wrappedValue: instance.assistant)
    }

    var body: some Scene {
        Window("Assignment Overview", id: "assignments") {
            WorkspacePages(store: store, planning: $planning)
            .sheet(item: $widgetEditor) { slot in
                VStack(alignment: .leading, spacing: 16) {
                    WidgetContentPicker(slot: slot, store: store)
                    Button("Done") { widgetEditor = nil }.keyboardShortcut(.defaultAction)
                }.padding(24).frame(minWidth: 320)
                    .modifier(AppearanceSurface())
                    .environment(\.locale, Locale(identifier: interfaceLanguage))
            }
            .sheet(isPresented: $store.settingsOpen) {
                AssignmentSettings(store: store, assistant: assistant)
                    .environment(\.locale, Locale(identifier: interfaceLanguage))
            }
            .modifier(AppearanceSurface())
            .onChange(of: theme) { _, _ in store.publishWidgets() }
            .onChange(of: interfaceLanguage) { _, _ in store.languageChanged() }
            .onChange(of: store.settingsOpen) { _, open in
                if !open { store.refreshVisiblePage() }
            }
            .onChange(of: store.snapshot.gradeBook?.semesterId) { old, new in
                if old != nil && old != new { planning = SemesterSelection() }
            }
            .environment(\.locale, Locale(identifier: interfaceLanguage))
            .onAppear(perform: connect)
            .onOpenURL { url in
                guard url.scheme == "spassignments" else { return }
                if url.host == "edit-widget", let number = Int(url.lastPathComponent),
                   let slot = EditableWidgetSlot(rawValue: number) {
                    if !store.settingsOpen { widgetEditor = slot }
                } else if url.host == "grades" {
                    store.page = .grades
                } else if url.host == "timetable" {
                    store.page = .timetable
                } else if url.host == "assignments" {
                    let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value
                    store.openAssignment(id)
                } else {
                    return
                }
                openWindow(id: "assignments")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        .defaultSize(width: 1120, height: 710)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { store.settingsOpen = true }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .newItem) {
                Button("Open Markdown…") { MarkdownReader.shared.chooseFiles() }.keyboardShortcut("o")
            }
            CommandMenu("Overview") {
                Button("Assignments") { store.page = .assignments }.keyboardShortcut("1")
                Button("Timetable") { store.page = .timetable }.keyboardShortcut("2")
                Button("Grades") { store.page = .grades }.keyboardShortcut("3")
                Button("Planner") { store.page = .planner }.keyboardShortcut("4")
                PageCommands(store: store, navigation: store.navigation)
                Toggle("Floating Timetable", isOn: $store.floatingTimetable)
            }
        }
        Window("AI Assistant", id: "homework-assistant") {
            HomeworkAIPanel(assistant: assistant, store: store)
                .modifier(AppearanceSurface())
                .environment(\.locale, Locale(identifier: interfaceLanguage))
        }
        .defaultSize(width: 690, height: 580)
        .windowResizability(.contentMinSize)
        MenuBarExtra(isInserted: $showTimetableInMenuBar) {
            TimetableMenu(store: store)
                .environment(\.locale, Locale(identifier: interfaceLanguage))
        } label: {
            TimetableMenuLabel(store: store)
                .environment(\.locale, Locale(identifier: interfaceLanguage))
                .onAppear(perform: connect)
        }
        .menuBarExtraStyle(.window)
    }

    private func connect() {
        lifecycle.store = store
        let open = openWindow
        lifecycle.timetablePanel.attach(store: store) { [weak store] in
            store?.page = .timetable
            open(id: "assignments")
            NSApp.activate(ignoringOtherApps: true)
        }
        assistant.reveal = { open(id: "homework-assistant"); NSApp.activate(ignoringOtherApps: true) }
        store.start()
    }
}

/// Register shortcuts once. A retained, inactive page must not handle them.
private struct PageCommands: View {
    @ObservedObject var store: AssignmentStore
    @ObservedObject var navigation: DeskNavigation

    var body: some View {
        switch navigation.current {
        case .timetable:
            Button("Refresh Timetable") { store.refreshTimetable() }
                .keyboardShortcut("r").disabled(store.working == "timetable")
        case .grades:
            Button("Sync Semester Grades") { store.syncSemesterGrades() }
                .keyboardShortcut("r").disabled(store.gradePhase != .idle)
        case .assignments, .planner:
            Button("Sync Now") { store.sync() }.keyboardShortcut("r").disabled(store.working != nil)
        }
        if navigation.current == .assignments {
            Button("Export To-Do List") { store.exportChecklist() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!store.rows.contains(where: \.pending))
        }
    }
}
