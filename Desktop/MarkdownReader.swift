import AppKit
import SwiftUI

@MainActor
final class MarkdownReader: NSObject, NSWindowDelegate {
    static let shared = MarkdownReader()
    private var windows: [URL: ReaderWindow] = [:]

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = MarkdownFile.types
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK else { return }
            for url in panel.urls { self.open(url) }
        }
    }

    func updateDraftTitles(_ entries: [HomeworkDraft]) {
        guard !windows.isEmpty else { return }
        for draft in entries {
            windows[draft.url]?.title = draft.readerTitle
        }
    }

    func open(_ file: URL, title: String? = nil) {
        let url = file.standardizedFileURL.resolvingSymlinksInPath()
        if let window = windows[url] {
            if let title { window.title = title }
            window.tabGroup?.selectedWindow = window
            window.makeKeyAndOrderFront(nil)
            return
        }
        let parent = NSApp.orderedWindows.compactMap { $0 as? ReaderWindow }.first
        let page = MarkdownPage(url: url)
        let window = ReaderWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 690),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
        window.page = page
        window.delegate = self
        window.isReleasedWhenClosed = false
        let folder = url.deletingLastPathComponent()
        window.title = title ?? (folder.pathComponents.contains("AI Homework")
            ? "\(folder.lastPathComponent) · \(url.deletingPathExtension().lastPathComponent)" : url.lastPathComponent)
        window.representedURL = url
        window.tab.toolTip = url.path
        window.tabbingIdentifier = "sp-markdown-reader"
        window.minSize = NSSize(width: 490, height: 300)
        window.contentView = NSHostingView(rootView: ReaderContent(page: page).modifier(AppearanceSurface()))
        windows[url] = window
        if let parent {
            parent.addTabbedWindow(window, ordered: .above)
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? ReaderWindow, let url = window.page?.url {
            windows.removeValue(forKey: url)
        }
    }
}

private final class ReaderWindow: NSWindow {
    var page: MarkdownPage?

    override func newWindowForTab(_ sender: Any?) { MarkdownReader.shared.chooseFiles() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard let page, modifiers == .command || modifiers == [.command, .shift] else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "+", "=": page.zoom = min(300, page.zoom + 25)
        case "-": page.zoom = max(75, page.zoom - 25)
        case "0": page.zoom = 100
        case "f": page.searching = true
        case "r": page.reload()
        case "o": MarkdownReader.shared.chooseFiles()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}

private struct ReaderContent: View {
    @Environment(\.deskTheme) private var theme
    @ObservedObject var page: MarkdownPage
    @AppStorage("interfaceLanguage") private var language = "zh-Hans"
    @FocusState private var findFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { MarkdownReader.shared.chooseFiles() } label: {
                    Label("Open Markdown…", systemImage: "folder")
                }
                Picker("View", selection: $page.sourceMode) {
                    Text("Read").tag(false)
                    Text("Source").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                HStack(spacing: 5) {
                    Button { page.zoom = max(75, page.zoom - 25) } label: {
                        Image(systemName: "minus.magnifyingglass")
                    }.disabled(page.zoom <= 75).help("Zoom out (⌘−)")
                    Button("\(page.zoom)%") { page.zoom = 100 }
                        .monospacedDigit().help("Actual size (⌘0)")
                    Button { page.zoom = min(300, page.zoom + 25) } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }.disabled(page.zoom >= 300).help("Zoom in (⌘+)")
                }
                Button { page.searching.toggle() } label: {
                    Image(systemName: "magnifyingglass")
                }.help("Find in document (⌘F)")
            }.padding(10)
            if page.searching {
                Divider()
                HStack {
                    TextField("Find in document", text: $page.search)
                        .focused($findFocused).onSubmit { page.find() }
                        .onChange(of: page.search) { _, _ in page.find() }
                    if page.noMatch { Text("No matches").font(.caption) }
                    Button { page.find(backwards: true) } label: { Image(systemName: "chevron.up") }
                    Button { page.find() } label: { Image(systemName: "chevron.down") }
                    Button("Done") { page.searching = false }
                }.padding(8).onAppear { findFocused = true }
            }
            Divider()
            if let failure = page.failure {
                ContentUnavailableView {
                    Label("Could not read document", systemImage: "doc")
                } description: { Text(failure).textSelection(.enabled) } actions: {
                    Button("Reload") { page.reload() }
                }
            } else {
                MarkdownView(page: page)
            }
        }
        .background(theme.surface)
        .environment(\.locale, Locale(identifier: language))
    }
}
