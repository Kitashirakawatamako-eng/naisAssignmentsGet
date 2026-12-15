import Darwin
import Foundation

/// Watches a folder (Downloads by default) and reports files that appear after the watcher starts.
/// Used so AirDropped work files can be attached to the assignment currently being written.
@MainActor
final class DropInbox {
    var onNewFiles: (([URL]) -> Void)?
    var onAccessFailure: (() -> Void)?
    private var source: DispatchSourceFileSystemObject?
    private var startup: Task<Void, Never>?
    private var known: Set<String> = []
    private var folder: URL?
    private var started = Date()

    var isRunning: Bool { source != nil }

    func setEnabled(_ enabled: Bool, folder: URL) {
        stop()
        self.folder = folder
        guard enabled else { return }
        // Downloads access may wait for a macOS permission prompt. Never hold up the window.
        startup = Task { [weak self] in
            let (descriptor, baseline) = await Task.detached(priority: .utility) { () -> (Int32, Set<String>) in
                guard let files = Self.list(folder) else { return (-1, []) }
                return (open(folder.path, O_EVTONLY), Set(files.map(Self.key)))
            }.value
            guard !Task.isCancelled, let self else {
                if descriptor >= 0 { close(descriptor) }
                return
            }
            guard descriptor >= 0 else { self.onAccessFailure?(); return }
            self.known = baseline
            self.started = Date()
            self.watch(descriptor)
        }
    }

    private func watch(_ descriptor: Int32) {
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write], queue: .main)
        watcher.setEventHandler { [weak self] in self?.scan() }
        watcher.setCancelHandler { close(descriptor) }
        watcher.resume()
        source = watcher
    }

    func stop() {
        startup?.cancel()
        startup = nil
        source?.cancel()
        source = nil
    }

    private nonisolated static func list(_ folder: URL) -> [URL]? {
        try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles])
    }

    private nonisolated static func key(_ url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return "\(url.lastPathComponent)|\(values?.fileSize ?? 0)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
    }

    private func scan() {
        guard let folder, let files = Self.list(folder) else { return }
        let fresh = files.filter { !known.contains(Self.key($0)) }
        known.formUnion(files.map(Self.key))
        let ready = fresh.filter { url in
            let ext = url.pathExtension.lowercased()
            guard !["download", "crdownload", "part", "tmp"].contains(ext) else { return false }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true,
                  (values.contentModificationDate ?? .distantPast) >= started.addingTimeInterval(-2) else { return false }
            return (values.fileSize ?? 0) > 0
        }
        guard !ready.isEmpty else { return }
        onNewFiles?(ready)
    }
}
