import AppKit
import Foundation
import WebKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate {
    private var window: NSWindow!
    private var webView: WKWebView!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let config = WKWebViewConfiguration()
        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1460, height: 920),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "English Listening Tool"
        window.contentView = webView
        window.center()
        window.makeKeyAndOrderFront(nil)

        loadPlayer()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    private func loadPlayer() {
        guard let playerIndex = locatePlayerIndex() else {
            showErrorPage(
                title: "资源未找到",
                message: "未找到 english_tool/player/index.html。请重新运行 build_mac_app.command 打包应用。"
            )
            return
        }

        let readAccessRoot = playerIndex
            .deletingLastPathComponent()  // player
            .deletingLastPathComponent()  // english_tool

        webView.loadFileURL(playerIndex, allowingReadAccessTo: readAccessRoot)
    }

    private func locatePlayerIndex() -> URL? {
        let fm = FileManager.default
        let candidates: [URL] = [
            Bundle.main.resourceURL?.appendingPathComponent("english_tool/player/index.html"),
            Bundle.main.bundleURL
                .deletingLastPathComponent()
                .appendingPathComponent("english_tool/player/index.html"),
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("player/index.html")
        ].compactMap { $0 }

        for url in candidates where fm.fileExists(atPath: url.path) {
            return url
        }
        return nil
    }

    private func showErrorPage(title: String, message: String) {
        let safeTitle = htmlEscape(title)
        let safeMessage = htmlEscape(message)
        let html = """
        <!doctype html>
        <html lang="zh">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>\(safeTitle)</title>
          <style>
            body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; margin:0; background:#0f172a; color:#f8fafc; display:flex; align-items:center; justify-content:center; height:100vh; }
            .box { width:min(760px,92vw); padding:24px; border-radius:16px; background:#111c31; border:1px solid rgba(148,163,184,0.2); }
            h1 { margin:0 0 8px; font-size:24px; }
            p { margin:0; color:#cbd5e1; line-height:1.6; }
          </style>
        </head>
        <body>
          <div class="box">
            <h1>\(safeTitle)</h1>
            <p>\(safeMessage)</p>
          </div>
        </body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    private func htmlEscape(_ text: String) -> String {
        return text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    // Handle target="_blank": PDF and http links open with system app/browser.
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            if shouldOpenExternally(url) {
                NSWorkspace.shared.open(url)
            } else {
                webView.load(URLRequest(url: url))
            }
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            if shouldOpenExternally(url) {
                NSWorkspace.shared.open(url)
            } else {
                webView.load(URLRequest(url: url))
            }
        }
        return nil
    }

    private func shouldOpenExternally(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            return true
        }
        guard let scheme = url.scheme?.lowercased() else {
            return false
        }
        return scheme == "http" || scheme == "https"
    }
}

@main
enum MainApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        app.activate(ignoringOtherApps: true)
        app.run()
    }
}
