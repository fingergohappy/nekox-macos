import Carbon.HIToolbox
import Foundation
@testable import Nekox
import XCTest

final class TmuxLayoutAndKeymapTests: XCTestCase {
    func testParseJSONv2SideBySideLayoutAndNeighborNavigation() throws {
        let json = #"{"V":2,"L":{"t":"h","w":123,"h":44,"x":0,"y":0,"c":[{"t":"p","w":62,"h":44,"x":0,"y":0,"a":true,"i":1,"I":"%1"},{"t":"p","w":60,"h":44,"x":63,"y":0,"l":0,"i":2,"I":"%370"}]}}"#
        let parsed = try XCTUnwrap(TmuxLayoutParser.parse(json))

        XCTAssertEqual(parsed.windowWidth, 123)
        XCTAssertEqual(parsed.windowHeight, 44)
        XCTAssertEqual(parsed.activePaneID, "%1")
        XCTAssertEqual(parsed.paneIDs, ["%1", "%370"])

        guard case let .split(axis, ratio, first, second) = parsed.root else {
            return XCTFail("Expected horizontal split node")
        }
        XCTAssertEqual(axis, .horizontal)
        XCTAssertEqual(ratio, 62.0 / 122.0, accuracy: 0.01)
        XCTAssertEqual(first, .leaf("%1"))
        XCTAssertEqual(second, .leaf("%370"))

        XCTAssertEqual(TmuxLayoutParser.neighborPane(from: "%1", direction: .right, in: parsed), "%370")
        XCTAssertEqual(TmuxLayoutParser.neighborPane(from: "%370", direction: .left, in: parsed), "%1")
        XCTAssertNil(TmuxLayoutParser.neighborPane(from: "%1", direction: .left, in: parsed))
        XCTAssertNil(TmuxLayoutParser.neighborPane(from: "%1", direction: .up, in: parsed))

        let agg = TmuxLayoutParser.aggregateWindowSize(
            root: parsed.root,
            leafSizes: ["%1": (80, 40), "%370": (70, 40)]
        )
        XCTAssertEqual(agg?.columns, 151)
        XCTAssertEqual(agg?.rows, 40)

        // Partial leaf sizes must not produce a half-width window size.
        XCTAssertNil(TmuxLayoutParser.aggregateWindowSize(root: parsed.root, leafSizes: ["%1": (60, 40)]))
    }

    func testParseNestedClassicCompactLayout() throws {
        let classic = "b25d,123x44,0,0{62x44,0,0,1,60x44,63,0[60x22,63,0,2,60x21,63,23,3]}"
        let parsed = try XCTUnwrap(TmuxLayoutParser.parse(classic))

        XCTAssertEqual(parsed.windowWidth, 123)
        XCTAssertEqual(parsed.windowHeight, 44)
        XCTAssertEqual(parsed.paneIDs, ["%1", "%2", "%3"])

        XCTAssertEqual(TmuxLayoutParser.neighborPane(from: "%2", direction: .down, in: parsed), "%3")
        XCTAssertEqual(TmuxLayoutParser.neighborPane(from: "%3", direction: .up, in: parsed), "%2")
        XCTAssertEqual(TmuxLayoutParser.neighborPane(from: "%2", direction: .left, in: parsed), "%1")
        XCTAssertEqual(TmuxLayoutParser.neighborPane(from: "%3", direction: .left, in: parsed), "%1")
    }

    func testParseRealTmuxPrefixAndRootBindings() throws {
        let prefixKeys = """
        bind-key    -T prefix \\"      split-window
        bind-key    -T prefix \\%      split-window -h
        bind-key    -T prefix \\;      last-pane
        bind-key    -T prefix v       split-window -h -c "#{pane_current_path}"
        bind-key    -T prefix s       split-window -v -c "#{pane_current_path}"
        bind-key    -T prefix q       kill-pane
        bind-key    -T prefix z       resize-pane -Z
        bind-key -r -T prefix Left    select-pane -L
        bind-key -r -T prefix Right   select-pane -R
        bind-key    -T prefix c       new-window
        """

        let rootKeys = """
        bind-key  -T root DoubleClick1Pane  select-pane -t =
        bind-key  -T root M-Right           next-window
        bind-key  -T root M-1               select-window -t :=1
        bind-key  -T root C-Left            select-pane -L
        bind-key  -T root C-Right           select-pane -R
        bind-key  -T root C-M-v             split-window -h -c "#{pane_current_path}"
        bind-key  -T root C-M-s             split-window -v -c "#{pane_current_path}"
        bind-key  -T root C-M-q             kill-pane
        bind-key  -T root C-M-z             resize-pane -Z
        bind-key  -T root "C-M-;"           last-pane
        bind-key  -T root C-M-h             select-pane -L
        """

        let map = TmuxKeymap.parse(
            prefixRaw: "F8\n",
            prefix2Raw: "None\n",
            prefixKeysRaw: prefixKeys,
            rootKeysRaw: rootKeys
        )

        let f8Snap = KeyEventSnapshot(keyCode: UInt16(kVK_F8), modifierFlags: [])
        let f8Chord = try XCTUnwrap(TmuxKeyChord.from(snapshot: f8Snap))
        XCTAssertTrue(map.isPrefix(f8Chord))
        XCTAssertNil(map.prefix2)

        XCTAssertEqual(map.prefixBindings[TmuxKeyChord(key: .char("v"))]?.action, .rawCommand("split-window -h -c \"#{pane_current_path}\""))
        XCTAssertEqual(map.prefixBindings[TmuxKeyChord(key: .char("q"))]?.action, .rawCommand("kill-pane"))
        XCTAssertEqual(map.prefixBindings[TmuxKeyChord(key: .char("z"))]?.action, .rawCommand("resize-pane -Z"))
        XCTAssertEqual(map.prefixBindings[TmuxKeyChord(key: .left)]?.action, .selectPane(.left))
        XCTAssertEqual(map.prefixBindings[TmuxKeyChord(key: .right)]?.repeatable, true)
        XCTAssertEqual(map.prefixBindings[TmuxKeyChord(key: .char(";"))]?.action, .lastPane)

        // Root table: ignores mouse and plain Option-only bindings.
        XCTAssertNil(map.rootBindings[TmuxKeyChord(key: .right, option: true)])
        XCTAssertNil(map.rootBindings[TmuxKeyChord(key: .char("1"), option: true)])

        let ctrlLeft = try XCTUnwrap(TmuxKeyChord.from(snapshot: KeyEventSnapshot(keyCode: UInt16(kVK_LeftArrow), modifierFlags: [.control, .numericPad, .function])))
        XCTAssertEqual(map.rootBindings[ctrlLeft]?.action, .selectPane(.left))

        let ctrlAltV = try XCTUnwrap(TmuxKeyChord.from(snapshot: KeyEventSnapshot(keyCode: UInt16(kVK_ANSI_V), modifierFlags: [.control, .option], charactersIgnoringModifiers: "v")))
        XCTAssertEqual(map.rootBindings[ctrlAltV]?.action, .rawCommand("split-window -h -c \"#{pane_current_path}\""))

        XCTAssertEqual(map.rootBindings[TmuxKeyChord(key: .char(";"), control: true, option: true)]?.action, .lastPane)

        // Target injection
        XCTAssertEqual(
            TmuxKeymap.commandWithTarget("split-window -h -c \"#{pane_current_path}\"", paneID: "%1"),
            "split-window -t %1 -h -c \"#{pane_current_path}\""
        )
        XCTAssertEqual(TmuxKeymap.commandWithTarget("kill-pane", paneID: "%370"), "kill-pane -t %370")
        XCTAssertEqual(TmuxKeymap.commandWithTarget("resize-pane -Z", paneID: "%1"), "resize-pane -t %1 -Z")
        // In `break-pane`, `-t` is a destination window. The pane goes in `-s`.
        XCTAssertEqual(TmuxKeymap.commandWithTarget("break-pane", paneID: "%1"), "break-pane -s %1")
        XCTAssertEqual(TmuxKeymap.commandWithTarget("break-pane -t :9", paneID: "%1"), "break-pane -s %1 -t :9")
        XCTAssertEqual(TmuxKeymap.commandWithTarget("break-pane -s %2", paneID: "%1"), "break-pane -s %2")
        XCTAssertEqual(TmuxKeymap.movePaneCommand(paneID: "%1", besidePaneID: nil), "break-pane -d -s %1")
        XCTAssertEqual(TmuxKeymap.movePaneCommand(paneID: "%1", besidePaneID: "%4"), "join-pane -d -h -s %1 -t %4")
        XCTAssertNil(TmuxKeymap.movePaneCommand(paneID: "%1; kill-server", besidePaneID: nil))
        XCTAssertNil(TmuxKeymap.movePaneCommand(paneID: "%1", besidePaneID: "w1"))
    }

    func testSplitNodeStructureAndRatioTolerance() {
        let base = SplitNode<String>.split(axis: .horizontal, ratio: 62.0 / 122.0, first: .leaf("%1"), second: .leaf("%2"))
        let jitter = SplitNode<String>.split(axis: .horizontal, ratio: 62.0 / 123.0, first: .leaf("%1"), second: .leaf("%2"))
        let resized = SplitNode<String>.split(axis: .horizontal, ratio: 40.0 / 122.0, first: .leaf("%1"), second: .leaf("%2"))
        let rotated = SplitNode<String>.split(axis: .vertical, ratio: 62.0 / 122.0, first: .leaf("%1"), second: .leaf("%2"))
        let threePanes = SplitNode<String>.split(
            axis: .horizontal,
            ratio: 0.5,
            first: .leaf("%1"),
            second: .split(axis: .vertical, ratio: 0.5, first: .leaf("%2"), second: .leaf("%3"))
        )

        XCTAssertTrue(base.hasSameStructure(as: jitter))
        XCTAssertFalse(base.hasMateriallyDifferentRatios(from: jitter, tolerance: 0.03))

        XCTAssertTrue(base.hasSameStructure(as: resized))
        XCTAssertTrue(base.hasMateriallyDifferentRatios(from: resized, tolerance: 0.03))

        XCTAssertFalse(base.hasSameStructure(as: rotated))
        XCTAssertTrue(base.hasMateriallyDifferentRatios(from: rotated, tolerance: 0.03))

        XCTAssertFalse(base.hasSameStructure(as: threePanes))
        XCTAssertTrue(base.hasMateriallyDifferentRatios(from: threePanes, tolerance: 0.03))
    }

    func testPaneResizeCommandsMatchSplitGeometry() {
        let twoPane = SplitNode<String>.split(axis: .horizontal, ratio: 0.5, first: .leaf("%1"), second: .leaf("%370"))
        XCTAssertEqual(
            TmuxLayoutParser.paneResizeCommands(root: twoPane, leafSizes: ["%1": (58, 46), "%370": (57, 46)]),
            ["resize-pane -t %1 -x 58"]
        )
        // Partial leaf sizes must emit no resize commands.
        XCTAssertEqual(
            TmuxLayoutParser.paneResizeCommands(root: twoPane, leafSizes: ["%1": (58, 46)]),
            []
        )

        let threePane = SplitNode<String>.split(
            axis: .horizontal,
            ratio: 0.5,
            first: .leaf("%1"),
            second: .split(axis: .vertical, ratio: 0.5, first: .leaf("%2"), second: .leaf("%3"))
        )
        XCTAssertEqual(
            TmuxLayoutParser.paneResizeCommands(
                root: threePane,
                leafSizes: ["%1": (60, 40), "%2": (50, 20), "%3": (50, 19)]
            ),
            [
                "resize-pane -t %1 -x 60",
                "resize-pane -t %2 -y 20",
            ]
        )
    }

    func testTmuxKeyChordTerminalInputBytes() {
        XCTAssertEqual(TmuxKeyChord(key: .char("a"), control: true).terminalInputBytes(), Data([0x01]))
        XCTAssertEqual(TmuxKeyChord(key: .char("b"), control: true).terminalInputBytes(), Data([0x02]))
        XCTAssertEqual(TmuxKeyChord(key: .char("a"), option: true).terminalInputBytes(), Data([0x1B, 0x61]))
        XCTAssertEqual(TmuxKeyChord(key: .space).terminalInputBytes(), Data([0x20]))
        XCTAssertEqual(TmuxKeyChord(key: .space, control: true).terminalInputBytes(), Data([0x00]))
        XCTAssertEqual(TmuxKeyChord(key: .tab).terminalInputBytes(), Data([0x09]))
        XCTAssertEqual(TmuxKeyChord(key: .enter).terminalInputBytes(), Data([0x0D]))
        XCTAssertEqual(TmuxKeyChord(key: .escape).terminalInputBytes(), Data([0x1B]))
        XCTAssertEqual(TmuxKeyChord(key: .backspace).terminalInputBytes(), Data([0x7F]))
        XCTAssertNil(TmuxKeyChord(key: .function(1)).terminalInputBytes())
    }

    func testIsTmuxSplitCommandDetectsSplitWindowAndSplitw() {
        XCTAssertTrue(MainWindowController.isTmuxSplitCommand("split-window -h"))
        XCTAssertTrue(MainWindowController.isTmuxSplitCommand("splitw -v -c \"#{pane_current_path}\""))
        XCTAssertTrue(MainWindowController.isTmuxSplitCommand("display-message hi; split-window -h"))
        XCTAssertFalse(MainWindowController.isTmuxSplitCommand("select-pane -L"))
        XCTAssertFalse(MainWindowController.isTmuxSplitCommand("kill-pane"))
    }
}
