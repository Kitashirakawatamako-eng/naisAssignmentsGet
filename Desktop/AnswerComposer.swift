import SwiftUI

/// Shared by new answers and follow-up requests. Keep edits local so typing
/// does not re-render the attachment chooser or the archive.
struct AnswerPromptEditor: View {
    @Environment(\.deskTheme) private var theme
    @ObservedObject var assistant: HomeworkAssistant
    let assignmentID: String?
    let enabled: Bool
    let destination: String
    let perform: (String, Bool) -> Void
    @State private var text: String
    @State private var keep = false
    @State private var libraryOpen = false

    init(assistant: HomeworkAssistant, assignmentID: String? = nil, enabled: Bool = true,
         destination: String, perform: @escaping (String, Bool) -> Void) {
        self.assistant = assistant
        self.assignmentID = assignmentID
        self.enabled = enabled
        self.destination = destination
        self.perform = perform
        _text = State(initialValue: assignmentID.map { assistant.extraRequirements(for: $0) } ?? "")
    }

    private var revising: Bool { assignmentID == nil }
    private var empty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(revising ? "What should change?" : "Extra requirements")
                    .font(.callout.weight(.semibold))
                Spacer()
                Button { libraryOpen = true } label: {
                    Label("Saved prompts (\(assistant.memory.savedPrompts.count))", systemImage: "bookmark")
                }
                .buttonStyle(.borderless)
                .popover(isPresented: $libraryOpen, arrowEdge: .bottom) { promptLibrary }
                .disabled(assistant.busy)
            }
            TextField(revising ? "For example: show the calculation for 3(b) and keep everything else." :
                        "For example: answers only, max three lines each, explain in Chinese.",
                      text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(2...7)
                .accessibilityLabel(revising ? "What should change?" : "Extra requirements")
                .disabled(assistant.busy)
                .onChange(of: text) { _, value in
                    if let assignmentID { assistant.setExtraRequirements(value, for: assignmentID) }
                    if empty { keep = false }
                }
            Toggle("Keep this prompt for future conversations", isOn: $keep)
                .toggleStyle(.checkbox).font(.callout).disabled(empty || assistant.busy)
            HStack(spacing: 9) {
                Button(revising ? "Generate revision" : "Generate") {
                    perform(text, keep)
                    keep = false
                }
                .disabled(assistant.busy || !enabled || (revising && empty))
                .buttonStyle(.borderedProminent)
                Text(destination).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(Text(destination))
                Spacer(minLength: 0)
                if assistant.busy {
                    ProgressView().controlSize(.small)
                    if let progress = assistant.progress { Text(progress).font(.caption2).monospacedDigit() }
                    Button("Cancel") { assistant.cancel() }
                }
            }
            if let message = assistant.memoryNotice { Text(LocalizedStringKey(message)).font(.caption).foregroundStyle(.orange) }
            if let error = assistant.error { Text(LocalizedStringKey(error)).foregroundStyle(.orange).textSelection(.enabled) }
        }
    }

    private var promptLibrary: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Saved prompts").font(.headline)
            if assistant.memory.savedPrompts.isEmpty {
                Text("Select “Keep this prompt” when generating to save it on this Mac.")
                    .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            } else {
                Text("Click to append a prompt. You can edit it before sending.")
                    .font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(assistant.memory.savedPrompts, id: \.self) { saved in
                            HStack(alignment: .top, spacing: 8) {
                                Button {
                                    text = empty ? saved : text + (text.hasSuffix("\n") ? "" : "\n") + saved
                                    libraryOpen = false
                                } label: {
                                    Text(verbatim: saved).lineLimit(4).multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).help(Text(verbatim: saved))
                                Button(role: .destructive) { assistant.removePrompt(saved) } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless).help("Remove saved prompt")
                                .accessibilityLabel("Remove saved prompt")
                            }
                            .padding(9).background(theme.surface, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                .frame(maxHeight: 230)
            }
        }
        .padding(14).frame(width: 326, alignment: .leading).background(theme.background)
    }
}

struct AnswerRevisionView: View {
    @Environment(\.deskTheme) private var theme
    @ObservedObject var assistant: HomeworkAssistant
    let draft: HomeworkDraft
    let language: String
    let destination: String
    @State private var expanded = false

    private func answer(for turn: AnswerTurn) -> HomeworkDraft? {
        assistant.history.entries.first { $0.recordID == turn.id } ?? (turn.id == draft.recordID ? draft : nil)
    }

    var body: some View {
        let thread = assistant.memory.thread(for: draft.recordID)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("Revise this answer", systemImage: "arrow.triangle.branch")
                        .font(.headline).foregroundStyle(theme.primary)
                    Spacer()
                    Button("Start a new answer") { assistant.edit(nil) }.disabled(assistant.busy)
                }
                if let latest = thread.last {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(latest.source.title).font(.title3.weight(.semibold)).textSelection(.enabled)
                        HStack {
                            Text(latest.source.subject).lineLimit(1)
                            if let selected = answer(for: latest), selected.total > 1 {
                                Text("Version \(selected.version) of \(selected.total)")
                            }
                            Text(verbatim: "· \(Beijing.clock(latest.created))")
                            Spacer()
                            Label("Revise until \(Beijing.clock(latest.expires))", systemImage: "clock")
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        if !latest.prompt.isEmpty {
                            Label { Text(verbatim: latest.prompt).lineLimit(2) } icon: { Image(systemName: "text.bubble") }
                                .font(.callout).foregroundStyle(theme.primary)
                        }
                        Text(verbatim: draft.excerpt(matching: "") ?? "").lineLimit(3).textSelection(.enabled).font(.callout)
                        HStack {
                            Button("Read draft") { MarkdownReader.shared.open(draft.url, title: draft.readerTitle) }
                            Button("Export…") { assistant.export(draft) }
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([draft.url]) }
                        }.buttonStyle(.borderless)
                    }
                    .padding(13).background(theme.surface, in: RoundedRectangle(cornerRadius: 10))
                    DisclosureGroup("Conversation (\(thread.count))", isExpanded: $expanded) {
                        VStack(alignment: .leading, spacing: 9) {
                            ForEach(thread) { turn in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(Beijing.clock(turn.created)).monospacedDigit().foregroundStyle(.secondary)
                                    if turn.prompt.isEmpty { Text("Initial answer") }
                                    else { Text(verbatim: turn.prompt).textSelection(.enabled) }
                                    Spacer(minLength: 8)
                                    if let past = answer(for: turn) {
                                        Button("Read draft") { MarkdownReader.shared.open(past.url, title: past.readerTitle) }
                                            .buttonStyle(.borderless).fixedSize()
                                    }
                                }
                            }
                        }
                        .font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                    }
                    Text("Sends the assignment text, recent requests in this conversation and the selected answer. Original files are not sent again. A new version will be saved.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    AnswerPromptEditor(assistant: assistant, destination: destination) { prompt, keep in
                        assistant.revise(draft, language: language, prompt: prompt, keep: keep)
                    }
                } else {
                    Text("The one-hour revision window has ended. The answer is still in history.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
    }
}
