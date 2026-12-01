import AppKit
import SwiftUI
import WebKit

/// Renders an assistant draft as Markdown instead of raw text.
struct MarkdownView: NSViewRepresentable {
    let markdown: String

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.navigationDelegate = context.coordinator
        view.underPageBackgroundColor = .clear
        view.setValue(false, forKey: "allowsBackForwardNavigationGestures")
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let folder = Bundle.main.resourceURL?.appendingPathComponent("KaTeX", isDirectory: true)
        if context.coordinator.css == nil, let folder {
            context.coordinator.css = try? String(contentsOf: folder.appendingPathComponent("katex.min.css"), encoding: .utf8)
            context.coordinator.js = try? String(contentsOf: folder.appendingPathComponent("katex.min.js"), encoding: .utf8)
        }
        let html = MarkdownHTML.render(markdown, katexCSS: context.coordinator.css, katexJS: context.coordinator.js)
        view.loadHTMLString(html, baseURL: folder)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var css: String?
        var js: String?

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url, url.scheme?.hasPrefix("http") == true {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
