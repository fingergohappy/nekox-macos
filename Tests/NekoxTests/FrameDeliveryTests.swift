import Foundation
@testable import Nekox
import XCTest

/// What is sent again must certainly not have been sent. So each connection says when that is certain, and only then.
final class FrameDeliveryTests: XCTestCase {
    private func frame(_ size: Int = 1) -> AxonTermFrame { AxonTermFrame(streamID: 1, payload: .input(Data(repeating: 0x61, count: size))) }

    /// Nil if it was sent.
    private func isCertainlyNotSent(_ size: Int = 1, through transport: any AxonTermTransport) async -> Bool? {
        do {
            try await transport.send(frame(size))
            return nil
        } catch { return error is AxonFrameNotSent }
    }

    func testWithoutAConnectionNothingIsSent() async throws {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:9"))
        let all: [any AxonTermTransport] = [
            AxonUnixTermTransport(socketPath: "/nowhere"),
            AxonWebSocketTermTransport(baseURL: url, token: "", deviceID: ""),
            AxonQuicTermTransport(baseURL: url, quicAddr: "127.0.0.1:9", token: ""),
            AxonPreferQuicTermTransport(baseURL: url, quicAddr: "127.0.0.1:9", token: "", deviceID: ""),
        ]
        for transport in all {
            let isCertain = await isCertainlyNotSent(through: transport)
            XCTAssertEqual(isCertain, true, "\(type(of: transport))")
        }
    }

    /// Accepts one connection and reads nothing but the request.
    private func startServer() throws -> (path: String, end: @Sendable () -> Void) {
        let path = "/tmp/nx-\(UUID().uuidString.prefix(8)).sock", listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        XCTAssertEqual(withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, size) } }, 0)
        XCTAssertEqual(listen(listener, 1), 0)
        final class Peer: @unchecked Sendable { var socket: Int32 = -1; let isThere = DispatchSemaphore(value: 0) }
        let peer = Peer()
        DispatchQueue.global().async {
            peer.socket = accept(listener, nil, nil)
            var request = [UInt8](repeating: 0, count: 4096)
            _ = recv(peer.socket, &request, request.count, 0)
            let answer = Array("HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: axon-term\r\n\r\n".utf8)
            _ = Darwin.send(peer.socket, answer, answer.count, 0)
            peer.isThere.signal()
        }
        addTeardownBlock {
            close(listener)
            unlink(path)
        }
        return (path, {
            peer.isThere.wait()
            close(peer.socket)
        })
    }

    func testAConnectionThatIsGone() async throws {
        let server = try startServer(), transport = AxonUnixTermTransport(socketPath: server.path)
        try await transport.connect()
        server.end()
        let isCertain = await isCertainlyNotSent(through: transport)
        XCTAssertEqual(isCertain, true)
    }

    /// The host has the first half. Another frame would be taken for the second one, so there is none on this connection.
    func testAConnectionThatBreaksInTheMiddleOfAFrame() async throws {
        let server = try startServer(), transport = AxonUnixTermTransport(socketPath: server.path)
        try await transport.connect()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { server.end() }
        let isCertain = await isCertainlyNotSent(3_000_000, through: transport)
        XCTAssertEqual(isCertain, false)
        let isNextCertain = await isCertainlyNotSent(through: transport)
        XCTAssertEqual(isNextCertain, true)
    }
}
