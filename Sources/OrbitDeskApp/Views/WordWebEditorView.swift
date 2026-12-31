import AppKit
import OrbitDeskCore
import SwiftUI
import WebKit

/// Sandboxed offline WKWebView hosting the bundled `.docx` visual editor (zero network access).
struct WordWebEditorView: NSViewRepresentable {
    let bytes: Data
    let handle: DocumentEditorHandle
    let onChanged: () -> Void
    let onSaveShortcut: () -> Void
    let onError: (String) -> Void
    let onAskAI: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> WKWebView {
        if let webView = handle.wordView {
            handle.wordView = nil
            webView.configuration.userContentController.add(context.coordinator, name: "wordBridge")
            webView.navigationDelegate = context.coordinator
            context.coordinator.webView = webView
            context.coordinator.didInjectInitialBytes = true
            context.coordinator.bindHandle()
            return webView
        }
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "wordBridge")

        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.websiteDataStore = .nonPersistent()

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        context.coordinator.webView = webView
        context.coordinator.bindHandle()

        if let html = Self.loadBundledHTML() {
            webView.loadHTMLString(html, baseURL: nil)
        } else {
            let fallback = """
            <!doctype html><meta charset="utf-8">
            <body style="font-family:-apple-system;padding:24px;color:#666;font-size:13px;">
            未找到离线 Word 编辑器资源（word-editor.html）。请运行 scripts/build-app.sh 生成完整资源包，或点按底栏「打开」调用系统应用编辑。
            </body>
            """
            webView.loadHTMLString(fallback, baseURL: nil)
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.bindHandle()
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "wordBridge")
        if coordinator.didInjectInitialBytes { coordinator.parent.handle.wordView = webView }
        coordinator.cancelPending()
    }

    private static func loadBundledHTML() -> String? {
        if let url = Bundle.module.url(forResource: "word-editor", withExtension: "html", subdirectory: "Resources")
            ?? Bundle.module.url(forResource: "word-editor", withExtension: "html") {
            return try? String(contentsOf: url, encoding: .utf8)
        }
        return nil
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: WordWebEditorView
        weak var webView: WKWebView?
        private var pendingSerialize: CheckedContinuation<Data, Error>?
        var didInjectInitialBytes = false

        init(_ parent: WordWebEditorView) {
            self.parent = parent
        }

        func bindHandle() {
            parent.handle.requestSelection = { [weak self] in
                self?.webView?.evaluateJavaScript("window.__orbitdeskWord && window.__orbitdeskWord.select()")
            }
            parent.handle.serialize = { [weak self] in
                guard let self, let webView = self.webView else {
                    throw CoreError("Word 编辑器尚未载入。")
                }
                return try await withCheckedThrowingContinuation { continuation in
                    self.pendingSerialize?.resume(throwing: CoreError("上一次保存已取消。"))
                    self.pendingSerialize = continuation
                    webView.evaluateJavaScript("window.__orbitdeskWord && window.__orbitdeskWord.serialize()") { _, error in
                        if let error {
                            Task { @MainActor in
                                self.pendingSerialize?.resume(throwing: error)
                                self.pendingSerialize = nil
                            }
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
                        guard let self, let cont = self.pendingSerialize else { return }
                        self.pendingSerialize = nil
                        cont.resume(throwing: CoreError("Word 保存超时，原文档未修改。"))
                    }
                }
            }
        }

        func cancelPending() {
            pendingSerialize?.resume(throwing: CoreError("编辑器已关闭。"))
            pendingSerialize = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !didInjectInitialBytes else { return }
            didInjectInitialBytes = true
            let b64 = parent.bytes.base64EncodedString()
            webView.evaluateJavaScript("window.__orbitdeskWord && window.__orbitdeskWord.load('\(b64)')")
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            // Strict offline sandbox: only allow initial about:blank HTML load
            if navigationAction.navigationType == .other && navigationAction.request.url?.absoluteString == "about:blank" {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }
            switch type {
            case "changed":
                parent.onChanged()
            case "save":
                parent.onSaveShortcut()
            case "selection":
                let text = (body["value"] as? String) ?? ""
                parent.onAskAI(text)
            case "bytes":
                if let b64 = body["value"] as? String, let data = Data(base64Encoded: b64) {
                    let cont = pendingSerialize
                    pendingSerialize = nil
                    cont?.resume(returning: data)
                } else {
                    let cont = pendingSerialize
                    pendingSerialize = nil
                    cont?.resume(throwing: CoreError("Word 返回的数据无效。"))
                }
            case "error":
                let msg = (body["value"] as? String) ?? "未知错误"
                if let cont = pendingSerialize {
                    pendingSerialize = nil
                    cont.resume(throwing: CoreError(msg))
                } else {
                    parent.onError("Word · \(msg)")
                }
            default:
                break
            }
        }
    }
}
