import AppKit
import Darwin
import SwiftUI

@MainActor
private final class AppLifecycle: NSObject, NSApplicationDelegate {
    weak var store: AssignmentStore?
    let timetablePanel = TimetablePanelController()

    func applicationDidFinishLaunching(_ notification: Notification) {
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
    @AppStorage("appearanceTheme") private var theme = "otter"
    @AppStorage("showTimetableInMenuBar") private var showTimetableInMenuBar = false
    @State private var widgetEditor: EditableWidgetSlot?
    @StateObject private var store: AssignmentStore
    @StateObject private var assistant: HomeworkAssistant
    @Environment(\.openWindow) private var openWindow

    init() {
        signal(SIGPIPE, SIG_IGN)
        let preferences = UserDefaults.standard
        preferences.register(defaults: ["interfaceLanguage": "zh-Hans"])
        if !preferences.bool(forKey: "creatureThemesIntroduced") {
            if preferences.object(forKey: "appearanceTheme") == nil {
                preferences.set("otter", forKey: "appearanceTheme")
            }
            if preferences.object(forKey: "appearanceIcon") == nil {
                preferences.set("bookOtter", forKey: "appearanceIcon")
            }
            preferences.set(true, forKey: "creatureThemesIntroduced")
        }
        Accounts.prepare()
        let instance = AssignmentStore(root: Accounts.activeRoot, resources: Bundle.main.resourceURL)
        _store = StateObject(wrappedValue: instance)
        _assistant = StateObject(wrappedValue: instance.assistant)
    }

    var body: some Scene {
        Window("Assignment Overview", id: "assignments") {
            Group {
                switch store.page {
                case .assignments: AssignmentWindow(store: store)
                case .timetable: TimetableWindow(store: store)
                case .grades: GPAWindow(store: store)
                }
            }
            .modifier(AppearanceSurface())
            .sheet(item: $widgetEditor) { slot in
                VStack(alignment: .leading, spacing: 16) {
                    WidgetContentPicker(slot: slot, store: store)
                    Button("Done") { widgetEditor = nil }.keyboardShortcut(.defaultAction)
                }.padding(24).frame(minWidth: 320)
                    .environment(\.locale, Locale(identifier: interfaceLanguage))
            }
            .sheet(isPresented: $store.settingsOpen) {
                AssignmentSettings(store: store, assistant: assistant)
                    .environment(\.locale, Locale(identifier: interfaceLanguage))
            }
            .preferredColorScheme(theme == "classic" ? nil : .light)
            .tint(jade)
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
                    store.openWidgetAssignment(id)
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
        AppIconChoice.apply(UserDefaults.standard.string(forKey: "appearanceIcon") ?? "bookOtter")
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
