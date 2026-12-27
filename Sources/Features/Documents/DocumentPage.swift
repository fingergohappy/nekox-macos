import AppKit
import WebKit

/// The files of the viewer inside the app, and nothing else.
private final class ViewerFiles: NSObject, WKURLSchemeHandler {
    static let scheme = "nekox-doc"
    static let index = URL(string: "nekox-doc://app/index.html")!
    static let folder = Bundle.main.resourceURL!.appendingPathComponent("DocumentViewer", isDirectory: true)
    private static let types = ["html": "text/html", "css": "text/css", "woff2": "font/woff2"]

    static func script(_ name: String) throws -> String {
        // The value of the last statement would go back to the app.
        try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) + "\n;0"
    }

    func webView(_: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, url.host == "app", !url.pathComponents.contains(".."),
              let type = Self.types[url.pathExtension],
              let data = try? Data(contentsOf: Self.folder.appendingPathComponent(url.path))
        else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": type, "X-DNS-Prefetch-Control": "off"])!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_: WKWebView, stop _: any WKURLSchemeTask) {}
}

/// The one web view that all documents share.
///
/// What it shows is not trusted. The page may run no script and may load nothing but the fonts and styles of the
/// viewer. The viewer itself runs in a world of its own, where the page has no access.
@MainActor
final class DocumentPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    /// The content controller keeps its handler, which must not keep the page.
    private final class Messages: NSObject, WKScriptMessageHandler {
        weak var page: DocumentPage?
        func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let link = (message.body as? [String: Any])?["link"] as? String else { return }
            page?.onLink?(link)
        }
    }

    static let world = WKContentWorld.world(name: "nekox")

    let webView: WKWebView
    var onLink: ((String) -> Void)?
    /// The web process ended, and the page is empty.
    var onCrash: (() -> Void)?

    /// The policy of the page does not bind the scripts of the viewer. This binds everything in the web view.
    private static var offline: WKContentRuleList?
    private static let offlineRules = """
    [{"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
     {"trigger": {"url-filter": "^nekox-doc:"}, "action": {"type": "ignore-previous-rules"}}]
    """

    private var loading: CheckedContinuation<Void, any Error>?
    private var hasLoaded = false
    private var ready: Task<Void, any Error>?
    private var libraries: [String: Task<Void, any Error>] = [:]

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.setURLSchemeHandler(ViewerFiles(), forURLScheme: ViewerFiles.scheme)
        let messages = Messages()
        configuration.userContentController.add(messages, contentWorld: Self.world, name: "nekox")
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        super.init()
        messages.page = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = false
        // White until the theme is there.
        webView.isHidden = true
    }

    func close() {
        onLink = nil
        onCrash = nil
        ready?.cancel()
        libraries.values.forEach { $0.cancel() }
        webView.stopLoading()
        finishLoading(throwing: CancellationError())
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.removeFromSuperview()
    }

    func start(theme: [String: String]) {
        ready = Task {
            if Self.offline == nil {
                Self.offline = try await WKContentRuleListStore.default()
                    .compileContentRuleList(forIdentifier: "nekox-documents", encodedContentRuleList: Self.offlineRules)
            }
            guard let offline = Self.offline else { throw URLError(.cannotLoadFromNetwork) }
            webView.configuration.userContentController.add(offline)
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation {
                loading = $0
                webView.load(URLRequest(url: ViewerFiles.index))
            }
            let names = ["markdown-it.min", "markdown-it-footnote.min", "texmath", "highlight.min", "purify.min"].map { "vendor/\($0).js" }
            for name in names + ["viewer.js"] { try await run(script: name) }
            _ = try await webView.callAsyncJavaScript("await nekox.setTheme(values)", arguments: ["values": theme], contentWorld: Self.world)
            webView.isHidden = false
        }
    }

    @discardableResult
    func call(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try await ready?.value
        return try await webView.callAsyncJavaScript(body, arguments: arguments, contentWorld: Self.world)
    }

    /// A call whose end nobody waits for.
    func send(_ body: String, _ arguments: [String: Any] = [:]) {
        Task { _ = try? await call(body, arguments) }
    }

    /// Without a text it shows the document again as it was. `isWanted` is asked once the page is ready, which can take a
    /// while. Returns whether it was shown.
    func show(_ id: String, text: String?, isWanted: () -> Bool) async throws -> Bool {
        try await ready?.value
        guard isWanted() else { return false }
        let needs = try await webView.callAsyncJavaScript("return await nekox.show(id, text)", arguments: ["id": id, "text": text ?? NSNull()], contentWorld: Self.world) as? [String] ?? []
        if !needs.isEmpty {
            for name in needs { try await load(library: name) }
            try await call("await nekox.enhance()")
        }
        return true
    }

    /// The large ones, once a document has something for them.
    private func load(library name: String) async throws {
        let task = libraries[name] ?? Task {
            try await run(script: "vendor/\(name).min.js")
            try await call("nekox.loaded()")
        }
        libraries[name] = task
        do { try await task.value } catch {
            libraries[name] = nil
            throw error
        }
    }

    private func run(script name: String) async throws {
        try Task.checkCancellation()
        _ = try await webView.evaluateJavaScript(ViewerFiles.script(name), contentWorld: Self.world)
    }

    // MARK: Web view

    private func finishLoading(throwing error: (any Error)? = nil) {
        let continuation = loading
        loading = nil
        if let error { continuation?.resume(throwing: error) } else { continuation?.resume() }
    }

    func webView(_: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard !hasLoaded, !action.shouldPerformDownload, action.request.url == ViewerFiles.index else { return .cancel }
        hasLoaded = true
        return .allow
    }

    func webView(_: WKWebView, didFinish _: WKNavigation!) { finishLoading() }
    func webView(_: WKWebView, didFail _: WKNavigation!, withError error: any Error) { finishLoading(throwing: error) }
    func webView(_: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError error: any Error) { finishLoading(throwing: error) }

    func webViewWebContentProcessDidTerminate(_: WKWebView) {
        finishLoading(throwing: URLError(.cancelled))
        onCrash?()
    }

    func webView(_: WKWebView, createWebViewWith _: WKWebViewConfiguration, for _: WKNavigationAction, windowFeatures _: WKWindowFeatures) -> WKWebView? { nil }
}

extension NekoxThemePalette {
    /// The variables of viewer.css.
    var documentTheme: [String: String] {
        func ansi(_ index: Int) -> String {
            ansiPalette.indices.contains(index)
                ? ansiPalette[index].ensuringContrast(against: bgElevated, minRatio: 4, preferLight: isDark).cssValue
                : textPrimary.cssValue
        }
        return [
            "scheme": isDark ? "dark" : "light",
            "bg": bgTerminal.cssValue,
            "text": textPrimary.cssValue,
            "secondary": textSecondary.cssValue,
            "muted": textMuted.cssValue,
            "border": borderSubtle.cssValue,
            "elevated": bgElevated.cssValue,
            "tint": bgTerminal.blended(with: bgElevated, ratio: 0.5).cssValue,
            "accent": borderFocusSidebar.cssValue,
            "selection": bgTerminal.blended(with: borderFocusSidebar, ratio: 0.32).cssValue,
            "waiting": stateWaiting.cssValue,
            "running": stateRunning.cssValue,
            "done": stateDone.cssValue,
            "danger": stateDanger.cssValue,
            "mono": "ui-monospace, Menlo, monospace",
            "c-green": ansi(2), "c-yellow": ansi(3), "c-blue": ansi(4), "c-magenta": ansi(5), "c-cyan": ansi(6),
        ]
    }
}

private extension ThemeColorHex {
    var cssValue: String { String(format: "#%02X%02X%02X", red, green, blue) }
}
