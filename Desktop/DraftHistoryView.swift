import SwiftUI

struct DraftHistoryFilters: Hashable {
    var text = ""
    var subject = ""
    var onlyCurrent = false
}

struct DraftHistoryView: View {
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

    private var request: Request {
        Request(revision: assistant.history.revision, filters: filters,
                assignment: filters.onlyCurrent ? assignment : nil)
    }

    var body: some View {
        let query = request
        VStack(spacing: 0) {
            searchBar
            if filters.onlyCurrent, let assignment {
                HStack {
                    Label(assignment.title, systemImage: "doc.text").lineLimit(1)
                    Spacer()
                    Button("Show all answers") { filters = DraftHistoryFilters() }.buttonStyle(.borderless)
                }
                .font(.callout).padding(.horizontal, 20).padding(.bottom, 10)
            }
            if assistant.history.incomplete {
                Label("Some folders could not be read.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
            }
            Divider()
            if displayed == nil || (assistant.loadingHistory && assistant.history.entries.isEmpty) {
                ProgressView("Reading answers…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if assistant.history.entries.isEmpty {
                ContentUnavailableView("No answers yet", systemImage: "text.bubble",
                                       description: Text("Your saved answers will appear here."))
            } else if groups.isEmpty {
                ContentUnavailableView {
                    Label("No matches", systemImage: "magnifyingglass")
                } actions: {
                    Button("Show all answers") { filters = DraftHistoryFilters() }
                }
            } else {
                answerList
            }
        }
        .task(id: query) {
            let archive = assistant.history
            if (!filters.subject.isEmpty && !archive.subjects.contains(filters.subject)) ||
                (filters.onlyCurrent && assignment == nil) {
                filters.subject = ""
                filters.onlyCurrent = false
                return
            }
            if !filters.text.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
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
            .background(panel, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(searching ? jade : .secondary.opacity(0.25)))
            if !filters.onlyCurrent {
                Picker("Subject", selection: $filters.subject) {
                    Text("All subjects").tag("")
                    ForEach(assistant.history.subjects, id: \.self) { name in Text(name).tag(name) }
                }
                .labelsHidden().pickerStyle(.menu).frame(maxWidth: 136, alignment: .trailing)
            }
            if assignment != nil {
                Toggle("Same assignment", isOn: $filters.onlyCurrent)
                    .toggleStyle(.button)
                    .onChange(of: filters.onlyCurrent) { _, enabled in
                        if enabled { filters.subject = "" }
                    }
                    .help("Matches the subject and assignment title.")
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
                            DraftHistoryRow(match: match, keyword: keyword) { assistant.export(match.draft) }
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
                        .padding(.vertical, 7).background(backdrop)
                    }
                }
            }
            .padding(.horizontal, 18).padding(.bottom, 18)
        }
        .id(displayed?.filters)
    }
}

private struct DraftHistoryRow: View {
    let match: DraftArchive.Match
    let keyword: String
    let export: () -> Void
    @State private var hovered = false
    private var draft: HomeworkDraft { match.draft }

    private func read() { MarkdownReader.shared.open(draft.url, title: draft.readerTitle) }

    private func highlighted(_ text: String) -> Text {
        guard !keyword.isEmpty, let hit = text.localizedStandardRange(of: keyword) else { return Text(verbatim: text) }
        return Text(verbatim: String(text[..<hit.lowerBound])) +
            Text(verbatim: String(text[hit])).bold().foregroundColor(jade) +
            Text(verbatim: String(text[hit.upperBound...]))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button(action: read) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        if !draft.subject.isEmpty {
                            Text(draft.subject).lineLimit(1).fontWeight(.semibold)
                                .foregroundStyle(jade).padding(.horizontal, 7).padding(.vertical, 3)
                                .background(jade.opacity(0.10), in: Capsule())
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
        .background(panel, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(hovered ? jade.opacity(0.65) : .secondary.opacity(0.13)))
        .onHover { hovered = $0 }
    }
}
