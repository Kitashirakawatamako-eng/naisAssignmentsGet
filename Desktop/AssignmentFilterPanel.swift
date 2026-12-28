import AppKit
import Combine
import SwiftUI

// Keep SwiftUI's toolbar button. Its background supplies the screen position
// without toggling state on the entire assignment window.
struct AssignmentFilterAnchor: NSViewRepresentable {
    let presenter: AssignmentFilterPresenter
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ nsView: NSView, context: Context) { presenter.anchor = nsView }
}

// Only these values affect the layout. A changed selection can reuse every control.
struct AssignmentFilterLayout: Equatable {
    struct Course: Equatable {
        let id, title, help: String
    }

    let chinese: Bool
    let theme: DeskTheme
    let maxHeight: CGFloat
    let courses: [Course]

    init(chinese: Bool, theme: DeskTheme, maxHeight: CGFloat,
         courses: [(id: String, label: String)], tasks: [Assignment]) {
        self.chinese = chinese
        self.theme = theme
        self.maxHeight = maxHeight
        var aliases = [String: String]()
        for task in tasks where aliases[task.course] == nil {
            aliases[task.course] = task.courseEnglish ?? ""
        }
        let groups = Dictionary(grouping: courses, by: \.label)
        self.courses = courses.map { id, label in
            let alias = aliases[id] ?? ""
            let help = alias.isEmpty || alias == id ? id : id + " · " + alias
            let title = chinese || groups[label]?.count != 1 ? id : label
            return Course(id: id, title: title, help: help)
        }
    }
}

@MainActor final class AssignmentFilterPresenter: NSObject, NSPopoverDelegate {
    weak var anchor: NSView?
    private var popover: NSPopover?
    private var observation: AnyCancellable?

    func toggle(store: AssignmentStore, locale: Locale, theme: DeskTheme) {
        guard let anchor, let window = anchor.window else { return }
        if popover?.isShown == true { close(); return }
        let layout = AssignmentFilterLayout(chinese: locale.identifier.hasPrefix("zh"), theme: theme,
            maxHeight: min(510, (window.screen?.visibleFrame.height ?? 800) - 64),
            courses: store.courses, tasks: store.snapshot.tasks)
        let popup = popover ?? NSPopover()
        let pane: FilterPane
        if let existing = popup.contentViewController?.view as? FilterPane,
           existing.store === store, existing.configuration == layout {
            pane = existing
        } else {
            popup.behavior = .transient
            popup.animates = false
            popup.delegate = self
            let controller = NSViewController()
            pane = FilterPane(store: store, configuration: layout)
            pane.close = { [weak popup] in popup?.performClose(nil) }
            controller.view = pane
            popup.contentViewController = controller
            popup.contentSize = pane.frame.size
            popover = popup
        }
        // @Published supplies the current filters synchronously on every open.
        observation = store.$filters.sink { [weak pane] filters in pane?.reflect(filters) }
        popup.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    func close() { popover?.performClose(nil) }

    func popoverDidClose(_ notification: Notification) { observation = nil }
}

private class FilterCanvas: NSView {
    override var isFlipped: Bool { true }
}

// Lay out the small, fixed-column form in one pass. Only the options scroll,
// so Reset and Done remain accessible for long course lists.
private final class FilterPane: FilterCanvas {
    var close: (() -> Void)?
    let store: AssignmentStore
    let configuration: AssignmentFilterLayout
    private let strings: Bundle?
    private let options = FilterCanvas()
    private let completion = NSSegmentedControl()
    private var controls: [(button: NSButton, checked: (AssignmentFilters) -> Bool,
                            change: (inout AssignmentFilters, Bool) -> Void)] = []
    private let margin: CGFloat = 18
    private var y: CGFloat = 12
    private var optionWidth: CGFloat { options.bounds.width - 2 * margin }

    init(store: AssignmentStore, configuration: AssignmentFilterLayout) {
        self.store = store
        self.configuration = configuration
        let chinese = configuration.chinese
        let maxHeight = configuration.maxHeight
        strings = chinese ? Bundle.main.url(forResource: "zh-Hans", withExtension: "lproj").flatMap(Bundle.init(url:)) : nil
        let width: CGFloat = chinese ? 390 : 460
        let header: CGFloat = 48
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: maxHeight))
        if configuration.theme != .classic { appearance = NSAppearance(named: .aqua) }
        label("Filters", in: self, y: 14, bold: true)
        let done = NSButton(title: text("Done"), target: self, action: #selector(finish))
        done.bezelStyle = .rounded
        done.bezelColor = NSColor(configuration.theme.primary)
        done.keyEquivalent = "\r"
        done.frame = NSRect(x: width - margin - 68, y: 8, width: 72, height: 32)
        addSubview(done)
        link("Reset", in: self, right: done.frame.minX - 8, y: 13, action: #selector(reset))
        let line = NSBox(frame: NSRect(x: 0, y: header - 1, width: width, height: 1))
        line.boxType = .separator
        addSubview(line)

        let scroll = NSScrollView(frame: NSRect(x: 0, y: header, width: width, height: maxHeight - header))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        options.frame.size.width = scroll.contentSize.width
        label("Completion", in: options, y: y)
        y += 23
        completion.frame = NSRect(x: margin - 3, y: y, width: optionWidth + 6, height: 28)
        completion.segmentCount = CompletionFilter.allCases.count
        completion.segmentDistribution = .fillEqually
        completion.trackingMode = .selectOne
        completion.selectedSegmentBezelColor = NSColor(configuration.theme.primary)
        completion.target = self
        completion.action = #selector(changeCompletion)
        completion.setAccessibilityLabel(text("Completion"))
        for (index, filter) in CompletionFilter.allCases.enumerated() {
            completion.setLabel(text(filter.label), forSegment: index)
        }
        options.addSubview(completion)
        y += 40
        section("Submission Status", items: Submission.allCases, key: \.submissions, columns: 2) { (self.text($0.label), nil) }
        section("Quick Filters", items: AssignmentQuickFilter.allCases, key: \.quickFilters, columns: 3) { (self.text($0.rawValue), nil) }
        section("Task Type", items: TaskType.allCases, key: \.types, columns: 3, clear: #selector(allTypes)) { (self.text($0.rawValue), nil) }
        if !configuration.courses.isEmpty {
            let courses = Dictionary(uniqueKeysWithValues: configuration.courses.map { ($0.id, $0) })
            section("Subjects", items: configuration.courses.map(\.id), key: \.courses, columns: 2, clear: #selector(allCourses)) {
                (courses[$0]?.title ?? $0, courses[$0]?.help)
            }
        }
        options.frame.size.height = y
        scroll.documentView = options
        scroll.frame.size.height = min(maxHeight - header, y)
        frame.size.height = header + scroll.frame.height
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(configuration.theme.surface).setFill()
        dirtyRect.fill()
    }

    private func text(_ key: String) -> String {
        strings?.localizedString(forKey: key, value: nil, table: nil) ?? key
    }

    private func label(_ key: String, in parent: NSView, y: CGFloat, bold: Bool = false) {
        let field = NSTextField(labelWithString: text(key))
        field.font = .systemFont(ofSize: bold ? 14 : 12, weight: .semibold)
        field.textColor = bold ? .labelColor : .secondaryLabelColor
        field.frame = NSRect(x: margin, y: y, width: parent.bounds.width - 170, height: 20)
        parent.addSubview(field)
    }

    private func link(_ key: String, in parent: NSView, right: CGFloat, y: CGFloat, action: Selector) {
        let button = NSButton(title: text(key), target: self, action: action)
        button.isBordered = false
        button.contentTintColor = NSColor(configuration.theme.primary)
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.alignment = .right
        button.frame = NSRect(x: right - 58, y: y, width: 58, height: 22)
        parent.addSubview(button)
    }

    private func section<Value: Hashable>(_ title: String, items: [Value],
        key: WritableKeyPath<AssignmentFilters, Set<Value>>, columns: Int, clear: Selector? = nil,
        display: (Value) -> (String, String?)) {
        label(title, in: options, y: y)
        if let clear { link("All", in: options, right: options.bounds.width - margin, y: y - 3, action: clear) }
        y += 22
        let width = floor((optionWidth + 10) / CGFloat(columns))
        for (i, value) in items.enumerated() {
            let (name, fullName) = display(value)
            let button = NSButton(checkboxWithTitle: name, target: self, action: #selector(toggled(_:)))
            button.tag = controls.count
            button.lineBreakMode = .byTruncatingTail
            button.toolTip = fullName ?? name
            button.setAccessibilityLabel(fullName ?? name)
            button.frame = NSRect(x: margin + CGFloat(i % columns) * width - 2, y: y, width: width - 6, height: 22)
            options.addSubview(button)
            controls.append((button, { $0[keyPath: key].contains(value) }, { filters, on in
                if on { filters[keyPath: key].insert(value) }
                else { filters[keyPath: key].remove(value) }
            }))
            if (i + 1).isMultiple(of: columns) || i == items.count - 1 { y += 27 }
        }
        y += 9
    }

    func reflect(_ filters: AssignmentFilters) {
        completion.selectedSegment = CompletionFilter.allCases.firstIndex(of: filters.completion) ?? 0
        for control in controls {
            let state: NSControl.StateValue = control.checked(filters) ? .on : .off
            if control.button.state != state { control.button.state = state }
        }
    }

    @objc private func toggled(_ sender: NSButton) {
        controls[sender.tag].change(&store.filters, sender.state == .on)
    }

    @objc private func changeCompletion() {
        let index = completion.selectedSegment
        if CompletionFilter.allCases.indices.contains(index) { store.filters.completion = CompletionFilter.allCases[index] }
    }

    @objc private func allCourses() { store.filters.courses = [] }
    @objc private func allTypes() { store.filters.types = [] }
    @objc private func reset() { store.resetFilters() }
    @objc private func finish() { close?() }
}
