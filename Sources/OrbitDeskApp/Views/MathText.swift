import OrbitDeskCore
import SwiftUI
import WebKit

/// Only paragraphs containing math need a WebKit view. Send data as arguments,
/// never as HTML or script source, even for incomplete streaming responses.
struct MathText: View {
    let content: MarkdownMath
    let prepared: String
    let size: CGFloat
    let bold: Bool
    @State private var height: CGFloat = 24
    @State private var failed = false

    var body: some View {
        if failed || MathWebView.template == nil {
            Text(verbatim: content.original)
        } else {
            MathWebView(content: content, prepared: prepared, size: size, bold: bold,
                        height: $height, failed: $failed)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .accessibilityLabel(content.original)
        }
    }

}

private struct MathWebView: NSViewRepresentable {
    static let template = Bundle.module.url(forResource: "math", withExtension: "html", subdirectory: "Resources")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    let content: MarkdownMath
    let prepared: String
    let size: CGFloat
    let bold: Bool
    @Binding var height: CGFloat
    @Binding var failed: Bool
    @Environment(\.colorScheme) var scheme
    @Environment(\.openURL) var openURL

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "math")
        let view = WKWebView(frame: .zero, configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        view.loadHTMLString(Self.template ?? "", baseURL: nil)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        let old = coordinator.parent
        coordinator.parent = self
        if old.prepared != prepared || old.content != content || old.scheme != scheme || old.size != size || old.bold != bold {
            coordinator.render(view)
        }
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "math")
        view.navigationDelegate = nil
    }

    private func items() -> [[String: Any]] {
        let attr = (try? AttributedString(markdown: prepared, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(content.markdown)
        guard attr.characters.filter({ $0 == MarkdownMath.marker }).count == content.formulas.count else {
            return [["text": content.original]]
        }
        var formulas = content.formulas.makeIterator()
        var result = [[String: Any]]()
        for run in attr.runs {
            let intent = run.inlinePresentationIntent ?? []
            let parts = String(attr[run.range].characters).split(separator: MarkdownMath.marker, omittingEmptySubsequences: false)
            for (index, part) in parts.enumerated() {
                if index > 0, let formula = formulas.next() {
                    result.append(["text": formula.source, "tex": formula.tex, "display": formula.display])
                }
                if !part.isEmpty {
                    var item: [String: Any] = ["text": String(part), "code": intent.contains(.code),
                                               "bold": intent.contains(.stronglyEmphasized), "italic": intent.contains(.emphasized)]
                    item["link"] = run.link?.absoluteString
                    result.append(item)
                }
            }
        }
        return result
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: MathWebView
        private var ready = false
        init(_ parent: MathWebView) { self.parent = parent }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            render(view)
        }

        func render(_ view: WKWebView) {
            guard ready else { return }
            view.callAsyncJavaScript("render(items, dark, size, bold)",
                arguments: ["items": parent.items(), "dark": parent.scheme == .dark,
                            "size": Double(parent.size), "bold": parent.bold],
                in: nil, in: .page) { [weak self] result in
                    if case .failure = result { self?.parent.failed = true }
                }
        }

        @objc private func copyFormula(_ sender: NSMenuItem) {
            guard let source = sender.representedObject as? String else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(source, forType: .string)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { parent.failed = true }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let data = message.body as? [String: Any] else { return }
            if let height = data["height"] as? Double, height > 0, height != parent.height {
                parent.height = height
            } else if let link = data["link"] as? String, let url = URL(string: link),
                      ["https", "http", "orbitdesk-file"].contains(url.scheme?.lowercased() ?? "") {
                parent.openURL(url)
            } else if let source = data["copy"] as? String {
                let menu = NSMenu()
                let action = menu.addItem(withTitle: "复制 LaTeX 公式", action: #selector(copyFormula(_:)), keyEquivalent: "")
                action.representedObject = source
                action.target = self
                menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            }
        }
    }
}
