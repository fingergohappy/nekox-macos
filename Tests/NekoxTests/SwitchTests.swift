import AppKit
@testable import Nekox
import XCTest

/// Voice and desktop control as the app starts them, with an Axon that writes down what it is asked.
@MainActor
final class SwitchTests: XCTestCase {
    /// Has no key for Gemini, so that no shortcut is taken from anyone.
    private final class Axon: @unchecked Sendable {
        let path: String
        private let folder: URL
        private let server: Int32
        private let lock = NSLock()
        private var log: [String] = []
        var asked: [String] { lock.withLock { log } }

        init() throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("nx-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            path = folder.appendingPathComponent("s").path
            server = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
            let isBound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            XCTAssertEqual(isBound, 0)
            XCTAssertEqual(Darwin.listen(server, 16), 0)
            DispatchQueue(label: "axon").async { [self] in
                while true {
                    let client = Darwin.accept(server, nil, nil)
                    guard client >= 0 else { return }
                    answer(client)
                }
            }
        }

        private func answer(_ client: Int32) {
            defer { Darwin.close(client) }
            var data = Data(), bytes = [UInt8](repeating: 0, count: 4096)
            while data.range(of: Data("\r\n\r\n".utf8)) == nil {
                let count = Darwin.read(client, &bytes, bytes.count)
                guard count > 0 else { return }
                data.append(contentsOf: bytes.prefix(count))
            }
            let path = String(decoding: data, as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? ""
            lock.withLock { log.append(path) }
            let body = path == "/v1/voice/config" ? #"{"geminiApiKey":"","geminiLiveModel":""}"# : "{}"
            let reply = Array("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
            _ = Darwin.write(client, reply, reply.count)
        }

        func close() {
            Darwin.shutdown(server, SHUT_RDWR)
            Darwin.close(server)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    func testNothingIsThereUntilItIsSwitchedOn() async throws {
        let axon = try Axon()
        defer { axon.close() }
        var config = NekoxConfig.defaults()
        config.hosts = []
        config.disableNotifications = true
        config.muteMobilePushWhenDesktopActive = false
        (config.axonSocketPath, config.axonURL) = (axon.path, "")
        let hotKeys = GlobalHotKey.lastID
        let controller = MainWindowController(config: config, hiddenStore: HiddenStore(fileURL: nil))
        defer { controller.shutdown() }
        var shown: [VoiceCoordinator] = []
        controller.onVoice = { shown.append($0) }
        func nothing(_ when: String, line: UInt = #line) async {
            controller.appState.onAxonConnected?()
            try? await Task.sleep(for: .milliseconds(300))
            XCTAssertNil(controller.voice, when, line: line)
            XCTAssertNil(controller.desktopCenter, when, line: line)
            XCTAssertEqual(shown.count, 0, when, line: line)
            XCTAssertEqual(GlobalHotKey.lastID, hotKeys, when, line: line)
            XCTAssertFalse(axon.asked.contains("/v1/voice/config"), when, line: line)
        }
        controller.applySwitches()
        await nothing("at the start")

        controller.loadSettings(initialTab: .voice)
        let settings = try XCTUnwrap(controller.windowsWithSecrets.first)
        settings.orderFrontRegardless()
        defer { settings.close() }
        await nothing("with the page of the voice")
        var other = config
        other.terminalFocusGlow.toggle()
        controller.applyConfigChange(previous: config, current: other, model: nil)
        await nothing("after another change")

        var on = other
        on.voice = true
        controller.applyConfigChange(previous: other, current: on, model: nil)
        await waitUntil("the question") { axon.asked.contains("/v1/voice/config") }
        XCTAssertEqual(shown.count, 1)
        XCTAssertTrue(shown.first === controller.voice)
        XCTAssertEqual(controller.voice?.isAvailable, false, "there is no key")
        XCTAssertNil(controller.desktopCenter)
        controller.applyConfigChange(previous: on, current: other, model: nil)
        controller.applyConfigChange(previous: other, current: on, model: nil)
        XCTAssertEqual(shown.count, 1, "there is one for the whole time")

        // Its page shows what the system allows.
        controller.loadSettings(initialTab: .desktop)
        await waitUntil("the page of desktop control") { controller.desktopCenter != nil }
        XCTAssertEqual(controller.desktopCenter?.control.isEnabled, false)
    }
}
