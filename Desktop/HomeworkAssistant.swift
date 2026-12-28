import AppKit
import SwiftUI
import Security
import UserNotifications
import CryptoKit
import UniformTypeIdentifiers

enum HomeworkAIProvider: String, CaseIterable, Identifiable {
    case gemini, openAI
    var id: String { rawValue }
    var label: String { self == .gemini ? "Google Gemini" : "OpenAI-compatible" }
    var defaultBaseURL: String {
        self == .gemini ? "https://generativelanguage.googleapis.com/v1beta" : "https://api.openai.com/v1"
    }
    var defaultModel: String { self == .gemini ? "gemini-4-hydrogen" : "gpt-4o-mini" }
    static var current: HomeworkAIProvider {
        HomeworkAIProvider(rawValue: UserDefaults.standard.string(forKey: "aiProvider") ?? "gemini") ?? .gemini
    }
}

private enum AssistantKeychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.spassignments.ai", kSecAttrAccount as String: account]
    }
    static func read(_ account: String) throws -> String? {
        var q = query(account); q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw AssistantError.message("Could not read the API key. Unlock your Mac Keychain.") }
        return String(data: data, encoding: .utf8)
    }
    static func save(_ key: String, account: String) throws {
        let data = Data(key.utf8)
        let status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(account); q[kSecValueData as String] = data
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw AssistantError.message("Could not save the API key in Keychain.") }
        } else if status != errSecSuccess { throw AssistantError.message("Could not update the API key in Keychain.") }
    }
    static func remove(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AssistantError.message("Could not remove the API key from Keychain.")
        }
    }
}

enum AssistantError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

// Pure payload construction and response parsing can be checked without an API key.
enum HomeworkAIRequest {
    static let model = "gemini-4-hydrogen"
    static func content(title: String, subject: String, instructions: String, files: [URL]) throws -> [[String: Any]] {
        var result: [[String: Any]] = [["type": "text", "text": "Subject: \(subject)\nAssignment: \(title)\nInstructions:\n\(instructions)"]]
        var total = 0
        for file in files {
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            total += size
            guard total <= 20_000_000 else { throw AssistantError.message("Choose at most 20 MB of attachments per request.") }
            let ext = file.pathExtension.lowercased()
            if ["png", "jpg", "jpeg", "webp", "gif", "heic"].contains(ext) {
                let mime = ext == "jpg" ? "jpeg" : ext
                let data = try Data(contentsOf: file)
                result.append(["type": "image", "mime_type": "image/\(mime)", "data": data.base64EncodedString()])
            } else {
                let text = try DocumentText.extract(file)
                result.append(["type": "text", "text": "Attached file \(file.lastPathComponent):\n\(text)"])
            }
        }
        return result
    }
    static func output(_ json: [String: Any]) throws -> String {
        guard json["status"] as? String == "completed" else { throw AssistantError.message("The AI response was incomplete. Try again or use a smaller assignment.") }
        let blocks = (json["steps"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "model_output" }.flatMap { $0["content"] as? [[String: Any]] ?? [] }
        let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AssistantError.message("The AI did not return an answer file. No file was saved.") }
        return text
    }

    static func openAIURL(base: String) -> URL? {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var components = URLComponents(string: trimmed), components.scheme?.lowercased() == "https" else { return nil }
        guard components.host?.isEmpty == false else { return nil }
        components.path += "/chat/completions"
        return components.url
    }

    static func openAIBody(model: String, system: String, parts: [[String: Any]]) throws -> [String: Any] {
        let converted: [[String: Any]] = try parts.map { part in
            switch part["type"] as? String {
            case "text":
                return ["type": "text", "text": part["text"] as? String ?? ""]
            case "image":
                let mime = part["mime_type"] as? String ?? "image/png"
                let data = part["data"] as? String ?? ""
                return ["type": "image_url", "image_url": ["url": "data:\(mime);base64,\(data)"]]
            default:
                throw AssistantError.message("This provider cannot read PDF files. Attach images, DOCX or text, or switch the provider to Gemini.")
            }
        }
        return ["model": model, "temperature": 0.3,
                "messages": [["role": "system", "content": system], ["role": "user", "content": converted]]]
    }

    static func openAIOutput(_ json: [String: Any]) throws -> String {
        let failure = AssistantError.message("The AI did not return an answer file. No file was saved.")
        guard let choice = (json["choices"] as? [[String: Any]])?.first,
              let message = choice["message"] as? [String: Any] else { throw failure }
        if let reason = choice["finish_reason"] as? String, reason != "stop" {
            throw AssistantError.message("The AI response was incomplete. Try again or use a smaller assignment.")
        }
        if let text = message["content"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        if let blocks = message["content"] as? [[String: Any]] {
            let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        }
        throw failure
    }
}

enum HomeworkReminders {
    static func upcoming(_ tasks: [Assignment], at now: Date) -> [(task: Assignment, due: Date)] {
        let future = tasks.compactMap { task -> (task: Assignment, due: Date)? in
            guard task.pending, let due = Beijing.parse(task.due), due > now else { return nil }
            return (task, due)
        }.sorted { ($0.due, $0.task.id) < ($1.due, $1.task.id) }
        return Array(future.prefix(48))
    }
}

@MainActor
final class HomeworkAssistant: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published var selectedID: String?
    @Published var busy = false
    @Published var error: String?
    @Published var progress: String?
    @Published var reminderNotice: String?
    @Published var result: HomeworkDraft?
    @Published var showingHistory = false
    @Published private(set) var revision: HomeworkDraft?
    @Published private(set) var memory = AnswerMemory()
    @Published private(set) var memoryNotice: String?
    private var expiry: Task<Void, Never>?
    private var memoryReadable = true
    @Published private(set) var history = DraftArchive()
    @Published private(set) var loadingHistory = false
    private var historyTask: Task<Void, Never>?
    var reveal: (() -> Void)?
    let root: URL
    private var scheduleSignature = ""
    private var reminderRetryAt = Date.distantPast
    private var scheduling: Task<Void, Never>?
    private var authorization: Task<Void, Never>?
    private var generation: Task<Void, Never>?
    private let center = UNUserNotificationCenter.current()
    private let defaults = UserDefaults.standard
    var enabled: Bool { defaults.bool(forKey: "aiReminders") }
    var leadHours: Int { max(1, defaults.object(forKey: "aiReminderHours") as? Int ?? 24) }

    init(root: URL) {
        self.root = root
        super.init()
        do { memory = try AnswerMemory.load(in: root) }
        catch {
            memoryReadable = false
            memoryNotice = "Could not load your conversations or prompts. Changes are available only in this session."
        }
        scheduleExpiry()
        center.delegate = self
        defaults.register(defaults: ["aiReminders": true, "aiReminderHours": 24])
        if enabled { enableReminders(true) }
    }
    func present(_ id: String?) {
        showingHistory = false
        if !busy, selectedID != id || revision.map({ memory.turns[$0.recordID]?.source.assignmentID != id }) == true {
            selectedID = id
            revision = nil
            error = nil
            result = nil
        }
        reveal?()
    }
    func reloadHistory() {
        historyTask?.cancel()
        loadingHistory = true
        historyTask = Task { [weak self, root] in
            let job = Task.detached(priority: .utility) { DraftArchive.scan(root: root) }
            let archive = await withTaskCancellationHandler {
                await job.value
            } onCancel: { job.cancel() }
            guard !Task.isCancelled, let self else { return }
            history = archive
            MarkdownReader.shared.updateDraftTitles(archive.entries)
            if let url = result?.url.resolvingSymlinksInPath() {
                result = archive.entries.first { $0.url == url }
            }
            loadingHistory = false
        }
    }
    func enableReminders(_ value: Bool) {
        defaults.set(value, forKey: "aiReminders")
        scheduleSignature = ""
        reminderRetryAt = .distantPast
        authorization?.cancel()
        if !value {
            reminderNotice = nil
            let previous = scheduling
            previous?.cancel()
            scheduling = Task {
                await previous?.value
                guard !Task.isCancelled, !enabled else { return }
                let requests = await center.pendingNotificationRequests()
                guard !Task.isCancelled, !enabled else { return }
                let ids = requests.filter { $0.identifier.hasPrefix("homework-") }.map(\.identifier)
                center.removePendingNotificationRequests(withIdentifiers: ids)
                let seen = Set(defaults.stringArray(forKey: "aiReminderLedger") ?? []).subtracting(ids)
                defaults.set(Array(seen), forKey: "aiReminderLedger")
            }
            return
        }
        authorization = Task {
            do {
                let allowed = try await center.requestAuthorization(options: [.alert, .sound])
                guard !Task.isCancelled, enabled else { return }
                reminderNotice = allowed ? "Reminders enabled. Keep the app running to discover new deadlines." : "Notifications are disabled. Enable them for Assignment Overview in macOS System Settings."
                if allowed { reminderRetryAt = .distantPast }
                else { defaults.set(false, forKey: "aiReminders") }
            } catch {
                guard !Task.isCancelled, enabled else { return }
                defaults.set(false, forKey: "aiReminders")
                reminderNotice = "Enable notifications for Assignment Overview in macOS System Settings. " + error.localizedDescription
            }
        }
    }
    func update(_ tasks: [Assignment]) {
        let now = Date()
        guard enabled, now >= reminderRetryAt else { return }
        let pending = HomeworkReminders.upcoming(tasks, at: now)
        let hours = leadHours
        let signature = pending.map { $0.task.id + "|" + ($0.task.due ?? "") }.joined(separator: "|") + ":\(hours)"
        guard signature != scheduleSignature else { return }
        scheduleSignature = signature
        let previous = scheduling
        previous?.cancel()
        scheduling = Task {
            await previous?.value
            guard !Task.isCancelled, enabled else { return }
            let settings = await center.notificationSettings()
            guard !Task.isCancelled, enabled else { return }
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                scheduleSignature = ""
                reminderRetryAt = Date().addingTimeInterval(30)
                return
            }
            var seen = Set(defaults.stringArray(forKey: "aiReminderLedger") ?? [])
            var valid: Set<String> = []
            var failure: String?
            for (item, due) in pending {
                guard !Task.isCancelled, enabled else { return }
                guard due > Date() else { continue }
                let token = item.id + "|" + (item.due ?? "") + "|\(hours)"
                let id = "homework-" + SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
                valid.insert(id)
                guard !seen.contains(id) else { continue }
                let content = UNMutableNotificationContent()
                content.title = "Homework deadline approaching"
                content.body = "\(item.title) — due \(Beijing.dateTime(due)). Open to approve AI help."
                content.sound = .default; content.userInfo = ["assignmentID": item.id]
                let seconds = max(1, due.addingTimeInterval(-Double(hours) * 3600).timeIntervalSinceNow)
                do {
                    try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)))
                    guard !Task.isCancelled, enabled else { center.removePendingNotificationRequests(withIdentifiers: [id]); return }
                    seen.insert(id)
                    defaults.set(Array(seen), forKey: "aiReminderLedger")
                } catch { failure = error.localizedDescription }
            }
            guard !Task.isCancelled, enabled else { return }
            let requests = await center.pendingNotificationRequests()
            guard !Task.isCancelled, enabled else { return }
            let stale = requests.filter { $0.identifier.hasPrefix("homework-") && !valid.contains($0.identifier) }.map(\.identifier)
            center.removePendingNotificationRequests(withIdentifiers: stale)
            defaults.set(Array(seen.subtracting(stale)), forKey: "aiReminderLedger")
            let delivered = await center.deliveredNotifications()
            guard !Task.isCancelled, enabled else { return }
            center.removeDeliveredNotifications(withIdentifiers: delivered.map { $0.request.identifier }.filter { $0.hasPrefix("homework-") && !valid.contains($0) })
            if let failure {
                reminderNotice = "Could not schedule a reminder: \(failure)"
                scheduleSignature = ""
                reminderRetryAt = Date().addingTimeInterval(30)
            } else if reminderNotice?.hasPrefix("Could not schedule a reminder: ") == true {
                reminderNotice = nil
            }
        }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) { completionHandler([.banner, .sound]) }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.content.userInfo["assignmentID"] as? String
        Task { @MainActor in self.present(id) }
        completionHandler()
    }
    func cancel() { generation?.cancel() }
    private static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        return try await session.data(for: request)
    }

    private var requirementsKey: String {
        root.lastPathComponent == Accounts.defaultID ? "aiExtraRequirements" : "aiExtraRequirements.\(root.lastPathComponent)"
    }

    func extraRequirements(for id: String) -> String {
        (defaults.dictionary(forKey: requirementsKey) as? [String: String])?[id] ?? ""
    }

    func setExtraRequirements(_ text: String, for id: String) {
        var all = defaults.dictionary(forKey: requirementsKey) as? [String: String] ?? [:]
        all[id] = text.isEmpty ? nil : text
        defaults.set(all, forKey: requirementsKey)
    }

    private func persistMemory() {
        guard memoryReadable else { return }
        do {
            try memory.write(in: root)
            memoryNotice = nil
        } catch {
            memoryNotice = "Could not save your conversations or prompts. Changes are available only in this session."
        }
    }

    private func scheduleExpiry() {
        expiry?.cancel()
        guard let next = memory.turns.values.map(\.expires).min() else { return }
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow))) }
            catch { return }
            guard let self else { return }
            if memory.expire(at: Date()) { persistMemory() }
            scheduleExpiry()
        }
    }

    func removePrompt(_ text: String) {
        memory.removePrompt(text)
        persistMemory()
    }

    func canRevise(_ draft: HomeworkDraft) -> Bool {
        !draft.unreadable && !draft.body.isEmpty && memory.turns[draft.recordID]?.active(at: Date()) == true
    }

    func edit(_ draft: HomeworkDraft?) {
        guard !busy else { return }
        revision = draft
        showingHistory = false
        error = nil
    }

    func generate(_ assignment: Assignment, files: [URL], language: String, extra: String, keep: Bool) {
        start(source: AnswerSource(assignment, files: files), files: files, language: language,
              prompt: extra, keep: keep, previous: nil)
    }

    func revise(_ draft: HomeworkDraft, language: String, prompt: String, keep: Bool) {
        guard !busy, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard canRevise(draft), let turn = memory.turns[draft.recordID] else {
            error = "The one-hour revision window has ended. The answer is still in history."
            return
        }
        start(source: turn.source, files: [], language: language, prompt: prompt, keep: keep, previous: draft)
    }

    private func start(source: AnswerSource, files: [URL], language: String, prompt: String, keep: Bool,
                       previous: HomeworkDraft?) {
        guard !busy else { return }
        let requirement = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if keep {
            memory.savePrompt(requirement)
            persistMemory()
        }
        busy = true
        error = nil
        progress = nil
        generation = Task {
            defer { busy = false; progress = nil }
            do {
                let provider = HomeworkAIProvider.current
                guard let key = try AssistantKeychain.read(provider.rawValue), !key.isEmpty else {
                    throw AssistantError.message("Add an API key for \(provider.label) in Settings → AI Assistant first.")
                }
                let preparation = Task.detached(priority: .userInitiated) { try PageImages.prepare(files) }
                let pages = try await withTaskCancellationHandler {
                    try await preparation.value
                } onCancel: { preparation.cancel() }
                let thread = previous.map { memory.thread(for: $0.recordID) } ?? []
                if previous != nil && thread.isEmpty {
                    throw AssistantError.message("The one-hour revision window has ended. The answer is still in history.")
                }
                let layout = AnswerDocument(source: source, language: language)
                let document = try await layout.generate(pages: pages, prompt: requirement,
                                                         previous: previous?.body, thread: thread,
                                                         progress: { self.progress = $0 }) { parts in
                    try await self.complete(provider: provider, key: key, system: layout.system, parts: parts)
                }
                try Task.checkCancellation()
                let draft = try save(document, source: source, prompt: requirement, previous: previous)
                result = draft
                if previous != nil { revision = draft }
                reloadHistory()
                MarkdownReader.shared.open(draft.url, title: draft.readerTitle)
            } catch {
                self.error = Task.isCancelled ? "Generation canceled. No answer file was saved." : error.localizedDescription
            }
        }
    }

    private func save(_ document: String, source: AnswerSource, prompt: String,
                      previous: HomeworkDraft?) throws -> HomeworkDraft {
        let base = root.appendingPathComponent("AI Homework", isDirectory: true)
        let folder = base
            .appendingPathComponent(HomeworkDraft.folderName(source.subject, fallback: "Other"), isDirectory: true)
            .appendingPathComponent(HomeworkDraft.folderName(source.title, fallback: source.assignmentID), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let now = Date()
        let url = folder.appendingPathComponent("\(Beijing.day(now))-\(UUID().uuidString).md")
        try document.write(to: url, atomically: true, encoding: .utf8)
        let draft = HomeworkDraft(file: url, base: base, modified: now, document: document)
        memory.expire(at: now)
        memory.remember(AnswerTurn(id: draft.recordID, parent: previous?.recordID, created: now,
                                   source: source, prompt: prompt))
        persistMemory()
        scheduleExpiry()
        return draft
    }

    private func complete(provider: HomeworkAIProvider, key: String, system: String, parts: [[String: Any]]) async throws -> String {
        switch provider {
        case .gemini:
            let body: [String: Any] = ["model": HomeworkAIRequest.model, "store": false,
                "generation_config": ["max_output_tokens": 12000],
                "system_instruction": system, "input": parts]
            var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions")!)
            request.httpMethod = "POST"; request.timeoutInterval = 240
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            request.setValue("2026-05-20", forHTTPHeaderField: "Api-Revision")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await Self.send(request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                let message = (status == 400 || status == 401 || status == 403)
                    ? "Gemini rejected the request. Check your key, region availability, and the selected pages."
                    : status == 429 ? "Gemini free quota or rate limit reached. Try again later."
                    : "AI request failed (HTTP \(status))."
                throw AssistantError.message(message)
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AssistantError.message("Invalid AI response.") }
            return try HomeworkAIRequest.output(json)
        case .openAI:
            guard let url = HomeworkAIRequest.openAIURL(base: defaults.string(forKey: "aiBaseURL") ?? provider.defaultBaseURL) else {
                throw AssistantError.message("The base URL is not a valid https address. Use something like https://api.openai.com/v1.")
            }
            let saved = (defaults.string(forKey: "aiModel") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let body = try HomeworkAIRequest.openAIBody(model: saved.isEmpty ? provider.defaultModel : saved, system: system, parts: parts)
            var request = URLRequest(url: url)
            request.httpMethod = "POST"; request.timeoutInterval = 240
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await Self.send(request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                let detail = String(data: data.prefix(400), encoding: .utf8) ?? ""
                throw AssistantError.message("The AI provider returned HTTP \(status). Check the base URL, model and whether it supports images. \(detail)")
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AssistantError.message("Invalid AI response.") }
            return try HomeworkAIRequest.openAIOutput(json)
        }
    }

    func export(_ draft: HomeworkDraft) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = MarkdownFile.types
        panel.nameFieldStringValue = draft.exportName
        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            do { try Data(contentsOf: draft.url).write(to: destination, options: .atomic) }
            catch { NSAlert(error: error).runModal() }
        }
    }
}

struct HomeworkAISettings: View {
    @ObservedObject var assistant: HomeworkAssistant
    @AppStorage("aiReminders") private var reminders = false
    @AppStorage("aiReminderHours") private var hours = 24
    @AppStorage("aiProvider") private var provider = HomeworkAIProvider.gemini.rawValue
    @AppStorage("aiBaseURL") private var baseURL = ""
    @AppStorage("aiModel") private var model = ""
    @State private var key = ""
    @State private var freeProject = false
    @State private var notice = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("AI Assistant").font(.headline)
            Toggle("Deadline reminders", isOn: Binding(get: { reminders }, set: { reminders = $0; assistant.enableReminders($0) }))
            Picker("Remind me", selection: $hours) {
                Text("1 hour before").tag(1); Text("6 hours before").tag(6); Text("24 hours before").tag(24); Text("48 hours before").tag(48)
            }
            Text("Scheduled reminders can appear while the app is closed. Open the app regularly to refresh changed deadlines.").font(.caption).foregroundStyle(.secondary)
            Picker("Provider", selection: $provider) {
                ForEach(HomeworkAIProvider.allCases) { option in
                    Text(option.label).tag(option.rawValue)
                }
            }
            if HomeworkAIProvider(rawValue: provider) == .openAI {
                TextField("Base URL", text: $baseURL)
                TextField("Model", text: $model)
                Text("Any service that implements POST /chat/completions with a Bearer key. PDFs are not sent to these providers; attach images, DOCX or text instead.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Gemini 4 Hydrogen · Free-tier model").font(.callout)
                Link("Get a free Gemini API key", destination: URL(string: "https://aistudio.google.com/api-keys")!)
                Text("Use a Google project with billing disabled. The app cannot verify billing status from your key. Free quotas apply; requests stop at the limit.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("This key belongs to a project with billing disabled", isOn: $freeProject)
            }
            SecureField("API key", text: $key)
            HStack {
                Button("Save API Key") {
                    do {
                        try AssistantKeychain.save(key.trimmingCharacters(in: .whitespacesAndNewlines), account: provider)
                        if provider == HomeworkAIProvider.gemini.rawValue {
                            UserDefaults.standard.set(true, forKey: "geminiFreeProjectConfirmed")
                        }
                        key = ""; freeProject = false; notice = "API key saved in Keychain."
                    } catch { notice = error.localizedDescription }
                }.disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || (provider == HomeworkAIProvider.gemini.rawValue && !freeProject))
                Button("Remove API Key") {
                    do {
                        try AssistantKeychain.remove(provider)
                        if provider == HomeworkAIProvider.gemini.rawValue {
                            UserDefaults.standard.set(false, forKey: "geminiFreeProjectConfirmed")
                        }
                        notice = "API key removed."
                    } catch { notice = error.localizedDescription }
                }
            }
            Text("Approval sends the assignment text and selected files to the provider you chose. Their own terms apply to that content.")
                .font(.caption).foregroundStyle(.secondary)
            if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.caption) }
            if let message = assistant.reminderNotice { Text(LocalizedStringKey(message)).font(.caption) }
        }.textFieldStyle(.roundedBorder)
    }
}

struct HomeworkAIPanel: View {
    @Environment(\.deskTheme) private var theme
    @ObservedObject var assistant: HomeworkAssistant
    @ObservedObject var store: AssignmentStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("interfaceLanguage") private var language = "zh-Hans"
    @State private var files: [URL] = []
    @State private var historyFilters = DraftHistoryFilters()
    var selected: Assignment? { store.snapshot.tasks.first { $0.id == assistant.selectedID } }
    private var modelName: String {
        let saved = (UserDefaults.standard.string(forKey: "aiModel") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return HomeworkAIProvider.current == .gemini || saved.isEmpty ? HomeworkAIProvider.current.defaultModel : saved
    }
    private var outputLanguage: String { language == "en" ? "English" : "Chinese" }
    private var destination: String { "\(HomeworkAIProvider.current.label) · \(modelName)" }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("AI Assistant", selection: $assistant.showingHistory) {
                    Text(assistant.revision == nil ? "New answer" : "Revise answer").tag(false)
                    Text("Answer history (\(assistant.history.entries.count))").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 270, alignment: .leading)
                Spacer(minLength: 0)
                Button("Open Markdown…") { MarkdownReader.shared.chooseFiles() }
                Button("Close") { dismiss() }.disabled(assistant.busy)
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .background(theme.surface)
            Divider()
            if assistant.showingHistory {
                DraftHistoryView(assistant: assistant, assignment: selected, filters: $historyFilters)
            } else if let draft = assistant.revision {
                AnswerRevisionView(assistant: assistant, draft: draft, language: outputLanguage, destination: destination)
                    .id(draft.id)
            } else {
                composer
            }
        }
        .frame(minWidth: 560, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity, alignment: .top)
        .background(theme.background)
        .onAppear { assistant.reloadHistory() }
        .onChange(of: assistant.selectedID) { _, _ in
            files = []
            historyFilters.onlyCurrent = false
            assistant.error = nil
            assistant.result = nil
        }
    }

    private var composer: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Assignment", selection: $assistant.selectedID) {
                    Text("Choose an assignment").tag(nil as String?)
                    ForEach(store.snapshot.tasks.filter { ["assignment", "confirm"].contains($0.kind) }) { task in
                        Text(task.title).tag(Optional(task.id))
                    }
                }.disabled(assistant.busy)
                if let task = selected {
                    HStack(spacing: 8) {
                        Text(task.subject).font(.caption.weight(.semibold)).foregroundStyle(theme.primary)
                        if let due = Beijing.parse(task.due) {
                            Text("Due ") + Text(Beijing.dateTime(due)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let recent = assistant.history.entries.first(where: {
                            assistant.memory.turns[$0.recordID]?.source.assignmentID == task.id && assistant.canRevise($0)
                        }), recent.recordID != assistant.result?.recordID {
                            Button("Revise latest") { assistant.edit(recent) }
                                .buttonStyle(.borderless).disabled(assistant.busy)
                        }
                        let count = assistant.history.count(for: task)
                        if count > 0 {
                            Button {
                                historyFilters = .forAssignment(count: count)
                                assistant.showingHistory = true
                            } label: {
                                Label("Answers for this assignment (\(count))", systemImage: "clock.arrow.circlepath")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    ScrollView {
                        Text(task.original.isEmpty ? "No written instructions. Add the question files below." : task.original)
                            .font(.callout).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 84)
                    .padding(8)
                    .background(theme.surface, in: RoundedRectangle(cornerRadius: 8))

                    HStack(spacing: 8) {
                        Text("Attachments").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Add…") {
                            let panel = NSOpenPanel(); panel.allowsMultipleSelection = true; panel.canChooseDirectories = false
                            panel.begin { response in
                                if response == .OK, !assistant.busy, assistant.selectedID == task.id {
                                    files.append(contentsOf: panel.urls.filter { !files.contains($0) })
                                }
                            }
                        }.disabled(assistant.busy)
                        Button("Clear") { files = [] }.disabled(assistant.busy || files.isEmpty)
                    }
                    ForEach(task.attachments.indices, id: \.self) { index in
                        let attachment = task.attachments[index]
                        if let url = store.localURL(for: attachment, in: task) {
                            Toggle(attachment.name, isOn: Binding(get: { files.contains(url) }, set: { value in
                                if value { files.append(url) } else { files.removeAll { $0 == url } }
                            })).toggleStyle(.checkbox).disabled(assistant.busy)
                        } else {
                            Text(attachment.name + " — not downloaded").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if files.count > 1 {
                        Text("Answer order · a linked contents list will be added")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    ForEach(files, id: \.self) { url in
                        if let index = files.firstIndex(of: url) {
                            HStack(spacing: 7) {
                                Text(verbatim: "\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                Spacer()
                                if files.count > 1 {
                                    Button { files.swapAt(index, index - 1) } label: { Image(systemName: "chevron.up") }
                                        .help("Move up").accessibilityLabel("Move up").disabled(index == 0)
                                    Button { files.swapAt(index, index + 1) } label: { Image(systemName: "chevron.down") }
                                        .help("Move down").accessibilityLabel("Move down").disabled(index + 1 == files.count)
                                }
                                Button { files.removeAll { $0 == url } } label: { Image(systemName: "xmark.circle") }
                                    .help("Remove attachment").accessibilityLabel("Remove attachment")
                            }
                            .buttonStyle(.borderless).font(.callout).disabled(assistant.busy)
                        }
                    }
                    Divider()
                    AnswerPromptEditor(assistant: assistant, assignmentID: task.id,
                                       enabled: !task.original.isEmpty || !files.isEmpty,
                                       destination: destination) { prompt, keep in
                        assistant.generate(task, files: files, language: outputLanguage, extra: prompt, keep: keep)
                    }
                    .id(task.id)
                } else {
                    Text("Choose an assignment, or sync to load the homework referenced by the reminder.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let draft = assistant.result, assistant.memory.turns[draft.recordID]?.source.assignmentID == selected?.id {
                    Divider()
                    HStack {
                        Button("Read draft") { MarkdownReader.shared.open(draft.url, title: draft.readerTitle) }
                        if assistant.canRevise(draft) {
                            Button("Revise this answer") { assistant.edit(draft) }
                                .buttonStyle(.borderedProminent).disabled(assistant.busy)
                        }
                        Button("Export…") { assistant.export(draft) }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([draft.url]) }
                    }
                }
            }
            .padding(20)
        }
    }
}
