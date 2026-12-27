import AppKit
@testable import Nekox
import SwiftUI
import WebKit
import XCTest

/// The window with a real web view, off screen and without the keyboard.
@MainActor
final class DocumentWindowTests: XCTestCase {
    private actor Files {
        var texts: [String: String] = [:]
        var reads: [String] = []
        var problem: DocumentError?
        func set(_ text: String?, at path: String) { texts[path] = text }
        func fail(_ problem: DocumentError?) { self.problem = problem }
        func load(_ location: DocumentLocation, _ known: String?) throws -> LoadedDocument {
            if let problem { throw problem }
            let path = switch location {
            case let .file(_, path): path
            case let .copy(url, _): url
            }
            reads.append(path)
            guard let text = texts[path] else { throw DocumentError.notFound }
            let version = String(text.hashValue)
            return LoadedDocument(location: location, version: version, text: version == known ? nil : text)
        }
    }

    private let files = Files()
    private var controller: DocumentWindowController!
    private var opened: [String] = []

    override func setUp() async throws {
        controller = DocumentWindowController(
            theme: ThemeRegistry(), autosaveName: nil, refreshInterval: .seconds(3600),
            source: { [files] in DocumentSource(load: { try await files.load($0, $1) }, list: { _, _ in [] }) }
        )
        controller.takesKeyboard = false
        controller.openWebAddress = { [weak self] in self?.opened.append($0) }
    }

    override func tearDown() async throws {
        controller.close()
        controller = nil
    }

    private func open(_ path: String, _ text: String? = nil) async throws -> DocumentTab {
        if let text { await files.set(text, at: path) }
        controller.open(.file(hostID: "h", path: path))
        controller.window?.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        let tab = try XCTUnwrap(controller.model.tabs.first { $0.location == .file(hostID: "h", path: path) })
        try await wait { tab.hasContent || tab.problem != nil }
        return tab
    }

    private func wait(_ condition: () async throws -> Bool, line: UInt = #line) async throws {
        let end = Date.now + 15
        while try await !condition() {
            guard Date.now < end else { return XCTFail("timeout", line: line) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func js(_ body: String) async throws -> Any? { try await controller.page?.call(body) }
    private func text() async throws -> String { try await js("return document.body.innerText") as? String ?? "" }
    private var y: Double { get async throws { try await js("return document.scrollingElement.scrollTop") as? Double ?? -1 } }

    func testADocumentIsShownWithAllItsParts() async throws {
        _ = try await open("/w/a.md", """
        # 标题

        | a | b |
        |---|:-:|
        | 1 | 2 |

        - [x] done
        - [ ] open

        ```swift
        let x = 1
        ```

        ```mermaid
        flowchart LR
        A[开始] --> B[结束]
        ```

        Inline $x^2$ and

        $$\\int_0^1 x\\,dx$$

        Text[^1]

        [^1]: note
        """)
        try await wait { try await js("return document.querySelectorAll('.diagram svg').length") as? Int == 1 }
        let counts = try await js("""
        return ['h1#user-content-标题', '.wide td[align=center]', '.box.done', '.box:not(.done)', 'pre .hljs-keyword', '.math-inline .katex', '.math-block .katex', '.footnotes']
          .map((s) => document.querySelectorAll(s).length)
        """) as? [Int]
        XCTAssertEqual(counts, [1, 1, 1, 1, 1, 1, 1, 1])
    }

    func testADocumentCannotRunOrLoadAnything() async throws {
        let server = try LocalServer()
        defer { server.stop() }
        let address = "http://127.0.0.1:\(server.port)"
        _ = try await open("/w/evil.md", """
        <script>document.title = 'ran'</script>
        <img src=x onerror="document.title='ran'">
        <img src="\(address)/img.png">
        ![p](\(address)/md.png)
        <svg onload="document.title='ran'"><script>document.title='ran'</script></svg>
        <iframe src="\(address)/frame"></iframe>
        <object data="\(address)/object"></object>
        <link rel="stylesheet" href="\(address)/style.css"><link rel="prefetch" href="\(address)/prefetch">
        <style>@import url("\(address)/import.css"); body { background: url(\(address)/bg.png) }</style>
        <div style="background-image:url(\(address)/inline.png)" onclick="document.title='ran'">div</div>
        <meta http-equiv="refresh" content="0;url=\(address)/refresh">
        <base href="\(address)/">
        <form action="\(address)/form"><input name="q" autofocus onfocus="document.title='ran'"><button>go</button></form>
        <video src="\(address)/video.mp4" autoplay></video>
        <a id="js" href="javascript:document.title='ran'">js</a>
        <a id="file" href="file:///etc/passwd">file</a>
        <a id="web" href="https://example.com/x">web</a>

        ```mermaid
        flowchart LR
        A["<img src=x onerror=document.title='ran'>"] --> B
        click B href "javascript:document.title='ran'"
        ```

        $\\href{javascript:document.title='ran'}{x}$ $\\includegraphics{\(address)/tex.png}$

        end
        """)
        try await wait { try await js("return document.querySelectorAll('.wide.mermaid-source[data-drawn]').length") as? Int == 1 }
        for id in ["js", "file", "web"] { _ = try await js("document.getElementById('user-content-\(id)')?.click()") }
        // Even what the viewer itself would add cannot run in the page, and it cannot load anything either.
        _ = try await js("const s = document.createElement('script'); s.textContent = \"document.title = 'ran'\"; document.body.append(s)")
        _ = try await js("fetch('\(address)/fetch').catch(() => {})")
        try await Task.sleep(for: .milliseconds(600))
        let value1 = try await js("return document.title") as? String
        XCTAssertEqual(value1, "")
        XCTAssertEqual(server.requests, [])
        let value2 = try await js("return location.href") as? String
        XCTAssertEqual(value2, "nekox-doc://app/index.html")
        let value3 = try await js("return document.querySelectorAll('iframe,object,embed,form,input,video,base,article style:not(svg style),article link,article meta').length") as? Int
        XCTAssertEqual(value3, 0)
        XCTAssertEqual(opened, ["https://example.com/x"])
        let shown = try await self.text()
        XCTAssertTrue(shown.contains("end"))
        // The test itself: the server does count.
        _ = try await URLSession.shared.data(from: XCTUnwrap(URL(string: address + "/check")))
        XCTAssertEqual(server.requests, ["/check"])
    }

    func testARefreshKeepsThePlace() async throws {
        let paragraphs = (0 ..< 200).map { "Paragraph \($0) with some text." }
        let tab = try await open("/w/long.md", paragraphs.joined(separator: "\n\n"))
        _ = try await js("document.scrollingElement.scrollTop = 3000")
        func top() async throws -> [String: Any] {
            let found = try await js("""
            const p = [...document.querySelectorAll('p')].find((p) => p.getBoundingClientRect().bottom > 0);
            return { text: p.innerText, top: p.getBoundingClientRect().top };
            """) as? [String: Any]
            return try XCTUnwrap(found)
        }
        let before = try await top()
        await files.set((["New first", "New second"] + paragraphs + ["New last"]).joined(separator: "\n\n"), at: "/w/long.md")
        await controller.refresh(tab)
        let after = try await top()
        XCTAssertEqual(before["text"] as? String, after["text"] as? String)
        XCTAssertEqual(before["top"] as? Double ?? 0, after["top"] as? Double ?? 99, accuracy: 1)
        // Only the new ones were put in.
        await files.set((["New first", "New second"] + paragraphs.filter { !$0.contains(" 9 ") } + ["Other last"]).joined(separator: "\n\n"), at: "/w/long.md")
        _ = try await js("document.querySelectorAll('p').forEach((p) => { p.kept = true })")
        await controller.refresh(tab)
        let numbers = try await js("const p = [...document.querySelectorAll('p')]; return [p.length, p.filter((p) => p.kept).length]") as? [Int]
        XCTAssertEqual(numbers, [202, 201])
        await files.set((["New first", "New second"] + paragraphs + ["New last"]).joined(separator: "\n\n"), at: "/w/long.md")
        await controller.refresh(tab)
        let shown = try await self.text()
        XCTAssertTrue(shown.contains("New first") && shown.contains("New last"))

        // Another tab and back.
        let place = try await y
        _ = try await open("/w/b.md", "# B")
        let other = try await y
        XCTAssertEqual(other, 0)
        controller.perform(.cycleTab(1))
        try await wait { try await text().contains("New first") }
        let back = try await y
        XCTAssertEqual(back, place, accuracy: 1)
    }

    func testMovingAndFinding() async throws {
        _ = try await open("/w/a.md", (0 ..< 100).map { "## Heading \($0)\n\nneedle **nee**dle text" }.joined(separator: "\n\n"))
        controller.perform(.move("bottom"), isRepeat: true)
        try await wait { try await y > 1000 }
        controller.perform(.move("top"))
        try await wait { try await y == 0 }
        controller.perform(.move("lineDown"), isRepeat: true)
        try await wait { try await y == 58 }

        controller.perform(.find)
        controller.find("needle")
        try await wait { controller.model.match.count == 200 }
        let first = controller.model.match.index
        controller.perform(.findStep(1))
        try await wait { controller.model.match.index == first + 1 }
        controller.perform(.findStep(-1))
        controller.perform(.findStep(-1))
        try await wait { controller.model.match.index == (first + 199) % 200 }
        controller.perform(.confirmFind)
        XCTAssertEqual(controller.model.query, "needle", "n and N go on")
        controller.find("Needle")
        try await wait { controller.model.match.count == 0 }
        controller.perform(.endFind)
        XCTAssertFalse(controller.model.isFinding)
    }

    func testFormulasAndDiagramsInARefresh() async throws {
        let math = "```math\nx^2\n```", diagram = "```mermaid\nflowchart LR\nA --> B\n```"
        let tab = try await open("/w/a.md", "one\n\n\(math)\n\n\(diagram)\n\nend")
        func counts() async throws -> [Int]? {
            try await js("return ['.math-block', '.diagram svg'].map((s) => document.querySelectorAll(s).length)") as? [Int]
        }
        try await wait { try await counts() == [1, 1] }
        _ = try await js("document.querySelector('.diagram svg').kept = true")
        await files.set("one\n\ntwo\n\n\(math)\n\n\(diagram)\n\nend", at: "/w/a.md")
        await controller.refresh(tab)
        XCTAssertNil(tab.problem)
        let after = try await counts()
        XCTAssertEqual(after, [1, 1])
        let isKept = try await js("return document.querySelector('.diagram svg').kept === true") as? Bool
        XCTAssertEqual(isKept, true)
        controller.find("b")
        try await wait { controller.model.match.count == 1 }
        let found = try await js("return document.querySelectorAll('.diagram .found.current').length") as? Int
        XCTAssertEqual(found, 1)
        controller.perform(.endFind)
        try await wait { try await js("return document.querySelectorAll('.found').length") as? Int == 0 }
        await files.set("one\n\ntwo\n\nend", at: "/w/a.md")
        await controller.refresh(tab)
        let gone = try await counts()
        XCTAssertEqual(gone, [0, 0])
        let shown = try await self.text()
        XCTAssertEqual(shown.split(separator: "\n").filter { !$0.isEmpty }, ["one", "two", "end"])

        // Class names of the viewer in a document mean nothing.
        await files.set("<div class=\"mermaid-source\">mine</div>", at: "/w/a.md")
        await controller.refresh(tab)
        let own = try await self.text()
        XCTAssertEqual(own.trimmingCharacters(in: .whitespacesAndNewlines), "mine")
    }

    func testQuickChangesOfTheTab() async throws {
        for name in ["a", "b", "c"] { await files.set("# \(name)-text", at: "/w/\(name).md") }
        // All before the page is ready.
        for name in ["a", "b", "c"] { controller.open(.file(hostID: "h", path: "/w/\(name).md")) }
        controller.perform(.selectTab(1))
        try await wait { try await self.text().contains("b-text") }
        controller.perform(.selectTab(0))
        controller.perform(.selectTab(2))
        controller.perform(.closeTab)
        controller.perform(.selectTab(0))
        try await wait { try await self.text().contains("a-text") }
        try await Task.sleep(for: .milliseconds(200))
        let shown = try await self.text()
        XCTAssertTrue(shown.contains("a-text"))
        XCTAssertEqual(controller.model.selected?.location.name, "a.md")
        XCTAssertEqual(controller.model.tabs.count, 2)
    }

    func testTheViewerComesBackAfterItsProcessEnded() async throws {
        _ = try await open("/w/a.md", "# A")
        let old = try XCTUnwrap(controller.page)
        old.webViewWebContentProcessDidTerminate(old.webView)
        XCTAssertFalse(controller.page === old)
        let tab = try XCTUnwrap(controller.model.selected)
        try await wait { tab.hasContent }
        // The same one again: it stays closed until the user asks for it.
        let second = try XCTUnwrap(controller.page)
        second.webViewWebContentProcessDidTerminate(second.webView)
        XCTAssertEqual(tab.problem, .unshowable)
        controller.select(tab)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(tab.hasContent)
        controller.perform(.refresh)
        try await wait { tab.hasContent && tab.problem == nil }
    }

    func testFindingInWhatIsFolded() async throws {
        let folded = "<details><summary>s</summary>\n\n<details><summary>t</summary>\n\nneedle\n\n</details>\n\n</details>"
        _ = try await open("/w/a.md", folded + "\n\n" + (0 ..< 60).map { "line \($0)" }.joined(separator: "\n\n") + "\n\nneedle end")
        controller.perform(.find)
        controller.find("needle")
        try await wait { controller.model.match.count == 2 }
        XCTAssertEqual(controller.model.match.index, 1, "the one in sight")
        controller.perform(.findStep(1))
        try await wait { controller.model.match.index == 0 }
        let open = try await js("return document.querySelectorAll('details[open]').length") as? Int
        XCTAssertEqual(open, 2)
    }

    /// The find bar lies on the document, which has to show around it.
    func testTheFindBarCoversOnlyItself() async throws {
        _ = try await open("/w/a.md", "# A")
        controller.perform(.find)
        let host = try XCTUnwrap(controller.window?.contentView?.subviews.first { $0 is DocumentFindHost })
        try await wait { host.bounds.width > 100 }
        try await Task.sleep(for: .milliseconds(100))
        let width = Int(host.bounds.width), height = Int(host.bounds.height)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        try XCTUnwrap(host.layer).render(in: context)
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        func alpha(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * width + x) * 4 + 3] }
        // The shadow may reach the corners.
        XCTAssertLessThan(alpha(1, 1), 10)
        XCTAssertLessThan(alpha(width - 2, height - 2), 10)
        XCTAssertEqual(alpha(width / 2, height / 2), 255)
    }

    func testThePathIsBelowTheDocument() async throws {
        _ = try await open("/home/me/docs/plan.md", "# Plan")
        let content = try XCTUnwrap(controller.window?.contentView)
        content.layoutSubtreeIfNeeded()
        let footer = try XCTUnwrap(content.subviews.first { $0 is NSHostingView<DocumentFooter> })
        let web = try XCTUnwrap(controller.page?.webView)
        XCTAssertEqual(footer.frame.minY, 0)
        XCTAssertEqual(footer.frame.width, content.bounds.width)
        XCTAssertEqual(web.frame.minY, footer.frame.maxY)
        XCTAssertGreaterThan(web.frame.height, 200)

        XCTAssertEqual(DocumentFooter.parts(of: "/home/me/docs/plan.md").folder, "~/docs/")
        XCTAssertEqual(DocumentFooter.parts(of: "/home/me/docs/plan.md").name, "plan.md")
        XCTAssertEqual(DocumentFooter.parts(of: "/plan.md").folder, "/")
    }

    func testLinksBetweenDocuments() async throws {
        await files.set((0 ..< 80).map { "## Part \($0)\n\ntext" }.joined(separator: "\n\n"), at: "/w/docs/b.md")
        _ = try await open("/w/a.md", "[b](docs/b.md#part-40)")
        _ = try await js("document.querySelector('a').click()")
        try await wait { controller.model.selected?.location == .file(hostID: "h", path: "/w/docs/b.md") }
        try await wait { try await y > 500 }
        let top = try await js("return document.getElementById('user-content-part-40').getBoundingClientRect().top") as? Double
        XCTAssertEqual(top ?? -1, 18, accuracy: 2)
        XCTAssertEqual(controller.model.tabs.count, 2)
    }

    func testProblems() async throws {
        let missing = try await open("/w/none.md")
        XCTAssertEqual(missing.problem, .notFound)
        XCTAssertFalse(missing.hasContent)
        await files.set("# there now", at: "/w/none.md")
        await controller.refresh(missing)
        XCTAssertNil(missing.problem)
        // The connection fails. The document stays.
        await files.fail(.offline)
        await controller.refresh(missing)
        XCTAssertEqual(missing.problem, .offline)
        let shown = try await self.text()
        XCTAssertTrue(shown.contains("there now"))
        await files.fail(nil)
        await controller.refresh(missing)
        XCTAssertNil(missing.problem)

        // The file is gone, and there is what the agent sent.
        await files.set("# as it was sent", at: "/v1/media/1")
        controller.open(.file(hostID: "h", path: "/w/gone.md"), fallback: .copy(url: "/v1/media/1", name: "gone.md"))
        try await wait { controller.model.selected?.hasContent == true }
        XCTAssertEqual(controller.model.selected?.location, .copy(url: "/v1/media/1", name: "gone.md"))
    }

    func testTheWebViewGoesAwayWithTheWindow() async throws {
        XCTAssertNil(controller.window)
        XCTAssertNil(controller.page)
        weak var webView: WKWebView?
        weak var page: DocumentPage?
        let tab = try await open("/w/a.md", "# A")
        let second = try await open("/w/b.md", "# B")
        webView = controller.page?.webView
        page = controller.page
        XCTAssertNotNil(webView)
        XCTAssertEqual(controller.model.title(of: tab), "a.md")
        controller.close(second)
        XCTAssertEqual(controller.model.selected?.id, tab.id)
        try await wait { try await text().contains("A") }
        controller.perform(.closeTab)
        XCTAssertNil(controller.window)
        XCTAssertTrue(controller.model.tabs.isEmpty)
        try await wait { webView == nil && page == nil }

        let again = try await open("/w/a.md")
        XCTAssertTrue(again.hasContent)
    }

    func testTheThemeFollows() async throws {
        _ = try await open("/w/a.md", "# A")
        let theme = ThemeRegistry()
        let values = theme.activePalette.documentTheme
        let used = try String(contentsOf: XCTUnwrap(Bundle.main.resourceURL).appendingPathComponent("DocumentViewer/viewer.css"), encoding: .utf8)
        let own = Set(used.matches(of: /--([a-z-]+):/).map { String($0.1) })
        for match in used.matches(of: /var\(--([a-z-]+)/) where !own.contains(String(match.1)) {
            XCTAssertNotNil(values[String(match.1)], "--\(match.1) has no value")
        }
        for scheme in ["dark", "light"] {
            _ = try await controller.page?.call("await nekox.setTheme(values)", ["values": ["scheme": scheme, "bg": scheme == "dark" ? "#010203" : "#FAFBFC"]])
            let color = try await js("return getComputedStyle(document.documentElement).backgroundColor") as? String
            XCTAssertEqual(color, scheme == "dark" ? "rgb(1, 2, 3)" : "rgb(250, 251, 252)")
        }
    }
}

/// Counts what is asked of it.
private final class LocalServer: @unchecked Sendable {
    let port: UInt16
    private let socket: Int32
    private let lock = NSLock()
    private var paths: [String] = []
    var requests: [String] { lock.withLock { paths } }

    init() throws {
        socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let socket = socket
        let isBound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, size) == 0 && listen(socket, 16) == 0 && getsockname(socket, $0, &size) == 0
            }
        }
        guard isBound else { throw POSIXError(.EADDRINUSE) }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(socket, nil, nil)
                guard client >= 0 else { return }
                var buffer = [UInt8](repeating: 0, count: 2048)
                let count = max(0, read(client, &buffer, buffer.count))
                let path = String(decoding: buffer.prefix(count), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? "?"
                self?.lock.withLock { self?.paths.append(path) }
                let reply = "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                _ = reply.withCString { write(client, $0, strlen($0)) }
                Darwin.close(client)
            }
        }
    }

    func stop() { shutdown(socket, SHUT_RDWR); Darwin.close(socket) }
}
