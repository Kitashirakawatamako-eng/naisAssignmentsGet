import SwiftUI

private let schoolURL = URL(string: "https://naisstu.schoolis.cn/Home#!/task/list/")!

struct AssignmentWindow: View {
    @Environment(\.deskTheme) private var theme
    @ObservedObject var store: AssignmentStore
    @State private var previousListFilters: AssignmentFilters?
    @State private var filterPresenter = AssignmentFilterPresenter()
    @Environment(\.locale) private var locale
    @FocusState var searchFocused: Bool
    @FocusState private var listFocused: Bool

    var body: some View {
        let rows = store.rows
        let globalPins = store.globalPinnedTasks
        let filteredIDs = globalPins.isEmpty ? [] : Set(rows.map(\.id))
        let extraPins = globalPins.filter { !filteredIDs.contains($0.id) }
        VStack(spacing: 0) {
            header
            controls
            if let issue = store.syncIssue {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle")
                    Text(issue).frame(maxWidth: .infinity, alignment: .leading)
                    if store.needsLogin {
                        Button("Sign In Again") { store.verifyLogin() }
                        Button("Login Settings") { store.settingsOpen = true }
                    }
                    else if let hint = store.syncRecoveryHint {
                        Text(hint).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .font(.callout)
                .padding(.horizontal, 22)
                .padding(.vertical, 9)
                .background(.orange.opacity(0.10))
            }
            Divider()
            AssignmentSplit {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        listShortcut(.unfinished, title: "To Do", icon: "clock", color: .orange,
                                     count: store.snapshot.tasks.filter(\.pending).count)
                        listShortcut(.local, title: "Marked complete", icon: "checkmark.circle.fill", color: .green,
                                     count: store.snapshot.tasks.filter { $0.localCompletion == true }.count)
                        Spacer(minLength: 0)
                        Picker("Sort assignments", selection: $store.sidebarSort) {
                            ForEach(SidebarSort.allCases, id: \.self) { sort in
                                Text(LocalizedStringKey(sort.rawValue)).tag(sort)
                            }
                        }
                        .labelsHidden().pickerStyle(.menu).controlSize(.small).fixedSize()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    Divider()
                    assignmentList(rows).frame(maxWidth: .infinity, maxHeight: .infinity)
                }.background(theme.surface)
            } detail: {
                Group {
                    if let task = store.selectedTask {
                        TaskDetail(task: task, store: store)
                    } else {
                        Placeholder(icon: "doc.text.magnifyingglass", title: "Assignment Details", subtitle: "Select an assignment to view its details.")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.background)
            }
            Divider()
            footer(count: rows.count + extraPins.count, pending: store.pendingCount + extraPins.filter(\.pending).count)
        }
        .frame(minWidth: 850, minHeight: 560)
        .background(theme.background)
    }

    private var header: some View {
        DeskHeader(store: store, icon: "checklist", title: Text("Assignment Overview"),
                   subtitle: Text(Beijing.dayLabel(store.now))) {
            Button("AI Assistant") { store.assistant.present(store.selectedID) }
            Button { store.sync() } label: {
                Label(store.working == "sync" ? LocalizedStringKey("Syncing…") : "Sync Now", systemImage: "arrow.clockwise")
            }
            .disabled(store.working != nil)
            .keyboardShortcut("r", modifiers: .command)
        }
    }

    private var controls: some View {
        let pending = store.pendingCount
        return HStack(spacing: 9) {
            Picker("Assigned Date", selection: Binding(
                get: { store.filters.effectiveRange },
                set: { store.filters.range = $0 }
            )) {
                ForEach(DateRange.allCases) { range in Text(LocalizedStringKey(range.rawValue)).tag(range) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            .disabled(store.filters.usesAllAssignedDates)
            .help("Deadline View and deadline filters include all assigned dates.")
            Spacer(minLength: 8)
            if !store.filters.search.isEmpty, store.filters != store.filters.semesterSearch {
                Button("Search whole semester") { store.filters = store.filters.semesterSearch }.buttonStyle(.link)
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search assignments", text: $store.filters.search)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                if !store.filters.search.isEmpty {
                    Button { store.filters.search = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear Search")
                }
            }
            .padding(.horizontal, 9)
            .frame(width: 165, height: 27)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.10)) }

            Button { filterPresenter.toggle(store: store, locale: locale, theme: theme) } label: {
                Label(store.filters.activeCount == 0 ? "Filter" : "Filter \(store.filters.activeCount)",
                      systemImage: "line.3.horizontal.decrease")
            }
            .accessibilityLabel("Filter")
            .background(AssignmentFilterAnchor(presenter: filterPresenter))
            .onChange(of: theme) { _, _ in filterPresenter.close() }
            .onDisappear { filterPresenter.close() }
            Button { store.exportChecklist() } label: {
                Label("Export To-Do List", systemImage: "square.and.arrow.down")
            }
            .disabled(pending == 0)
            .help(pending == 0 ? "No to-do items in the current filter" : "Export \(pending) to-do items as Markdown")
            .keyboardShortcut("e", modifiers: [.command, .shift])
        }
        .controlSize(.regular)
        .padding(.horizontal, 22)
        .padding(.bottom, 12)
    }

    private func assignmentList(_ rows: [Assignment]) -> some View {
        Group {
            if store.loading {
                ProgressView("Loading assignments").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.needsSetup && store.snapshot.tasks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "person.crop.circle").font(.system(size: 32)).foregroundStyle(theme.primary)
                    Text("Sign in to view assignments and the timetable").font(.headline)
                    Button("Sign In to School Account") { store.settingsOpen = true }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rows.isEmpty && store.pinnedTasks.isEmpty {
                VStack(spacing: 10) {
                    Placeholder(icon: "tray", title: store.snapshot.tasks.isEmpty ? "No Assignments Yet" : "No Matching Assignments",
                                subtitle: store.snapshot.tasks.isEmpty ? "Click Sync Now to fetch your school assignments." : "Try another date or change the filters.")
                    if !store.snapshot.tasks.isEmpty {
                        Button("Search whole semester") { store.filters = store.filters.semesterSearch }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let sections = store.sidebarSections
                let scrollRequest = store.scrollRequest
                ScrollViewReader { proxy in
                    ScrollView {
                        AssignmentSections(sections: sections, now: store.now, writing: store.inProgressID,
                                           globalPins: store.globalPins, filterPins: store.filterPins,
                                           store: store, listFocused: $listFocused)
                            .equatable()
                    }
                    .focusable().focused($listFocused).focusEffectDisabled()
                    .onKeyPress(.upArrow) { moveSelection(-1, in: sections) }
                    .onKeyPress(.downArrow) { moveSelection(1, in: sections) }
                    .onChange(of: scrollRequest, initial: true) { _, _ in
                        if let id = store.selectedID { proxy.scrollTo(id) }
                    }
                    .accessibilityLabel("Assignment List")
                }
            }
        }
    }

    private func listShortcut(_ scope: CompletionFilter, title: LocalizedStringKey, icon: String,
                              color: Color, count: Int) -> some View {
        var scopeFilters = AssignmentFilters().semesterSearch
        scopeFilters.completion = scope
        let active = store.filters == scopeFilters
        return Button {
            if active {
                store.filters = previousListFilters ?? AssignmentFilters()
                previousListFilters = nil
            } else {
                if store.filters.completion != .local && store.filters.completion != .unfinished || previousListFilters == nil {
                    previousListFilters = store.filters
                }
                store.filters = scopeFilters
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).foregroundStyle(color)
                Text(title)
                Text(verbatim: String(count)).monospacedDigit().fontWeight(.bold)
            }
            .font(.callout).padding(.horizontal, 9).padding(.vertical, 4)
            .background(color.opacity(active ? 0.22 : 0.09), in: Capsule())
            .overlay { if active { Capsule().strokeBorder(color, lineWidth: 1.5) } }
        }.buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func moveSelection(_ step: Int, in sections: [TaskDay]) -> KeyPress.Result {
        let ids = sections.flatMap { $0.tasks.map(\.id) }
        guard !ids.isEmpty else { return .ignored }
        let current = ids.firstIndex { $0 == store.selectedID } ?? (step > 0 ? -1 : ids.count)
        let next = current + step
        if ids.indices.contains(next) { store.selectAndReveal(ids[next]) }
        return .handled
    }

    private func footer(count: Int, pending: Int) -> some View {
        HStack(spacing: 8) {
            if store.working == "sync" {
                ProgressView().controlSize(.small).scaleEffect(0.75)
                Text("Syncing…")
            } else {
                Circle().fill(store.automatic && store.inSchedule ? theme.primary : Color.secondary.opacity(0.5))
                    .frame(width: 6, height: 6)
                Text(store.automatic ? (store.inSchedule ? "Automatic Sync On" : "Waiting for Sync Hours") : "Automatic Sync Paused")
            }
            Text("·")
            if let date = Beijing.parse(store.snapshot.checkedAt) {
                Text("Last synced \(Beijing.dueLabel(date, relativeTo: store.now))")
            } else {
                Text("Not synced yet")
            }
            if store.snapshot.warningCount > 0 {
                Label("\(store.snapshot.warningCount) items to retry", systemImage: "exclamationmark.circle")
            }
            Spacer()
            Text("\(count) items · \(pending) to do").monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 22)
        .frame(height: 32)
    }
}

struct CompletionActions: View {
    let task: Assignment
    @ObservedObject var store: AssignmentStore
    var body: some View {
        if task.localCompletion != true {
            Button("Mark complete") { store.setCompletion(true, for: task.id) }
        }
        if !task.pending {
            Button("Mark Unfinished") { store.setCompletion(false, for: task.id) }
        }
        if task.localCompletion != nil {
            Button("Use School Status") { store.setCompletion(nil, for: task.id) }
        }
    }
}

struct PinMenu: View {
    let task: Assignment
    @ObservedObject var store: AssignmentStore

    var body: some View {
        let state = store.pinState(task.id)
        Menu {
            Toggle("Pin Globally", isOn: choice(.global, state))
            Toggle("Pin in Filtered Results", isOn: choice(.filtered, state))
            if state != nil {
                Divider()
                Button { store.unpin(task.id) } label: {
                    Label("Unpin", systemImage: "pin.slash")
                }
            }
        } label: {
            Label(state == nil ? "Pin" : "Pinned", systemImage: state == .global ? "pin.fill" : "pin")
        }
    }

    private func choice(_ scope: AssignmentStore.PinScope, _ state: AssignmentStore.PinScope?) -> Binding<Bool> {
        Binding {
            state == scope
        } set: { on in
            if on {
                store.setPin(task.id, scope: scope)
            } else if store.pinState(task.id) == scope {
                store.unpin(task.id)
            }
        }
    }
}

private extension DeadlinePriority {
    var color: Color {
        switch self {
        case .overdue: .red
        case .today: .orange
        case .soon: .blue
        case .later: .secondary
        }
    }
    var label: LocalizedStringKey {
        LocalizedStringKey(rawValue)
    }
    var symbol: String {
        switch self {
        case .overdue: "exclamationmark.circle.fill"
        case .today: "clock.fill"
        case .soon: "clock"
        case .later: "calendar"
        }
    }
}

// Reuse the layout when sync or a selection changes only the detail pane.
// Selection changes reach just the two affected rows via the selection publisher.
private struct AssignmentSections: View, Equatable {
    @Environment(\.deskTheme) private var theme
    let sections: [TaskDay]
    let now: Date
    let writing: String?
    let globalPins: Set<String>
    let filterPins: Set<String>
    let store: AssignmentStore
    @FocusState.Binding var listFocused: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.store === rhs.store && lhs.sections == rhs.sections && lhs.now == rhs.now &&
            lhs.writing == rhs.writing && lhs.globalPins == rhs.globalPins && lhs.filterPins == rhs.filterPins
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 6, pinnedViews: [.sectionHeaders]) {
            ForEach(sections) { day in
                Section {
                    ForEach(day.tasks) { task in
                        AssignmentRow(task: task, now: now, pin: store.pinState(task.id),
                                      writing: writing == task.id, store: store, listFocused: $listFocused)
                            .id(task.id)
                    }
                } header: {
                    Text(LocalizedStringKey(day.label))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 15).padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.surface)
                        .accessibilityAddTraits(.isHeader)
                }
            }
        }
        .padding(.bottom, 8)
    }
}

// Lazy rows outlive the parent view's render pass. Read selection here so
// changes also reach existing on-screen rows when section IDs stay the same.
private struct AssignmentRow: View {
    @Environment(\.deskTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    let task: Assignment
    let now: Date
    let pin: AssignmentStore.PinScope?
    let writing: Bool
    let store: AssignmentStore
    @State private var highlighted: Bool?
    @FocusState.Binding var listFocused: Bool

    var body: some View {
        let selected = highlighted ?? (store.selectedID == task.id)
        Button {
            listFocused = true
            if store.selectedID != task.id { store.selectedID = task.id }
        } label: {
            TaskListRow(task: task, now: now, selected: selected, selectionText: theme.selectionText(in: scheme),
                        pin: pin, writing: writing)
                .equatable()
                .background(selected ? theme.primary : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onReceive(store.$selectedID.map { $0 == task.id }.removeDuplicates()) { active in
            if highlighted != active { highlighted = active }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            if !task.isGraded { CompletionActions(task: task, store: store) }
            PinMenu(task: task, store: store)
        }
        .padding(.horizontal, 10)
    }
}

private struct TaskListRow: View, Equatable {
    let task: Assignment
    let now: Date
    let selected: Bool
    let selectionText: Color
    var pin: AssignmentStore.PinScope? = nil
    var writing = false

    var body: some View {
        let urgency = task.deadlinePriority(at: now)
        let finished = task.localCompletion == true
        let submitted = task.submissionBucket == "submitted" && task.kind != "record" && task.status != "已归档"
        let marker: Color = task.isGraded ? .purple : finished ? .green : urgency?.color ?? (submitted ? .teal : .secondary)
        let badge: LocalizedStringKey = finished ? "Marked complete" : urgency?.label ?? LocalizedStringKey(task.statusLabel)
        let icon = task.isGraded ? "checkmark.seal.fill" : finished ? "checkmark.circle.fill" : urgency?.symbol ?? (submitted ? "paperplane.fill" : "doc.text")
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Label(badge, systemImage: icon)
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 12, weight: .bold))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(selected ? Color.black.opacity(0.12) : marker.opacity(0.19), in: Capsule())
                    .fixedSize()
                if let pin {
                    Image(systemName: pin == .global ? "pin.fill" : "pin")
                }
                if writing && !finished { Image(systemName: "pencil.line").help("You are writing this assignment") }
                Text(task.subject).font(.callout).lineLimit(1)
                Spacer(minLength: 0)
            }
            Text(task.brief)
                .font(.system(size: 14, weight: .medium)).lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if task.title != task.brief {
                Text(task.title).font(.caption).lineLimit(1).help(task.title)
            }
            HStack(spacing: 6) {
                if task.localCompletion == false {
                    Label("Marked incomplete", systemImage: "circle.dashed")
                }
                if !task.isGraded, let due = Beijing.parse(task.due), task.kind != "record" {
                    Label(Beijing.dueLabel(due, relativeTo: now), systemImage: "calendar")
                }
                Spacer(minLength: 0)
                if let grade = task.grade {
                    Text(grade).fontWeight(.bold).foregroundStyle(selected ? selectionText : .purple)
                }
            }
            .font(.caption).monospacedDigit()
        }
        .foregroundStyle(selected ? selectionText : Color.primary)
        .padding(.vertical, 7).padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(marker.opacity(selected ? 0 : finished ? 0.15 : 0.08), in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .leading) {
            Capsule().fill(marker).frame(width: 4).padding(.vertical, 4).accessibilityHidden(true)
        }
    }
}

private struct TaskDetail: View {
    @Environment(\.deskTheme) private var theme
    let task: Assignment
    @ObservedObject var store: AssignmentStore
    @State private var showOriginal = false

    var body: some View {
        ScrollViewReader { proxy in
            detailScroll
                .onChange(of: task.id) { _, _ in
                    showOriginal = false
                    proxy.scrollTo("task-start", anchor: .top)
                }
        }
    }

    private var detailScroll: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 19) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text(task.subject).font(.subheadline.weight(.semibold)).foregroundStyle(theme.primary)
                        Spacer()
                        PinMenu(task: task, store: store)
                    }
                    if !task.isGraded {
                        HStack {
                            CompletionActions(task: task, store: store)
                            if let finished = task.localCompletion {
                                Text(finished ? "Marked complete" : "Marked incomplete").font(.caption)
                            }
                        }
                    }
                    Text(task.title).font(.system(size: 23, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if task.isGraded {
                        Label("Graded · Read only", systemImage: "lock.fill")
                            .font(.caption.weight(.semibold)).foregroundStyle(.purple)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.purple.opacity(0.12), in: Capsule())
                    } else {
                        Text(LocalizedStringKey(task.statusLabel))
                            .font(.caption.weight(.semibold)).foregroundStyle(theme.primary)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(theme.primary.opacity(0.12), in: Capsule())
                    }
                }
                HStack(alignment: .top, spacing: 18) {
                    field("Assigned", task.assignedDay.flatMap(Beijing.parseDay).map(Beijing.dayLabel))
                    if task.kind != "record" {
                        field("Due", Beijing.parse(task.due).map(Beijing.dateTime), overdue: task.overdue(at: store.now))
                    }
                    if let grade = task.grade { field("Grade", grade) }
                }
                .padding(12)
                .background(theme.surface, in: RoundedRectangle(cornerRadius: 10))
                if task.detailPending {
                    Label("School details have not been updated yet.", systemImage: "clock")
                        .font(.callout).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(task.translated ? LocalizedStringKey("Assignment Instructions (With Translation)") : "Assignment Instructions").font(.headline)
                    ForEach(Array(task.actions.enumerated()), id: \.offset) { _, action in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            if task.actions.count > 1 { Text("•").foregroundStyle(theme.primary) }
                            Text(action).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if !task.isGraded, let submission = task.submission {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("How to Submit").font(.headline)
                        Text(submission).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !task.attachments.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Attachments and Links").font(.headline)
                            Spacer()
                            Button("Open Attachment Folder") { store.openAttachmentFolder() }
                                .buttonStyle(.link)
                        }
                        ForEach(Array(task.attachments.enumerated()), id: \.offset) { _, attachment in
                            AttachmentRow(attachment: attachment, task: task, store: store)
                        }
                    }
                }
                DisclosureGroup("Original Text", isExpanded: $showOriginal) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(task.originalTitle).fontWeight(.semibold)
                        if task.indexedOnly == true {
                            Text("Semester list entry. Open the school task list for the original and attachments.")
                        } else {
                            Text(task.original.isEmpty ? "The teacher did not provide any text." : task.original)
                        }
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                }
                if !task.isGraded {
                    SubmissionSection(task: task, store: store).id(task.id)
                } else if !store.submissionFiles(task.id).isEmpty {
                    Button("Reveal Folder") { store.revealSubmissionFolder(task.id) }
                }
                Divider()
                Button { store.open(schoolURL) } label: {
                    Label("Open School Task List", systemImage: "arrow.up.right")
                }
                .buttonStyle(.link)
            }
            .font(.system(size: 13))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(22)
            .id("task-start")
        }
        .accessibilityLabel("Assignment Details")
    }

    private func field(_ name: LocalizedStringKey, _ value: String?, overdue: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Group {
                if let value, overdue { Text("\(value) · Overdue") }
                else if let value { Text(value) }
                else { Text("Not specified") }
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(overdue ? Color.red : Color.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SubmissionSection: View {
    @Environment(\.deskTheme) private var theme
    let task: Assignment
    @ObservedObject var store: AssignmentStore
    @State private var answer: String
    @State private var confirmation: SchoolSubmission?

    init(task: Assignment, store: AssignmentStore) {
        self.task = task
        self.store = store
        _answer = State(initialValue: store.submissionAnswer(for: task.id))
    }

    var body: some View {
        let working = store.isInProgress(task.id)
        let files = store.submissionFiles(task.id)
        let submission = SchoolSubmission(task: task, files: files, text: answer)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Submission").font(.headline)
                Spacer()
                Toggle("Writing this now", isOn: Binding(get: { working }, set: { store.setInProgress($0 ? task.id : nil) }))
                    .toggleStyle(.switch)
            }
            HStack {
                Label("My answer · Schoolis", systemImage: "text.alignleft").font(.callout.weight(.medium))
                Spacer()
                Text(verbatim: "\(submission.count) / \(SchoolSubmission.limit)")
                    .monospacedDigit().foregroundStyle(submission.count > SchoolSubmission.limit ? Color.red : .secondary)
            }.font(.caption)
            TextEditor(text: Binding(get: { answer }, set: {
                answer = $0
                store.stageAnswer($0, for: task.id)
            }))
            .font(.body).scrollContentBackground(.hidden)
            .frame(minHeight: 74, idealHeight: 86, maxHeight: 136).padding(6)
            .background(theme.background, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.secondary.opacity(0.22)))
            .accessibilityLabel("My answer · Schoolis").disabled(store.submitting)
            if submission.count > SchoolSubmission.limit {
                Text("Shorten your answer to 1,000 characters. Nothing was cut.")
                    .font(.caption).foregroundStyle(.red)
            } else {
                Text("Submit text, files, or both. Text stays in this app until you quit.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack(spacing: 8) {
                Toggle("Auto-collect AirDrops", isOn: $store.watchDownloads)
                    .toggleStyle(.switch).controlSize(.mini)
                    .font(.caption)
                Text(store.downloadsFolder.path)
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if let notice = store.dropNotice, store.dropNoticeTask == task.id {
                Text(LocalizedStringKey(notice)).font(.caption).foregroundStyle(theme.primary)
            }
            if files.count > 10 {
                Text("Schoolis accepts at most 10 files. Remove extra files to submit.")
                    .font(.caption).foregroundStyle(.red)
            }
            if files.isEmpty {
                Text("No files yet. Drop them here or use Add Files.").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(files, id: \.self) { url in
                    HStack(spacing: 7) {
                        Image(systemName: "doc").foregroundStyle(.secondary)
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), countStyle: .file))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        Button { store.removeSubmissionFile(url, from: task.id) } label: {
                            Image(systemName: "xmark.circle")
                        }
                        .buttonStyle(.borderless)
                        .disabled(store.submitting)
                        .help("Remove from this assignment")
                    }
                }
            }
            HStack(spacing: 10) {
                Button("Add Files…") { store.chooseSubmissionFiles(for: task.id) }
                Button("Reveal Folder") { store.revealSubmissionFolder(task.id) }.disabled(files.isEmpty)
                Spacer()
                if store.submitting {
                    ProgressView().controlSize(.small)
                }
                Button(task.submissionBucket == "submitted" ? "Resubmit (Overwrite)" : "Submit to School") { confirmation = submission }
                    .buttonStyle(.borderedProminent)
                    .disabled(!submission.valid || store.submitting)
            }
            if let notice = store.submitNotices[task.id] {
                Text(LocalizedStringKey(notice.text)).font(.caption)
                    .foregroundStyle(notice.ok ? theme.primary : .orange)
            }
            Button("Open School Submission Page") { store.open(schoolURL) }.buttonStyle(.link)
        }
        .padding(12)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            store.dropFiles(providers, for: task.id)
            return true
        }
        .alert(submission.overwrite ? "Overwrite this submission?" : "Submit this assignment?",
               isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
               presenting: confirmation) { pending in
            Button("Cancel", role: .cancel) {}
            Button(pending.overwrite ? "Overwrite" : "Submit", role: pending.overwrite ? .destructive : nil) {
                store.submitToSchool(pending)
            }
        } message: { pending in
            Text("\(pending.hasText ? pending.count : 0) characters · \(pending.files.count) files") +
                Text(verbatim: "\n") +
                (pending.overwrite
                    ? Text("This replaces the entire previous answer and all its files, including anything left out here.")
                    : Text("This sends your answer to the school immediately. You cannot undo it in the app."))
        }
    }
}

private struct AttachmentRow: View {
    @Environment(\.deskTheme) private var theme
    let attachment: Attachment
    let task: Assignment
    @ObservedObject var store: AssignmentStore

    var body: some View {
        let local = store.localURL(for: attachment, in: task)
        let link = attachment.originalURL
        HStack(spacing: 9) {
            Image(systemName: local != nil ? "doc" : "link").foregroundStyle(theme.primary)
            VStack(alignment: .leading, spacing: 3) {
                Text(attachment.name).lineLimit(2)
                if let status = attachment.downloadStatus, local == nil {
                    Text(status).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if let local { Button("Open File") { store.open(local) } }
            if local != nil || link != nil {
                Menu {
                    if let local { Button("Show in Finder") { store.revealAttachment(local) } }
                    if let link {
                        Button("Open Link") { store.open(link) }
                        Button("Copy Link") { store.copy(link) }
                    }
                } label: {
                    Text("More")
                }
                .fixedSize()
            }
        }
        .controlSize(.small)
        .padding(9)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct AssignmentSettings: View {
    @AppStorage("appearanceTheme") private var theme: DeskTheme = .otter
    @ObservedObject var store: AssignmentStore
    @ObservedObject var assistant: HomeworkAssistant
    @Environment(\.dismiss) private var dismiss
    @State private var editLogin = false
    @State private var name = ""
    @State private var password = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "gearshape.fill").foregroundStyle(theme.primary).font(.title3)
                Text("Settings").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(store.working == "configure")
            }
            .padding(.horizontal, 23).padding(.vertical, 14)
            .background(theme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(theme.accent).frame(height: 2) }
            ScrollView { settingsContent }
                .scrollContentBackground(.hidden)
                .background(theme.background)
        }
        .frame(width: 520, height: 680)
        .sheet(isPresented: $store.schoolLoginOpen) { SchoolLoginSheet(store: store) }
        .onChange(of: store.snapshot.autoLogin) { _, enabled in if enabled { editLogin = false } }
        .modifier(ThemeSurface(theme: theme))
    }

    private var settingsContent: some View {
        VStack(alignment: .leading, spacing: 17) {
            AccountSettingsView(store: store)
            Divider()
            LanguageSettings()
            Divider()
            AppearanceSettings(theme: $theme)
            Divider()
            DesktopWidgetSettings(store: store)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Collect AirDropped files", isOn: $store.watchDownloads).toggleStyle(.switch)
                Text("While an assignment is marked as being written, new files in \(store.downloadsFolder.path) are copied into that assignment's submission folder. Files stay on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Label("Attachment Folder", systemImage: "folder").font(.headline)
                Text("Downloaded files are organized by assignment. Changing folders keeps your existing copies in their original location.")
                    .font(.caption).foregroundStyle(.secondary)
                Text(store.attachmentFolder.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    .lineLimit(2).help(store.attachmentFolder.path)
                HStack {
                    Button("Choose Folder…") { store.chooseAttachmentFolder() }
                    Button("Open Folder") { store.openAttachmentFolder() }
                    Spacer()
                    Button("Use Default") { store.resetAttachmentFolder() }
                        .disabled(store.attachmentFolder == AttachmentLibrary.defaultFolder)
                }
                if let issue = store.attachmentIssue {
                    Text("Could not copy files to the selected folder. \(issue)")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Automatic Sync", isOn: $store.automatic).toggleStyle(.switch)
                Text("Weekdays 08:00–20:00 Beijing time: assignments every minute, timetable every 5 minutes, grades every 15 minutes. Outside these hours: timetable every 30 minutes and grades hourly. Opening either page checks for updates.")
                    .foregroundStyle(.secondary).font(.callout)
            }
            Divider()
            HStack {
                Label(store.snapshot.autoLogin ? "Automatic Login Enabled" : "Set Up Automatic Login",
                      systemImage: store.snapshot.autoLogin ? "checkmark.shield" : "person.crop.circle.badge.key")
                    .font(.headline)
                Spacer()
                if store.snapshot.autoLogin {
                    Button(editLogin ? "Hide" : "Update Account") { editLogin.toggle() }
                }
            }
            if editLogin || !store.snapshot.autoLogin {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("School Account", text: $name)
                    SecureField("School Password", text: $password)
                    HStack {
                        Text("Your login credentials are stored in your Mac's Keychain.").foregroundStyle(.secondary).font(.callout)
                        Spacer()
                        Button("Save and Verify") {
                            if store.configure(name: name, password: password) { password = "" }
                        }
                        .disabled(store.requesting || name.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                    }
                }
                .textFieldStyle(.roundedBorder)
            }
            if let error = store.settingsIssue {
                Label(LocalizedStringKey(error), systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            }
            if let notice = store.settingsNotice {
                Label(LocalizedStringKey(notice), systemImage: "checkmark").foregroundStyle(theme.primary)
            }
            HStack {
                Button("School Login Window") { store.verifyLogin() }
                if store.working == "configure" || store.working == "verify" {
                    ProgressView().controlSize(.small)
                    Text("Verifying…").foregroundStyle(.secondary)
                } else if store.requesting {
                    Text("Waiting for the current sync to finish.").foregroundStyle(.secondary)
                } else {
                    Text("Use this if the school requires a verification code.").foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            Divider()
            HomeworkAISettings(assistant: assistant)
        }
        .padding(23)
    }
}

private struct Placeholder: View {
    @Environment(\.deskTheme) private var theme
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 29)).foregroundStyle(theme.primary)
            Text(title).font(.headline)
            Text(subtitle).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(16)
    }
}
