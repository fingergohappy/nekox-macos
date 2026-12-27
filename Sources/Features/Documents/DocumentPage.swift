import AppKit
import WebKit

/// The files of the viewer inside the app and the pictures of the documents, and nothing else.
final class ViewerFiles: NSObject, WKURLSchemeHandler {
    static let scheme = "nekox-doc"
    static let index = URL(string: "nekox-doc://app/index.html")!
    static let folder = Bundle.main.resourceURL!.appendingPathComponent("DocumentViewer", isDirectory: true)
    private static let types = ["html": "text/html", "css": "text/css", "woff2": "font/woff2"]
    private static let pictureNames: Set = ["png", "jpg", "jpeg", "gif", "webp", "svg"]

    /// Gets a picture that the document in this tab shows.
    var picture: ((_ tab: String, _ source: String) async throws -> Data)?
    private var pictures: [ObjectIdentifier: Task<Void, Never>] = [:]

    static func script(_ name: String) throws -> String {
        // The value of the last statement would go back to the app.
        try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) + "\n;0"
    }

    func webView(_: WKWebView, start task: any WKURLSchemeTask) {
        if task.request.url?.host == "picture" { return startPicture(task) }
        guard let url = task.request.url, url.host == "app", !url.pathComponents.contains(".."),
              let type = Self.types[url.pathExtension],
              let data = try? Data(contentsOf: Self.folder.appendingPathComponent(url.path))
        else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
        Self.answer(task, url, data, type: type)
    }

    /// Calling the task after it was stopped would end the app.
    func webView(_: WKWebView, stop task: any WKURLSchemeTask) {
        pictures.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }

    private func startPicture(_ task: any WKURLSchemeTask) {
        guard let picture, let url = task.request.url, url.pathComponents.count == 3,
              let source = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "src" })?.value,
              let path = source.split(whereSeparator: { "?#".contains($0) }).first,
              Self.pictureNames.contains((String(path) as NSString).pathExtension.lowercased())
        else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
        let id = ObjectIdentifier(task)
        pictures[id] = Task { [weak self] in
            let result: Result<Data, any Error>
            do { result = try await .success(picture(url.pathComponents[1], source)) } catch { result = .failure(error) }
            guard self?.pictures.removeValue(forKey: id) != nil else { return }
            switch result {
            case let .success(data): Self.answer(task, url, data, type: Self.type(of: data), policy: "default-src 'none'; sandbox")
            case .failure: task.didFailWithError(URLError(.fileDoesNotExist))
            }
        }
    }

    /// By the content: behind a link the name can say something else.
    private static func type(of data: Data) -> String {
        let types: [([UInt8], String)] = [([0x89, 0x50, 0x4E, 0x47], "image/png"), ([0xFF, 0xD8, 0xFF], "image/jpeg"), (Array("GIF8".utf8), "image/gif"), (Array("RIFF".utf8), "image/webp")]
        return types.first { data.starts(with: $0.0) }?.1 ?? "image/svg+xml"
    }

    private static func answer(_ task: any WKURLSchemeTask, _ url: URL, _ data: Data, type: String, policy: String? = nil) {
        var fields = ["Content-Type": type, "X-Content-Type-Options": "nosniff", "X-DNS-Prefetch-Control": "off"]
        fields["Content-Security-Policy"] = policy
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: fields)!)
        task.didReceive(data)
        task.didFinish()
    }

    func stop() {
        picture = nil
        pictures.values.forEach { $0.cancel() }
        pictures = [:]
    }
}

/// What the viewer tells the app. `id` is that of the tab.
enum DocumentMessage {
    case link(String)
    /// A command of Vim, by its name in editor.js. `force` is the "!" behind it.
    case command(String, id: String, force: Bool)
    case dirty(Bool, id: String)
    /// What the user wrote so far.
    case draft(String, id: String)
    /// "insert", "normal" or "command".
    case mode(String, id: String)
    case note(DocumentNoteMessage, id: String)

    fileprivate init?(_ body: [String: Any]) {
        if let link = body["link"] as? String {
            self = .link(link)
            return
        }
        guard let id = body["id"] as? String else { return nil }
        if let name = body["command"] as? String {
            self = .command(name, id: id, force: body["force"] as? Bool ?? false)
        } else if let isDirty = body["dirty"] as? Bool {
            self = .dirty(isDirty, id: id)
        } else if let text = body["draft"] as? String {
            self = .draft(text, id: id)
        } else if let mode = body["mode"] as? String {
            self = .mode(mode, id: id)
        } else if let message = DocumentNoteMessage(body) {
            self = .note(message, id: id)
        } else {
            return nil
        }
    }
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
            guard let page, let body = message.body as? [String: Any] else { return }
            if let names = body["needs"] as? [String] {
                Task { try? await page.enhance(with: names) }
            } else if let message = DocumentMessage(body) {
                page.onMessage?(message)
            }
        }
    }

    static let world = WKContentWorld.world(name: "nekox")

    let webView: WKWebView
    var onMessage: ((DocumentMessage) -> Void)?
    /// The web process ended, and the page is empty.
    var onCrash: (() -> Void)?

    /// The policy of the page does not bind the scripts of the viewer. This binds everything in the web view.
    private static var offline: WKContentRuleList?
    private static let offlineRules = """
    [{"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
     {"trigger": {"url-filter": "^nekox-doc:"}, "action": {"type": "ignore-previous-rules"}}]
    """

    private let files = ViewerFiles()
    private var loading: CheckedContinuation<Void, any Error>?
    private var hasLoaded = false
    private var ready: Task<Void, any Error>?
    private var libraries: [String: Task<Void, any Error>] = [:]

    init(picture: @escaping (_ tab: String, _ source: String) async throws -> Data) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.setURLSchemeHandler(files, forURLScheme: ViewerFiles.scheme)
        let messages = Messages()
        configuration.userContentController.add(messages, contentWorld: Self.world, name: "nekox")
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        super.init()
        files.picture = picture
        messages.page = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = false
        // White until the theme is there.
        webView.isHidden = true
    }

    func close() {
        onMessage = nil
        files.stop()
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
            for name in names + ["viewer.js", "align.js", "notes.js", "caret.js"] { try await run(script: name) }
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

    /// The one that comes next can be there first, so it is asked again once the page is ready.
    func hideOthers(than id: String, isWanted: @escaping () -> Bool) {
        Task {
            guard (try? await ready?.value) != nil, isWanted() else { return }
            _ = try? await webView.callAsyncJavaScript("nekox.hideAllBut(id)", arguments: ["id": id], contentWorld: Self.world)
        }
    }

    /// Without a text it shows the document again as it was. `isWanted` is asked once the page is ready, which can take a
    /// while. Returns whether it was shown.
    func show(_ id: String, text: String?, isWanted: () -> Bool) async throws -> Bool {
        try await ready?.value
        guard isWanted() else { return false }
        let needs = try await webView.callAsyncJavaScript("return await nekox.show(id, text)", arguments: ["id": id, "text": text ?? NSNull()], contentWorld: Self.world) as? [String] ?? []
        if !needs.isEmpty { try await enhance(with: needs) }
        return true
    }

    private func enhance(with names: [String]) async throws {
        for name in names where ["katex", "mermaid"].contains(name) { try await load(library: name) }
        try await call("await nekox.enhance()")
    }

    /// Opens the document in the editor, with this text instead of that of the file. It has to be on the page already.
    func edit(_ id: String, draft: String?, isSplit: Bool) async throws -> Bool {
        let task = libraries["editor"] ?? Task {
            try await run(script: "vendor/codemirror.min.js")
            try await run(script: "editor.js")
            try await call("nekox.editor.setLabels(values)", ["values": Self.editorLabels])
        }
        libraries["editor"] = task
        do { try await task.value } catch {
            libraries["editor"] = nil
            throw error
        }
        try await call("nekox.editor.setSplit(isSplit)", ["isSplit": isSplit])
        return try await call("return nekox.editor.open(id, draft)", ["id": id, "draft": draft ?? NSNull()]) as? Bool ?? false
    }

    private static var editorLabels: [String: String] {
        [
            "saved": L10n.s("已存储", "Saved"),
            "onlyHere": L10n.s("只能存储到原文件", "Can only save to this file"),
            "keepMine": L10n.s("保留", "Keep"),
            "takeTheirs": L10n.s("还原", "Revert"),
        ]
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
