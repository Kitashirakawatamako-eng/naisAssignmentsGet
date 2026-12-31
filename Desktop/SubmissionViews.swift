import SwiftUI

struct SubmittedWork: View {
    @Environment(\.deskTheme) private var theme
    let receipt: SubmissionReceipt
    var excluded: Set<String> = []
    var keep: ((String, Bool) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Submitted on Schoolis", systemImage: "checkmark.icloud.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(theme.primary)
                Spacer()
                if !receipt.files.isEmpty {
                    Text("\(receipt.files.count - excluded.count) of \(receipt.files.count) kept")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if keep == nil && !receipt.answer.isEmpty {
                Text(verbatim: receipt.answer).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(receipt.files) { file in
                let included = !excluded.contains(file.id)
                HStack(spacing: 8) {
                    if let keep {
                        Toggle(isOn: Binding(get: { included }, set: { keep(file.id, $0) })) {
                            Text(verbatim: file.name)
                        }
                        .toggleStyle(.checkbox).labelsHidden()
                        .accessibilityLabel(Text("Keep \(file.name)"))
                    }
                    Image(systemName: "doc").foregroundStyle(.secondary)
                    Text(verbatim: file.name).strikethrough(!included).lineLimit(2).truncationMode(.middle)
                        .help(file.name)
                    Spacer(minLength: 4)
                    Text(verbatim: ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    if keep != nil {
                        Text(included ? "Keep file" : "Remove on resubmit")
                            .font(.caption.weight(.medium)).foregroundStyle(included ? theme.primary : .red)
                    }
                }
            }
            if keep != nil && !receipt.files.isEmpty {
                Text("Uncheck to remove on resubmission. Kept files stay on Schoolis.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(theme.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Keep the network debounce independent of the editor and its draft. A
/// retained but hidden assignment must not refresh a receipt on selection.
private struct ReviewOnSelection: View {
    let store: AssignmentStore
    @ObservedObject var navigation: DeskNavigation
    let taskID: String
    let bucket: String

    var body: some View {
        Color.clear.allowsHitTesting(false)
            .task(id: navigation.current == .assignments ? taskID + "/" + bucket : "") {
                guard store.page == .assignments, !bucket.isEmpty, store.automatic, !store.needsSetup,
                      !store.needsLogin, stale else { return }
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, store.page == .assignments, store.selectedID == taskID,
                      store.automatic, !store.needsLogin, !store.needsSetup, stale else { return }
                store.reviewSubmission(taskID)
            }
    }

    private var stale: Bool {
        Date().timeIntervalSince1970 - (store.receipt(for: taskID)?.checkedAt ?? 0) > 60
    }
}

struct SubmissionSection: View {
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.deskTheme) private var theme
    let task: Assignment
    @ObservedObject var store: AssignmentStore
    @ObservedObject private var draft: SubmissionDraft
    @State private var confirmation: SchoolSubmission?
    @State private var showCopies = false

    init(task: Assignment, store: AssignmentStore) {
        self.task = task
        self.store = store
        draft = store.submissionDraft(task.id)
    }

    var body: some View {
        let receipt = store.receipt(for: task.id)
        let staged = store.submissionFiles(task.id)
        let plan = draft.plan(task: task, staged: staged, receipt: receipt)
        let reviewing = store.reviewing(task.id)
        let locked = store.submitting || reviewing || store.unconfirmedSubmissions[task.id] != nil
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Submission").font(.headline)
                if reviewing {
                    ProgressView().controlSize(.small)
                } else {
                    Button { store.reviewSubmission(task.id) } label: {
                        Label("Refresh submission", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.link).font(.caption).disabled(store.submitting)
                }
                Spacer(minLength: 2)
                Toggle("Writing this now", isOn: Binding(get: { store.isInProgress(task.id) },
                    set: { store.setInProgress($0 ? task.id : nil) }))
                    .toggleStyle(.switch).controlSize(.small)
            }
            if let receipt, receipt.submitted {
                if receipt.graded {
                    SubmittedWork(receipt: receipt)
                } else {
                    SubmittedWork(receipt: receipt, excluded: draft.excluded(receipt)) { id, value in
                        draft.keep(value, document: id, in: receipt)
                        store.clearSubmitNotice(task.id)
                    }.disabled(locked)
                }
            } else if plan.requiresReview && !reviewing && receipt?.graded != true {
                Text("Refresh to review the existing submission before resubmitting.")
                    .font(.callout).foregroundStyle(.orange)
            } else if receipt?.submitted == false && receipt?.graded == false {
                Text("No previous submission on Schoolis.").font(.caption).foregroundStyle(.secondary)
            }
            if receipt?.graded == true {
                Text("This assignment has been graded.").foregroundStyle(.secondary)
            } else {
                answerEditor(plan, receipt).disabled(store.submitting || store.unconfirmedSubmissions[task.id] != nil)
                Divider()
                localFiles(plan, staged: staged).disabled(store.submitting)
                controls(plan, receipt, locked: locked)
            }
            if let notice = store.submitNotices[task.id] {
                Text(LocalizedStringKey(notice.text)).font(.callout).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(notice.ok ? theme.primary : .orange)
            }
            Button("Open School Submission Page") { store.open(schoolURL) }.buttonStyle(.link)
        }
        .padding(12)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard !store.submitting, receipt?.graded != true else { return false }
            store.dropFiles(providers, for: task.id)
            return true
        }
        .background {
            ReviewOnSelection(store: store, navigation: store.navigation, taskID: task.id, bucket: task.submissionBucket)
        }
        .sheet(item: $confirmation) { pending in
            SubmissionReview(plan: pending, title: task.title) {
                store.submitToSchool(pending)
            }
            .environment(\.locale, locale)
            .environment(\.deskTheme, theme)
            .environment(\.colorScheme, colorScheme)
            .tint(theme.primary)
        }
    }

    @ViewBuilder private func answerEditor(_ plan: SchoolSubmission, _ receipt: SubmissionReceipt?) -> some View {
        let conflict = draft.needsChoice(receipt)
        HStack {
            Label("My answer · Schoolis", systemImage: "text.alignleft").font(.callout.weight(.medium))
            Spacer()
            if plan.resubmitting && plan.changesText {
                Button("Restore Schoolis answer") { draft.edit(plan.original, against: receipt) }.buttonStyle(.link)
            }
            Text(verbatim: "\(plan.count) / \(SchoolSubmission.limit)")
                .monospacedDigit().foregroundStyle(plan.count > SchoolSubmission.limit ? Color.red : .secondary)
        }.font(.caption)
        if conflict {
            Text("The Schoolis answer changed. Choose which text to send.")
                .font(.callout).foregroundStyle(.orange)
            Text(verbatim: plan.original).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Button("Use my draft") { draft.edit(plan.answer, against: receipt) }
        }
        TextEditor(text: Binding(get: { draft.answer(receipt) }, set: {
            draft.edit($0, against: receipt)
            store.clearSubmitNotice(task.id)
        }))
        .font(.body).scrollContentBackground(.hidden)
        .frame(minHeight: 64, idealHeight: 78, maxHeight: 136).padding(6)
        .background(theme.background, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.secondary.opacity(0.22)))
        .accessibilityLabel("My answer · Schoolis").disabled(conflict)
        if plan.count > SchoolSubmission.limit {
            Text("Shorten your answer to 1,000 characters. Nothing was cut.")
                .font(.caption).foregroundStyle(.red)
        } else if !plan.resubmitting {
            Text("Submit text, files, or both. Text stays in this app until you quit.")
                .font(.caption).foregroundStyle(.secondary)
        } else if !plan.original.isEmpty && !plan.hasText {
            Text("Resubmitting will remove the previous text.").font(.caption).foregroundStyle(.red)
        }
    }

    @ViewBuilder private func localFiles(_ plan: SchoolSubmission, staged: [URL]) -> some View {
        let copies = staged.filter { !plan.files.contains($0) }
        HStack(spacing: 8) {
            Label("New files", systemImage: "doc.badge.plus").font(.callout.weight(.medium))
            Spacer()
            Button("Add Files…") { store.chooseSubmissionFiles(for: task.id) }
            Button("Reveal Folder") { store.revealSubmissionFolder(task.id) }.disabled(staged.isEmpty)
        }
        if plan.files.isEmpty && copies.isEmpty {
            Text("No files yet. Drop them here or use Add Files.").font(.caption).foregroundStyle(.secondary)
        }
        ForEach(plan.files, id: \.self) { url in localRow(url, included: true, selectable: plan.resubmitting) }
        if !copies.isEmpty {
            DisclosureGroup(isExpanded: $showCopies) {
                ForEach(copies, id: \.self) { url in localRow(url, included: false, selectable: true) }
            } label: {
                Text("Local copies excluded (\(copies.count))").font(.caption).foregroundStyle(.secondary)
            }
        }
        HStack(spacing: 8) {
            Toggle("Auto-collect AirDrops", isOn: $store.watchDownloads)
                .toggleStyle(.switch).controlSize(.mini).font(.caption)
            Text(store.downloadsFolder.path)
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        if let notice = store.dropNotice, store.dropNoticeTask == task.id {
            Text(LocalizedStringKey(notice)).font(.caption).foregroundStyle(theme.primary)
        }
    }

    private func localRow(_ url: URL, included: Bool, selectable: Bool) -> some View {
        HStack(spacing: 7) {
            if selectable {
                Toggle(isOn: Binding(get: { included }, set: {
                    draft.select(url, $0)
                    store.clearSubmitNotice(task.id)
                })) { Text(verbatim: url.lastPathComponent) }.toggleStyle(.checkbox).labelsHidden()
                .accessibilityLabel(Text("Upload \(url.lastPathComponent)"))
            }
            Image(systemName: "doc").foregroundStyle(.secondary)
            Text(verbatim: url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.lastPathComponent)
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), countStyle: .file))
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Button { store.removeSubmissionFile(url, from: task.id) } label: { Image(systemName: "xmark.circle") }
                .buttonStyle(.borderless).help("Remove local copy")
        }
    }

    @ViewBuilder private func controls(_ plan: SchoolSubmission, _ receipt: SubmissionReceipt?, locked: Bool) -> some View {
        if plan.fileCount > 10 {
            Text("Schoolis accepts at most 10 files. Remove extra files to submit.")
                .font(.caption).foregroundStyle(.red)
        } else if plan.resubmitting && !plan.hasText && plan.fileCount == 0 {
            Text("Keep at least one file or enter an answer.").font(.caption).foregroundStyle(.red)
        }
        HStack {
            if plan.resubmitting {
                Text("Keep \(plan.kept.count) · Add \(plan.files.count) · Remove \(plan.removed.count)")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if store.submitting { ProgressView().controlSize(.small) }
            Button(plan.resubmitting ? "Review resubmission" : "Submit to School") { confirmation = plan }
                .buttonStyle(.borderedProminent)
                .disabled(!plan.valid || locked || draft.needsChoice(receipt))
        }
    }
}

struct SubmissionReview: View {
    @Environment(\.deskTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let plan: SchoolSubmission
    let title: String
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(plan.resubmitting ? "Review resubmission" : "Submit this assignment?")
                .font(.title2.bold())
            Text(verbatim: title).font(.headline).lineLimit(2)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    group("Keep on Schoolis", names: plan.kept.map(\.name), symbol: "checkmark.icloud", color: theme.primary)
                    group("New files", names: plan.files.map(SchoolSubmission.uploadName), symbol: "plus.circle", color: theme.accent)
                    group("Remove on resubmit", names: plan.removed.map(\.name), symbol: "minus.circle", color: .red)
                    if plan.hasText {
                        Text(plan.resubmitting && !plan.changesText ? "Keep previous answer" : "Answer to submit")
                            .font(.headline)
                        Text(verbatim: plan.answer).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    } else if !plan.original.isEmpty {
                        Label("Resubmitting will remove the previous text.", systemImage: "minus.circle")
                            .foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 290)
            Divider()
            Text("\(plan.hasText ? plan.count : 0) characters · \(plan.fileCount) files")
                .font(.callout.weight(.medium).monospacedDigit())
            Text("This sends your answer to the school immediately. You cannot undo it in the app.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(plan.resubmitting ? "Confirm resubmission" : "Submit") {
                    dismiss()
                    confirm()
                }
                .buttonStyle(.borderedProminent)
                .tint(!plan.removed.isEmpty || !plan.original.isEmpty && plan.changesText ? .red : theme.primary)
            }
        }
        .padding(22).frame(width: 480)
        .background(theme.surface)
    }

    @ViewBuilder private func group(_ heading: LocalizedStringKey, names: [String], symbol: String, color: Color) -> some View {
        if !names.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Label(heading, systemImage: symbol).font(.headline).foregroundStyle(color)
                ForEach(names.indices, id: \.self) { i in
                    Text(verbatim: names[i]).fixedSize(horizontal: false, vertical: true).padding(.leading, 22)
                }
            }
        }
    }
}
