import Foundation
@testable import Nekox
import XCTest

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var recordedRequests: [URLRequest] = []
    private static let lock = NSLock()

    static func reset() {
        lock.withLock {
            handler = nil
            recordedRequests = []
        }
    }

    static func requests() -> [URLRequest] {
        lock.withLock { recordedRequests }
    }

    override class func canInit(with _: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let handler = Self.lock.withLock { () -> ((URLRequest) throws -> (HTTPURLResponse, Data))? in
            Self.recordedRequests.append(request)
            return Self.handler
        }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class SiliGoClientTests: XCTestCase {
    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
    }

    override func tearDown() {
        StubURLProtocol.reset()
        super.tearDown()
    }

    func testEmptyURLIsSilentNoOp() async throws {
        let session = makeMockSession()
        let config = NekoxConfig(siligodURL: "   ", siligodToken: "tok_secret")
        let client = SiliGoClient.fromConfig(config, environment: ["SILIGOD_TOKEN": "env_tok"], session: session)
        XCTAssertFalse(client.isConfigured)

        let boot = try await client.fetchBootstrap()
        XCTAssertNil(boot)
        try await client.renameSession(sessionID: "sess-1", newName: "renamed")
        XCTAssertTrue(StubURLProtocol.requests().isEmpty)

        // Missing token also disables requests cleanly.
        let noTokenClient = SiliGoClient.fromConfig(
            NekoxConfig(siligodURL: "http://127.0.0.1:8787", siligodToken: ""),
            environment: [:],
            session: session
        )
        XCTAssertFalse(noTokenClient.isConfigured)
        let noTokenBoot = try await noTokenClient.fetchBootstrap()
        XCTAssertNil(noTokenBoot)
        try await noTokenClient.renameSession(sessionID: "sess-1", newName: "renamed")
        XCTAssertTrue(StubURLProtocol.requests().isEmpty)
    }

    func testRequestConstructionAndPathEscaping() throws {
        let client = SiliGoClient(baseURL: "http://127.0.0.1:8787///", token: "tok_abc")
        XCTAssertTrue(client.isConfigured)

        let bootReq = try client.makeBootstrapRequest()
        XCTAssertEqual(bootReq.httpMethod, "GET")
        XCTAssertEqual(bootReq.url?.absoluteString, "http://127.0.0.1:8787/v1/bootstrap")
        XCTAssertEqual(bootReq.value(forHTTPHeaderField: "Authorization"), "Bearer tok_abc")

        let renameReq = try client.makeRenameRequest(sessionID: "team/sess 1%x", newName: "  新标题  ")
        XCTAssertEqual(renameReq.httpMethod, "PATCH")
        XCTAssertEqual(
            renameReq.url?.absoluteString,
            "http://127.0.0.1:8787/v1/sessions/team%2Fsess%201%25x"
        )
        XCTAssertEqual(renameReq.value(forHTTPHeaderField: "Authorization"), "Bearer tok_abc")
        XCTAssertEqual(renameReq.value(forHTTPHeaderField: "Content-Type"), "application/json")

        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(renameReq.httpBody)) as? [String: String]
        XCTAssertEqual(body?["shortTitle"], "新标题")
        XCTAssertEqual(body?["title"], "新标题")

        XCTAssertThrowsError(try client.makeRenameRequest(sessionID: "s1", newName: "   ")) { error in
            XCTAssertEqual(error as? SiliGoClientError, .emptyName)
        }
    }

    func testFetchBootstrapAndRenameSessionAgainstMockProtocol() async throws {
        let session = makeMockSession()
        let client = SiliGoClient(baseURL: "http://127.0.0.1:9999", token: "tok_test", session: session)

        StubURLProtocol.handler = { req in
            let response = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            if req.httpMethod == "GET" {
                let json = """
                {
                  "machines": [{"id": "m-1", "name": "studio.local"}],
                  "sessions": [
                    {
                      "id": "s-1",
                      "machineId": "m-1",
                      "paneId": "%10",
                      "cwd": "/tmp/app",
                      "shortTitle": "鉴权重构",
                      "attached": true
                    },
                    {
                      "id": "s-2",
                      "machineId": "m-1",
                      "paneId": "%11"
                    }
                  ]
                }
                """
                return (response, Data(json.utf8))
            }
            return (response, Data("{}".utf8))
        }

        let fetchedBoot = try await client.fetchBootstrap()
        let boot = try XCTUnwrap(fetchedBoot)
        XCTAssertEqual(boot.machines, [SiliGoMachine(id: "m-1", name: "studio.local")])
        XCTAssertEqual(boot.sessions.count, 2)
        XCTAssertEqual(boot.sessions[0].shortTitle, "鉴权重构")
        XCTAssertTrue(boot.sessions[0].attached)
        // Omitted optional fields decode safely to empty/false defaults.
        XCTAssertEqual(boot.sessions[1].shortTitle, "")
        XCTAssertFalse(boot.sessions[1].attached)

        try await client.renameSession(sessionID: "s-1", newName: "网关评审")
        XCTAssertEqual(StubURLProtocol.requests().count, 2)

        // HTTP error propagation
        StubURLProtocol.handler = { req in
            let response = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }
        do {
            _ = try await client.fetchBootstrap()
            XCTFail("Expected 401 error")
        } catch let error as SiliGoClientError {
            XCTAssertEqual(error, .httpError(operation: "bootstrap", statusCode: 401))
        }
    }

    @MainActor
    func testResolveMatchesShouldUseSyncedNameAndAppStatePrecedence() {
        let hostExplicit = HostConfig(id: "box-a", label: "alpha", ssh: "alpha", siligoMachineID: "mach-x")
        let hostAlias = HostConfig(id: "studio", label: "studio", local: true)
        let hostFingerprint = HostConfig(id: "remote-fp", label: "unknown", ssh: "unknown")

        let items = [
            AgentItem(
                key: "box-a:%1",
                pane: PaneInfo(hostID: "box-a", paneID: "%1", windowName: "codex-impl", cwd: "/srv/api"),
                provider: .codex,
                state: .running,
                displayName: "codex-impl",
                dirName: "api"
            ),
            AgentItem(
                key: "studio:%2",
                pane: PaneInfo(hostID: "studio", paneID: "%2", windowName: "claude", cwd: "/srv/web"),
                provider: .claude,
                state: .waiting,
                displayName: "claude",
                dirName: "web"
            ),
            AgentItem(
                key: "remote-fp:%9",
                pane: PaneInfo(hostID: "remote-fp", paneID: "%9", windowName: "feature-branch", cwd: "/srv/worker/"),
                provider: .claude,
                state: .idle,
                displayName: "feature-branch",
                dirName: "worker"
            ),
        ]

        let boot = SiliGoBootstrap(
            machines: [
                SiliGoMachine(id: "mach-x", name: "custom-node"),
                SiliGoMachine(id: "m-studio", name: "studio.local"),
                SiliGoMachine(id: "m-fp", name: "mystery-host"),
            ],
            sessions: [
                SiliGoSession(id: "sx", machineID: "mach-x", paneID: "%1", cwd: "/srv/api", shortTitle: "支付迁移", attached: false),
                SiliGoSession(id: "ss", machineID: "m-studio", paneID: "%2", cwd: "/srv/web", shortTitle: "web", attached: true),
                SiliGoSession(id: "sf", machineID: "m-fp", paneID: "%9", cwd: "/srv/worker", shortTitle: "worker", attached: true),
            ]
        )

        let matches = SiliGoClient.resolveMatches(
            hosts: [hostExplicit, hostAlias, hostFingerprint],
            items: items,
            bootstrap: boot
        )
        XCTAssertEqual(matches["box-a:%1"]?.sessionID, "sx")
        XCTAssertEqual(matches["studio:%2"]?.sessionID, "ss")
        XCTAssertEqual(matches["remote-fp:%9"]?.sessionID, "sf")

        // Explicit custom title overrides descriptive tmux window name.
        XCTAssertTrue(SiliGoClient.shouldUseSyncedName(matches["box-a:%1"]!, for: items[0]))
        // Dir-basename replaces generic window name on attached session.
        XCTAssertTrue(SiliGoClient.shouldUseSyncedName(matches["studio:%2"]!, for: items[1]))
        // Dir-basename does NOT override descriptive tmux window name.
        XCTAssertFalse(SiliGoClient.shouldUseSyncedName(matches["remote-fp:%9"]!, for: items[2]))

        // Verify AppState precedence: hiddenStore.customName > SiliGo > item.displayName.
        let state = AppState(config: NekoxConfig(hosts: [hostExplicit, hostAlias, hostFingerprint]))
        state.snapshots = [HostSnapshot(host: hostExplicit, online: true, items: [items[0]])]
        state.updateSiliGoMatches(matches)
        XCTAssertEqual(state.resolvedDisplayName(for: items[0]), "支付迁移")

        state.hiddenStore.setCustomName("本地手改名", for: "box-a:%1")
        XCTAssertEqual(state.resolvedDisplayName(for: items[0]), "本地手改名")
    }
}
