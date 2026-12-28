import SwiftUI

struct DraftHistoryFilters: Hashable {
    var text = ""
    var subject = ""
    var onlyCurrent = false

    // Entering this scope always starts with all saved answers for the task.
    // Never carry a different subject or a stale search into it.
    static func forAssignment(count: Int) -> Self { Self(onlyCurrent: count > 0) }

    func valid(in archive: DraftArchive, currentCount: Int) -> Self {
        var result = self
        if currentCount == 0 { result.onlyCurrent = false }
        if result.onlyCurrent || !archive.subjects.contains(subject) { result.subject = "" }
        return result
    }
}

struct DraftHistoryView: View {
    @Environment(\.deskTheme) private var theme
    @ObservedObject var assistant: HomeworkAssistant
    let assignment: Assignment?
    @Binding var filters: DraftHistoryFilters
    @State private var groups: [DayGroup] = []
    @State private var displayed: Request?
    @FocusState private var searching: Bool

    private struct DayGroup: Identifiable {
        let id: String
        let answers: [DraftArchive.Match]
    }

    private struct Request: Equatable {
        let revision: UUID
        let filters: DraftHistoryFilters
        let assignment: Assignment?
    }

    var body: some View {
        let count = assignment.map { assistant.history.count(for: $0) } ?? 0
        let scope = filters.valid(in: assistant.history, currentCount: count)
        let query = Request(revision: assistant.history.revision, filters: scope,
                            assignment: scope.onlyCurrent ? assignment : nil)
        VStack(spacing: 0) {
            searchBar
            if let assignment, count > 0 {
                assignmentScope(assignment, count: count)
            }
            if assistant.history.incomplete {
                Label("Some folders could not be read.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
            }
            Divider()
            Group {
                if displayed == nil || (assistant.loadingHistory && assistant.history.entries.isEmpty) {
                    ProgressView("Reading answers…")
                } else if assistant.history.entries.isEmpty {
                    ContentUnavailableView("No answers yet", systemImage: "text.bubble",
                                           description: Text("Your saved answers will appear here."))
                } else if groups.isEmpty {
                    ContentUnavailableView {
                        Label("No matches", systemImage: "magnifyingglass")
                    } actions: {
                        if !filters.text.isEmpty {
                            Button("Clear Search") { filters.text = ""; searching = true }
                        } else if !filters.onlyCurrent {
                            Button("Show all answers") { filters = DraftHistoryFilters() }
                        }
                    }
                } else {
                    answerList
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: query) {
            let archive = assistant.history
            if filters != scope { filters = scope }
            if !scope.text.isEmpty && displayed?.filters.text != scope.text {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled else { return }
            let job = Task.detached(priority: .userInitiated) {
                let matches = archive.search(query.filters.text, subject: query.filters.subject, assignment: query.assignment)
                let days = Dictionary(grouping: matches) { $0.draft.day }
                return days.keys.sorted(by: >).map { DayGroup(id: $0, answers: days[$0] ?? []) }
            }
            let result = await withTaskCancellationHandler {
                await job.value
            } onCancel: { job.cancel() }
            guard !Task.isCancelled else { return }
            groups = result
            displayed = query
        }
    }

    private func assignmentScope(_ task: Assignment, count: Int) -> some View {
        HStack(spacing: 8) {
            Label("Current assignment", systemImage: "doc.text").foregroundStyle(.secondary)
            Text(task.title).lineLimit(1).truncationMode(.middle).help(Text(task.title))
            Spacer(minLength: 4)
            if filters.onlyCurrent {
                Button("Show all answers") { filters = DraftHistoryFilters() }
            } else {
                Button("Answers for this assignment (\(count))") { filters = .forAssignment(count: count) }
            }
        }
        .font(.callout).buttonStyle(.borderless)
        .padding(.horizontal, 20).padding(.bottom, 10)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Button { searching = true } label: {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).keyboardShortcut("f", modifiers: .command)
                .accessibilityLabel("Search titles, subjects or answers")
                TextField("Search titles, subjects or answers", text: $filters.text)
                    .textFieldStyle(.plain).focused($searching)
                if !filters.text.isEmpty {
                    Button { filters.text = ""; searching = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).accessibilityLabel("Clear Search")
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(searching ? theme.primary : .secondary.opacity(0.25)))
            if !filters.onlyCurrent {
                Picker("Subject", selection: $filters.subject) {
                    Text("All subjects").tag("")
                    ForEach(assistant.history.subjects, id: \.self) { name in Text(name).tag(name) }
                }
                .labelsHidden().pickerStyle(.menu).frame(maxWidth: 136, alignment: .trailing)
            }
            Button { assistant.reloadHistory() } label: {
                if assistant.loadingHistory { ProgressView().controlSize(.small) }
                else { Image(systemName: "arrow.clockwise") }
            }
            .buttonStyle(.borderless).frame(width: 22)
            .help("Refresh history").accessibilityLabel("Refresh history").disabled(assistant.loadingHistory)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private var answerList: some View {
        let now = Date()
        let today = Beijing.day(now)
        let yesterday = Beijing.day(Beijing.calendar.date(byAdding: .day, value: -1, to: now) ?? now)
        let keyword = displayed?.filters.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 8, pinnedViews: [.sectionHeaders]) {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.answers) { match in
                            DraftHistoryRow(match: match, keyword: keyword,
                                            turn: assistant.canRevise(match.draft) ? assistant.memory.turns[match.draft.recordID] : nil,
                                            busy: assistant.busy, revise: { assistant.edit(match.draft) },
                                            export: { assistant.export(match.draft) })
                        }
                    } header: {
                        HStack(spacing: 6) {
                            if group.id == today { Text("Today") }
                            else if group.id == yesterday { Text("Yesterday") }
                            Text(group.id).monospacedDigit()
                            Spacer()
                            if group.answers.count == 1 { Text("1 answer") }
                            else { Text("\(group.answers.count) answers").monospacedDigit() }
                        }
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.vertical, 7).background(theme.background)
                    }
                }
            }
            .padding(.horizontal, 18).padding(.bottom, 18)
        }
        .id(displayed?.filters)
    }
}

private struct DraftHistoryRow: View {
    @Environment(\.deskTheme) private var theme
    let match: DraftArchive.Match
    let keyword: String
    let turn: AnswerTurn?
    let busy: Bool
    let revise: () -> Void
    let export: () -> Void
    @State private var hovered = false
    private var draft: HomeworkDraft { match.draft }

    private func read() { MarkdownReader.shared.open(draft.url, title: draft.readerTitle) }

    private func highlighted(_ text: String) -> Text {
        guard !keyword.isEmpty, let hit = text.localizedStandardRange(of: keyword) else { return Text(verbatim: text) }
        return Text(verbatim: String(text[..<hit.lowerBound])) +
            Text(verbatim: String(text[hit])).bold().foregroundColor(theme.primary) +
            Text(verbatim: String(text[hit.upperBound...]))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button(action: read) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        if !draft.subject.isEmpty {
                            Text(draft.subject).lineLimit(1).fontWeight(.semibold)
                                .foregroundStyle(theme.primary).padding(.horizontal, 7).padding(.vertical, 3)
                                .background(theme.primary.opacity(0.10), in: Capsule())
                        }
                        if draft.total > 1 {
                            Text("Version \(draft.version) of \(draft.total)")
                                .help("Versions follow file modification time within the same subject and title.")
                        }
                        Spacer()
                        Text(draft.time).monospacedDigit().help("Last modified")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    highlighted(draft.title).font(.headline).lineLimit(2)
                    if let turn, !turn.prompt.isEmpty {
                        Label { Text(verbatim: turn.prompt).lineLimit(1) } icon: { Image(systemName: "text.bubble") }
                            .font(.callout).foregroundStyle(theme.primary)
                    }
                    if draft.unreadable {
                        Text("Preview unavailable").foregroundStyle(.secondary).font(.callout)
                    } else if !match.preview.isEmpty {
                        highlighted(match.preview).font(.callout).foregroundStyle(.secondary)
                            .lineLimit(2).lineSpacing(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Read draft")
            if let turn {
                VStack(alignment: .trailing, spacing: 4) {
                    Button("Revise answer", action: revise).disabled(busy)
                    Text("Until \(Beijing.clock(turn.expires))").font(.caption2).foregroundStyle(.secondary)
                }
                .fixedSize()
            }
            Menu {
                Button("Read draft", action: read)
                Button("Export…", action: export)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([draft.url]) }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Answer options")
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(hovered ? theme.primary.opacity(0.65) : .secondary.opacity(0.13)))
        .onHover { hovered = $0 }
    }
}
