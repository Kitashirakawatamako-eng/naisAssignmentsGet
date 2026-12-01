import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Files opened in the reader are local. WebKit only sees bundled scripts, fonts
/// and explicitly referenced images under the document's directory.
final class MarkdownAssets: NSObject, WKURLSchemeHandler {
    let directory: URL

    init(document: URL) {
        directory = document.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
    }

    func relativeFile(_ request: URL) -> URL? {
        guard request.scheme == "md-asset", request.host == "document",
              let encoded = URLComponents(url: request, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              let reference = String(encoded.dropFirst()).removingPercentEncoding,
              let parts = URLComponents(string: reference), parts.scheme == nil, parts.host == nil,
              !parts.path.isEmpty, !parts.path.hasPrefix("/") else { return nil }
        let file = directory.appendingPathComponent(parts.path).standardizedFileURL.resolvingSymlinksInPath()
        return file.path.hasPrefix(directory.path + "/") ? file : nil
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let file = relativeFile(url),
              let type = UTType(filenameExtension: file.pathExtension),
              [.png, .jpeg, .gif, .webP, .tiff].contains(type),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        task.didReceive(URLResponse(url: url, mimeType: type.preferredMIMEType,
                                    expectedContentLength: data.count, textEncodingName: nil))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

@MainActor
final class MarkdownPage: NSObject, ObservableObject, WKNavigationDelegate {
    let view: WKWebView
    let url: URL
    private let assets: MarkdownAssets
    private var document: String?
    private var ready = false
    private var readTask: Task<Void, Never>?
    @Published var failure: String?
    @Published var sourceMode = false { didSet { render() } }
    @Published var zoom: Int { didSet {
        view.pageZoom = CGFloat(zoom) / 100
        UserDefaults.standard.set(zoom, forKey: "markdownReaderZoom")
    } }
    @Published var searching = false
    @Published var search = ""
    @Published var noMatch = false

    init(url: URL) {
        self.url = url
        assets = MarkdownAssets(document: url)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(assets, forURLScheme: "md-asset")
        view = WKWebView(frame: .zero, configuration: config)
        let saved = UserDefaults.standard.object(forKey: "markdownReaderZoom") as? Int ?? 100
        zoom = min(300, max(75, saved))
        super.init()
        view.navigationDelegate = self
        view.allowsMagnification = true
        view.pageZoom = CGFloat(zoom) / 100
        reload()
    }

    func reload() {
        failure = nil
        if !ready, let resources = Bundle.main.resourceURL {
            view.loadFileURL(resources.appendingPathComponent("MarkdownReader/reader.html"), allowingReadAccessTo: resources)
        }
        readTask?.cancel()
        let file = url
        readTask = Task { [weak self] in
            do {
                let text = try await Task.detached(priority: .userInitiated) {
                    try MarkdownFile.read(file)
                }.value
                guard !Task.isCancelled else { return }
                self?.document = text
                self?.render()
            } catch {
                if !Task.isCancelled { self?.failure = error.localizedDescription }
            }
        }
    }

    private func render() {
        guard ready, let document else { return }
        view.callAsyncJavaScript("displayDocument(markdown, sourceMode)", arguments: [
            "markdown": document, "sourceMode": sourceMode
        ], in: nil, in: .page) { [weak self] result in
            if case let .failure(error) = result { self?.failure = error.localizedDescription }
        }
    }

    func find(backwards: Bool = false) {
        guard !search.isEmpty else { noMatch = false; return }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.wraps = true
        let query = search
        view.find(query, configuration: config) { [weak self] result in
            if self?.search == query { self?.noMatch = !result.matchFound }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        render()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failure = error.localizedDescription }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        reload()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let target = action.request.url else { decisionHandler(.cancel); return }
        if action.navigationType == .linkActivated {
            if let file = assets.relativeFile(target), MarkdownFile.accepts(file) {
                MarkdownReader.shared.open(file)
            } else if ["https", "http"].contains(target.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(target)
            } else if target.isFileURL, target.path == webView.url?.path, target.fragment != nil {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        } else {
            decisionHandler(target.isFileURL && target.path == Bundle.main.resourceURL?
                .appendingPathComponent("MarkdownReader/reader.html").path ? .allow : .cancel)
        }
    }
}

struct MarkdownView: NSViewRepresentable {
    let page: MarkdownPage
    func makeNSView(context: Context) -> WKWebView { page.view }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
