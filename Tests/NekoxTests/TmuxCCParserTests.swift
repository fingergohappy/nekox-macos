import Foundation
@testable import Nekox
import XCTest

final class TmuxCCParserTests: XCTestCase {
    func testCommandBlocksIncludingStartupHandshakeAndErrors() {
        var parser = TmuxCCParser()
        let stream = [
            // Optional DCS introducer emitted by -CC when attached to a tty
            "\u{1B}P1000p%begin 1700000001 1 0",
            "%end 1700000001 1 0",
            // Normal stdin command response with literal `%` lines inside body
            "%begin 1700000002 2 1",
            "%0 @0",
            "%end 1700000002 999 1", // mismatched number must stay in body
            "line-after-fake-end",
            "%end 1700000002 2 1",
            // Error response
            "%begin 1700000003 3 1",
            "can't find pane: %99",
            "%error 1700000003 3 1",
            "",
        ].joined(separator: "\n")

        let events = parser.feed(Data(stream.utf8))
        XCTAssertEqual(events.count, 3)

        guard case let .commandResponse(handshake) = events[0] else {
            return XCTFail("Expected handshake commandResponse, got \(events[0])")
        }
        XCTAssertFalse(handshake.isFromStdin)
        XCTAssertFalse(handshake.isError)
        XCTAssertEqual(handshake.body, Data())

        guard case let .commandResponse(ok) = events[1] else {
            return XCTFail("Expected ok commandResponse, got \(events[1])")
        }
        XCTAssertTrue(ok.isFromStdin)
        XCTAssertFalse(ok.isError)
        XCTAssertEqual(ok.text, "%0 @0\n%end 1700000002 999 1\nline-after-fake-end")

        guard case let .commandResponse(err) = events[2] else {
            return XCTFail("Expected error commandResponse, got \(events[2])")
        }
        XCTAssertTrue(err.isFromStdin)
        XCTAssertTrue(err.isError)
        XCTAssertEqual(err.text, "can't find pane: %99")
    }

    func testOutputOctalDecodingBackslashAndSplitUTF8Chinese() {
        var parser = TmuxCCParser()
        // "你好" UTF-8 bytes: E4 BD A0 E5 A5 BD
        let line = "%output %7 hi\\015\\012\\\\path\\040\\344\\275\\240\\345\\245\\275\\033[32mok\\033[0m\n"
        let rawBytes = Array(line.utf8)

        // Feed byte-by-byte / tiny chunks to split octal escapes and multi-byte UTF-8 across boundaries.
        var collected: [TmuxCCEvent] = []
        var idx = 0
        while idx < rawBytes.count {
            let step = (idx % 3 == 0) ? 1 : 2
            let end = min(idx + step, rawBytes.count)
            collected.append(contentsOf: parser.feed(Array(rawBytes[idx..<end])))
            idx = end
        }

        XCTAssertEqual(collected.count, 1)
        guard case let .output(paneID, data) = collected[0] else {
            return XCTFail("Expected .output event, got \(collected[0])")
        }
        XCTAssertEqual(paneID, "%7")
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "hi\r\n\\path 你好\u{1B}[32mok\u{1B}[0m")

        // Also test raw unescaped UTF-8 Chinese split across two chunks.
        let rawChinese = Array("%output %8 中文测试\n".utf8)
        let splitPoint = rawChinese.count / 2
        let part1 = parser.feed(Array(rawChinese[..<splitPoint]))
        let part2 = parser.feed(Array(rawChinese[splitPoint...]))
        XCTAssertTrue(part1.isEmpty)
        XCTAssertEqual(part2.count, 1)
        guard case let .output(pane2, data2) = part2[0] else {
            return XCTFail("Expected .output event for split UTF-8")
        }
        XCTAssertEqual(pane2, "%8")
        XCTAssertEqual(String(decoding: data2, as: UTF8.self), "中文测试")
    }

    func testExtendedOutputPreservesLeadingAndTrailingSpaces() {
        var parser = TmuxCCParser()
        // Includes future reserved field between age and " : ", plus leading/trailing spaces in payload.
        let input = "%extended-output %12 42 0 :   spaced\\015\\012  \n"
        let events = parser.feed(Data(input.utf8))
        XCTAssertEqual(events.count, 1)
        guard case let .extendedOutput(paneID, ageMs, data) = events[0] else {
            return XCTFail("Expected .extendedOutput, got \(events[0])")
        }
        XCTAssertEqual(paneID, "%12")
        XCTAssertEqual(ageMs, 42)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "  spaced\r\n  ")
    }

    func testPauseContinueWindowSessionLayoutAndExitEvents() {
        var parser = TmuxCCParser()
        let lines = [
            "%pause %3",
            "%continue %3",
            "%window-add @5",
            "%window-close @5",
            "%window-renamed @2 my custom win",
            "%unlinked-window-add @9",
            "%unlinked-window-close @9",
            "%unlinked-window-renamed @8 other win",
            "%layout-change @2 b25d,80x24,0,0,0 b25d,80x24,0,0,0 *",
            "%session-changed $1 dev work",
            "%sessions-changed",
            "%exit server exiting",
            "%exit",
            "",
        ].joined(separator: "\n")

        let events = parser.feed(Data(lines.utf8))
        XCTAssertEqual(events, [
            .pause(paneID: "%3"),
            .continue(paneID: "%3"),
            .windowAdd(windowID: "@5"),
            .windowClose(windowID: "@5"),
            .windowRenamed(windowID: "@2", name: "my custom win"),
            .unlinkedWindowAdd(windowID: "@9"),
            .unlinkedWindowClose(windowID: "@9"),
            .unlinkedWindowRenamed(windowID: "@8", name: "other win"),
            .layoutChange(windowID: "@2", layout: "b25d,80x24,0,0,0", visibleLayout: "b25d,80x24,0,0,0", flags: "*"),
            .sessionChanged(sessionID: "$1", name: "dev work"),
            .sessionsChanged,
            .exit(reason: "server exiting"),
            .exit(reason: nil),
        ])
    }

    func testEncodeSendKeysHexChunkingAndValidation() throws {
        XCTAssertEqual(try TmuxCCParser.encodeSendKeysHex(paneID: "%4", data: Data()), [])

        let small = try TmuxCCParser.encodeSendKeysHex(paneID: "%4", data: Data([0x61, 0x0D, 0xFF]))
        XCTAssertEqual(small, ["send-keys -H -t %4 61 0d ff"])

        let big = Data(repeating: 0x41, count: 300)
        let chunks = try TmuxCCParser.encodeSendKeysHex(paneID: "%12", data: big, maxChunkBytes: 128)
        XCTAssertEqual(chunks.count, 3)
        XCTAssertTrue(chunks[0].hasPrefix("send-keys -H -t %12 "))
        XCTAssertEqual(chunks[0].split(separator: " ").count, 4 + 128)
        XCTAssertEqual(chunks[1].split(separator: " ").count, 4 + 128)
        XCTAssertEqual(chunks[2].split(separator: " ").count, 4 + 44)

        for invalid in ["", "4", "%", "%4a", "%1;kill-server", "@1"] {
            XCTAssertThrowsError(try TmuxCCParser.encodeSendKeysHex(paneID: invalid, data: Data([0x0D])))
        }
    }

    func testFormatHydrationOutputDropsTrailingEmptyPaddingAndConvertsCRLF() {
        let raw = "prompt$ ls\nfile1\nfile2\r\n\n\n\n"
        let hydrated = TmuxCCParser.formatHydrationOutput(raw)
        XCTAssertEqual(String(decoding: hydrated, as: UTF8.self), "prompt$ ls\r\nfile1\r\nfile2")
        XCTAssertEqual(TmuxCCParser.formatHydrationOutput("\n\n\n"), Data())
    }

    func testFormatHydrationOutputRestoresCursorPositionAndVisibility() {
        // 5-row pane: 4 content rows + 1 trailing empty row (dropped=1, lastRow=3).
        // Cursor sits on row 2, column 4, visible -> move up 1 row, column 5, show cursor.
        let rawAbove = "line0\nline1\n> hi\nline3\n"
        let outAbove = TmuxCCParser.formatHydrationOutput(
            rawAbove,
            cursorX: 4,
            cursorY: 2,
            paneHeight: 5,
            cursorVisible: true
        )
        XCTAssertEqual(
            String(decoding: outAbove, as: UTF8.self),
            "line0\r\nline1\r\n> hi\r\nline3\u{1B}[1A\u{1B}[5G\u{1B}[?25h"
        )

        // 5-row pane: 2 content rows + 3 trailing empty rows (dropped=3, lastRow=1).
        // Cursor sits below last non-empty row on row 4, column 2, hidden -> 3 CRLFs, col 3, hide cursor.
        let rawBelow = "top\nmid\n\n\n"
        let outBelow = TmuxCCParser.formatHydrationOutput(
            rawBelow,
            cursorX: 2,
            cursorY: 4,
            paneHeight: 5,
            cursorVisible: false
        )
        XCTAssertEqual(
            String(decoding: outBelow, as: UTF8.self),
            "top\r\nmid\r\n\r\n\r\n\u{1B}[3G\u{1B}[?25l"
        )

        // Cursor already on last non-empty row (lastRow=1, cursorY=1).
        let outSame = TmuxCCParser.formatHydrationOutput(
            "top\n> \n\n",
            cursorX: 2,
            cursorY: 1,
            paneHeight: 4,
            cursorVisible: true
        )
        XCTAssertEqual(
            String(decoding: outSame, as: UTF8.self),
            "top\r\n> \u{1B}[3G\u{1B}[?25h"
        )
    }

    func testPassthroughUnwrapperUnwrapsKittyGraphicsAcrossChunkBoundaries() {
        var unwrapper = TmuxPassthroughUnwrapper()
        let wrapped = "\u{1B}Ptmux;\u{1B}\u{1B}_Ga=q,i=1;\u{1B}\u{1B}\\\u{1B}\\OK"
        let expected = "\u{1B}_Ga=q,i=1;\u{1B}\\OK"

        XCTAssertEqual(
            String(decoding: unwrapper.feed(Data(wrapped.utf8)), as: UTF8.self),
            expected
        )

        // Byte-by-byte chunking across \x1bPtmux;, \x1b\x1b, and \x1b\\
        var streaming = TmuxPassthroughUnwrapper()
        var out = Data()
        for byte in wrapped.utf8 {
            out.append(streaming.feed(Data([byte])))
        }
        XCTAssertEqual(String(decoding: out, as: UTF8.self), expected)

        // Normal ANSI and non-tmux DCS pass through untouched.
        let normalANSI = "\u{1B}[32mhi\u{1B}[0m"
        let otherDCS = "\u{1B}P+q544e\u{1B}\\"
        var passthroughCheck = TmuxPassthroughUnwrapper()
        XCTAssertEqual(
            String(decoding: passthroughCheck.feed(Data((normalANSI + otherDCS).utf8)), as: UTF8.self),
            normalANSI + otherDCS
        )
    }

    func testFormatAlternateScreenHydrationOutput() {
        let raw = "row1\nrow2\nrow3\nrow4\nextra_should_drop\n"
        let out = TmuxCCParser.formatAlternateScreenHydrationOutput(
            raw,
            cursorX: 7,
            cursorY: 2,
            paneHeight: 4,
            cursorVisible: true
        )
        XCTAssertEqual(
            String(decoding: out, as: UTF8.self),
            "\u{1B}[?1049h\u{1B}[0m\u{1B}[2J\u{1B}[Hrow1\r\nrow2\r\nrow3\r\nrow4\u{1B}[0m\u{1B}[3;8H\u{1B}[?25h"
        )

        let clamped = TmuxCCParser.formatAlternateScreenHydrationOutput(
            "a\nb\n",
            cursorX: 1,
            cursorY: 99,
            paneHeight: 2,
            cursorVisible: false
        )
        XCTAssertEqual(
            String(decoding: clamped, as: UTF8.self),
            "\u{1B}[?1049h\u{1B}[0m\u{1B}[2J\u{1B}[Ha\r\nb\u{1B}[0m\u{1B}[2;2H\u{1B}[?25l"
        )
    }

    func testStripTerminalQueryResponsesRemovesProbeRepliesOnly() {
        let da1 = Data("\u{1B}[?62;22;52c".utf8)
        XCTAssertEqual(TmuxCCParser.stripTerminalQueryResponses(da1), Data())

        let da2 = Data("\u{1B}[>1;10;0c".utf8)
        XCTAssertEqual(TmuxCCParser.stripTerminalQueryResponses(da2), Data())

        let osc11 = Data("\u{1B}]11;rgb:ffff/ffff/ffff\u{07}".utf8)
        XCTAssertEqual(TmuxCCParser.stripTerminalQueryResponses(osc11), Data())

        let osc10ST = Data("\u{1B}]10;rgb:0000/0000/0000\u{1B}\\".utf8)
        XCTAssertEqual(TmuxCCParser.stripTerminalQueryResponses(osc10ST), Data())

        let mixed = Data("ls\u{1B}[?62;22;52c\r".utf8)
        XCTAssertEqual(String(decoding: TmuxCCParser.stripTerminalQueryResponses(mixed), as: UTF8.self), "ls\r")

        let normalKeys = Data("你好\u{1B}[A\u{03}\r".utf8)
        XCTAssertEqual(TmuxCCParser.stripTerminalQueryResponses(normalKeys), normalKeys)

        // Stateful streaming filter strips split-chunk OSC 11 and DSR/DECRQM/Kitty replies
        var streamFilter = TerminalQueryResponseFilter()
        let chunk1 = Data("ok\u{1B}]11;rgb:".utf8)
        let chunk2 = Data("1111/2222/3333\u{07}!\u{1B}[12;34R\u{1B}[0n\u{1B}[?2026;2$y\u{1B}[?1u\r".utf8)
        var combined = Data()
        combined.append(streamFilter.feed(chunk1))
        combined.append(streamFilter.feed(chunk2))
        XCTAssertEqual(String(decoding: combined, as: UTF8.self), "ok!\r")

        // Verify DA3 and XTVERSION replies are stripped cleanly
        let dcsReplies = Data("\u{1B}P!|00000000\u{1B}\\\u{1B}P>|ghostty 1.0\u{1B}\\hi".utf8)
        XCTAssertEqual(String(decoding: TmuxCCParser.stripTerminalQueryResponses(dcsReplies), as: UTF8.self), "hi")
    }

    func testStandaloneEscapeAndTrailingEscapeArePreserved() {
        XCTAssertEqual(TmuxCCParser.stripTerminalQueryResponses(Data([0x1B])), Data([0x1B]))
        XCTAssertEqual(TmuxCCParser.stripTerminalQueryResponses(Data("abc\u{1B}".utf8)), Data("abc\u{1B}".utf8))

        var filter = TerminalQueryResponseFilter()
        XCTAssertEqual(filter.feed(Data([0x1B])), Data())
        XCTAssertTrue(filter.hasPending)
        XCTAssertEqual(filter.flushPending(), Data([0x1B]))
        XCTAssertFalse(filter.hasPending)

        // Standalone Esc followed immediately by another key emits both without needing flush
        XCTAssertEqual(filter.feed(Data([0x1B])), Data())
        XCTAssertEqual(filter.feed(Data("j".utf8)), Data([0x1B, 0x6A]))
        XCTAssertFalse(filter.hasPending)

        // reset() clears pending buffer cleanly
        XCTAssertEqual(filter.feed(Data([0x1B])), Data())
        XCTAssertTrue(filter.hasPending)
        filter.reset()
        XCTAssertFalse(filter.hasPending)
        XCTAssertEqual(filter.flushPending(), Data())
    }
}
