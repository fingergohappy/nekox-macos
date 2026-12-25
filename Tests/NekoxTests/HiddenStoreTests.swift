import Foundation
@testable import Nekox
import XCTest

final class HiddenStoreTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nekox-hidden-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeItem(hostID: String = "linux", session: String = "backend", paneID: String = "%9", provider: AgentProvider = .claude) -> AgentItem {
        AgentItem(
            key: "\(hostID):\(paneID)",
            pane: PaneInfo(hostID: hostID, hostLabel: hostID, paneID: paneID, session: session),
            provider: provider,
            state: .idle,
            displayName: "win"
        )
    }

    func testMatchingPrecedenceAndToggle() {
        var store = HiddenStore()
        let item = makeItem()

        XCTAssertFalse(store.isItemHidden(item).hidden)

        XCTAssertTrue(store.toggleProvider("claude"))
        XCTAssertEqual(store.isItemHidden(item).reason, .provider)

        XCTAssertTrue(store.toggleHost("linux"))
        XCTAssertEqual(store.isItemHidden(item).reason, .host)

        XCTAssertTrue(store.toggleSession("linux:backend"))
        XCTAssertEqual(store.isItemHidden(item).reason, .session)

        XCTAssertTrue(store.togglePane("linux:%9"))
        XCTAssertEqual(store.isItemHidden(item).reason, .pane)

        XCTAssertEqual(store.count, 4)
        XCTAssertEqual(store.listRules().count, 4)

        XCTAssertFalse(store.togglePane("linux:%9"))
        XCTAssertEqual(store.isItemHidden(item).reason, .session)

        store.clearAll()
        XCTAssertEqual(store.count, 0)
        XCTAssertEqual(store.undoCount, 0)
    }

    func testUndoStackRestoresRulesInLIFOOrder() {
        var store = HiddenStore()
        XCTAssertTrue(store.addRule(.pane, value: "local:%1"))
        XCTAssertTrue(store.addRule(.session, value: "local:work"))
        // Duplicate add should not push another undo entry.
        XCTAssertFalse(store.addRule(.session, value: "local:work"))
        XCTAssertEqual(store.undoCount, 2)

        let first = store.undo()
        XCTAssertEqual(first, HiddenRule(kind: .session, value: "local:work"))
        XCTAssertFalse(store.isSessionHidden("local:work"))

        let second = store.undo()
        XCTAssertEqual(second, HiddenRule(kind: .pane, value: "local:%1"))
        XCTAssertEqual(store.count, 0)
        XCTAssertNil(store.undo())
    }

    func testGoJSONSchemaCompatibilityAndAtomicRoundTrip() throws {
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("nested/hidden.json")

        // Load Go-formatted JSON including unsorted duplicates and optional keys omitted.
        let goJSON = """
        {
          "panes": ["local:%2", "local:%1", "local:%2"],
          "sessions": ["linux:ops"],
          "hosts": ["mbp"],
          "providers": ["codex"],
          "collapsedHosts": ["mbp"],
          "collapsedSessions": ["linux:ops"],
          "pinned": ["local:%7"],
          "customNames": {
            "local:%7": "  Primary Dev  ",
            "empty": "   "
          }
        }
        """
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(goJSON.utf8).write(to: url)

        var store = try HiddenStore.load(from: url)
        XCTAssertEqual(store.data.panes, ["local:%1", "local:%2"])
        XCTAssertTrue(store.isHostHidden("mbp"))
        XCTAssertTrue(store.isSessionHidden("linux:ops"))
        XCTAssertTrue(store.isHostCollapsed("mbp"))
        XCTAssertTrue(store.isSessionCollapsed("linux:ops"))
        XCTAssertTrue(store.isPinned("local:%7"))
        XCTAssertEqual(store.customName(for: "local:%7"), "Primary Dev")
        XCTAssertNil(store.customName(for: "empty"))

        store.setCustomName("local:%7", for: "local:%7")
        store.setCustomName("  ", for: "local:%7")
        XCTAssertNil(store.customName(for: "local:%7"))

        store.setCustomName("主开发窗", for: "local:%9")
        try store.save()

        let reloaded = try HiddenStore.load(from: url)
        XCTAssertEqual(reloaded.customName(for: "local:%9"), "主开发窗")
        XCTAssertEqual(reloaded.data.panes, ["local:%1", "local:%2"])
        XCTAssertTrue(reloaded.isPinned("local:%7"))

        // Verify exact Go schema key names, auto-created parent directories, & omitempty behavior.
        let minimalURL = dir.appendingPathComponent("auto-created/minimal.json")
        var minimal = HiddenStore(fileURL: minimalURL)
        minimal.addRule(.pane, value: "local:%1")
        try minimal.save()
        let rawObj = try JSONSerialization.jsonObject(
            with: Data(contentsOf: minimalURL)
        ) as? [String: Any]
        XCTAssertNotNil(rawObj?["panes"])
        XCTAssertNotNil(rawObj?["sessions"])
        XCTAssertNotNil(rawObj?["hosts"])
        XCTAssertNotNil(rawObj?["providers"])
        XCTAssertNil(rawObj?["collapsedHosts"])
        XCTAssertNil(rawObj?["collapsedSessions"])
        XCTAssertNil(rawObj?["pinned"])
        XCTAssertNil(rawObj?["customNames"])
    }

    func testClearAllPreservesCollapsePinnedAndCustomNames() {
        var store = HiddenStore()
        store.addRule(.pane, value: "local:%1")
        XCTAssertTrue(store.toggleHostCollapsed("mbp"))
        XCTAssertTrue(store.toggleSessionCollapsed("linux:api"))
        XCTAssertTrue(store.togglePinned("local:%7"))
        store.setCustomName("Review", for: "local:%7")

        store.clearAll()

        XCTAssertEqual(store.count, 0)
        XCTAssertTrue(store.isHostCollapsed("mbp"))
        XCTAssertTrue(store.isSessionCollapsed("linux:api"))
        XCTAssertTrue(store.isPinned("local:%7"))
        XCTAssertEqual(store.customName(for: "local:%7"), "Review")

        store.collapseAllSessions(["local:a", "local:b", "local:a"])
        XCTAssertTrue(store.isSessionCollapsed("local:a"))
        XCTAssertTrue(store.hasAnyCollapsed)
        store.expandAll()
        XCTAssertFalse(store.hasAnyCollapsed)
    }

    func testDefaultHiddenPathRespectsXDG() {
        let url = HiddenStore.defaultHiddenPath(environment: ["XDG_CONFIG_HOME": "/tmp/xdg-test"])
        XCTAssertEqual(url.path, "/tmp/xdg-test/nekox/hidden.json")
    }

    func testCorruptedHiddenStoreRefusesOverwriteAndSaveIfDirtySkipsCleanStore() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nekox-hidden-safe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let corruptURL = dir.appendingPathComponent("corrupt.json")
        let broken = "{ not valid json"
        try Data(broken.utf8).write(to: corruptURL)

        let recovered = HiddenStore.loadOrRecover(from: corruptURL)
        XCTAssertNotNil(recovered.error)
        XCTAssertTrue(recovered.store.loadFailed)
        var corruptStore = recovered.store
        XCTAssertThrowsError(try corruptStore.save()) { error in
            guard case HiddenStoreError.refusingToOverwriteCorruptedFile = error else {
                XCTFail("expected refusingToOverwriteCorruptedFile, got \(error)")
                return
            }
        }
        XCTAssertEqual(try String(contentsOf: corruptURL, encoding: .utf8), broken)

        let cleanURL = dir.appendingPathComponent("clean.json")
        var cleanStore = HiddenStore(fileURL: cleanURL)
        XCTAssertFalse(cleanStore.isDirty)
        try cleanStore.saveIfDirty()
        XCTAssertFalse(FileManager.default.fileExists(atPath: cleanURL.path), "clean store must not write on saveIfDirty")

        cleanStore.addRule(.pane, value: "local:%1")
        XCTAssertTrue(cleanStore.isDirty)
        try cleanStore.saveIfDirty()
        XCTAssertFalse(cleanStore.isDirty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cleanURL.path))
    }

    // R9: save() must clear isDirty so a later saveIfDirty() does not overwrite external edits.
    func testSaveClearsIsDirtySoSubsequentSaveIfDirtyPreservesExternalEdits() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nekox-hidden-r9-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("hidden.json")
        var store = HiddenStore(fileURL: url)
        store.addRule(.pane, value: "local:%1")
        XCTAssertTrue(store.isDirty)
        try store.save()
        XCTAssertFalse(store.isDirty, "save() must clear isDirty after writing")

        // Simulate external edit after save().
        var external = try HiddenStore.load(from: url)
        external.addRule(.pane, value: "external:%9")
        try external.save()

        // Exiting app calls saveIfDirty(); must not overwrite external:%9.
        try store.saveIfDirty()
        let reloaded = try HiddenStore.load(from: url)
        XCTAssertTrue(reloaded.data.panes.contains("external:%9"), "saveIfDirty() must preserve external edits when store is clean after save()")
    }
}
