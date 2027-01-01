import XCTest
@testable import Headroom
@testable import HeadroomCore

/// Ticking, rescanning and the confirmation text. Deletion itself is covered by SafetyTests.
@MainActor final class StoreTests: XCTestCase {
    func testTicksAndConfirmation() async throws {
        let base = SafetyTests(); try base.setUpWithError(); defer { base.tearDown() }
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "unchecked"); defaults.set(0, forKey: "warnBelow")
        defer { for key in ["unchecked", "warnBelow"] { defaults.removeObject(forKey: key) } }
        try base.worktree(); try base.write("Developer/tree/.env"); try base.write(".npm/_npx/1/a"); try base.write(".cache/whisper/m")
        for path in ["Developer/app/target", "Developer/tree", ".npm", ".cache"] { base.age(path) }

        let sweeper = base.scanner(), store = Store { sweeper }
        func settle() async throws {
            for _ in 0..<600 where store.phase != .ready { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(store.phase, .ready)
        }
        func item(_ tool: Tool) throws -> Item { try XCTUnwrap(store.items.first { $0.tool == tool }) }

        store.scan(); store.scan() // the second asks for another pass instead of being lost
        try await settle()
        XCTAssertEqual(Set(store.chosen.map(\.tool)), [.rust, .node])
        XCTAssertFalse(store.confirmation.contains("Review First"))

        store.select(try item(.node), false); store.select(try item(.worktrees), true); store.select(try item(.models), true)
        XCTAssertTrue(store.confirmation.contains("• tree: 1 unpushed commit (kept on its branch); also deletes .env"), store.confirmation)
        XCTAssertTrue(store.confirmation.contains("• Whisper models: "))
        XCTAssertEqual(store.chosenSize, totalSize([try item(.rust), try item(.worktrees), try item(.models)]))

        store.scan(); try await settle()
        XCTAssertEqual(store.chosen.map(\.tool), [.rust], "what the user turned off stays off; review items start unticked")
    }

    /// Runs the automatic path on a throwaway home that is passed in, never the real one.
    func testAutomaticCleaningWaitsItsTurnAndKeepsWhatTheUserTurnedOff() async throws {
        let base = SafetyTests(); try base.setUpWithError(); defer { base.tearDown() }
        let defaults = UserDefaults.standard, keys = ["unchecked", "warnBelow", "automatic", "lastAutomatic"]
        keys.forEach(defaults.removeObject); defaults.set(0, forKey: "warnBelow")
        defer { keys.forEach(defaults.removeObject) }
        try base.worktree(); try base.write(".npm/_npx/1/a"); try base.write(".cache/whisper/m")
        for path in ["Developer/app/target", "Developer/tree", ".npm", ".cache"] { base.age(path) }
        let sweeper = base.scanner()
        XCTAssertTrue(sweeper.home.contains("headroom-test-"))
        let store = Store { sweeper }
        func target() -> Bool { base.there("Developer/app/target") }

        store.isUnattended = { true }
        await store.cleanAutomatically()
        XCTAssertTrue(target(), "off until turned on"); XCTAssertNil(defaults.object(forKey: "lastAutomatic"))

        defaults.set("daily", forKey: "automatic")
        store.isUnattended = { false }
        await store.cleanAutomatically()
        XCTAssertTrue(target(), "waits while someone is using it")

        store.isUnattended = { true }; store.confirming = true
        await store.cleanAutomatically()
        XCTAssertTrue(target(), "waits while the delete question is open")
        store.confirming = false

        var asked = 0
        store.isUnattended = { asked += 1; return asked == 1 }
        await store.cleanAutomatically()
        XCTAssertTrue(target(), "stops when someone comes back during the scan")
        XCTAssertNil(defaults.object(forKey: "lastAutomatic"), "and tries again later")

        store.select(try XCTUnwrap(store.items.first { $0.tool == .node }), false)
        store.isUnattended = { true }
        await store.cleanAutomatically()
        XCTAssertFalse(target())
        XCTAssertTrue(base.there(".npm/_npx/1/a"), "turned off by the user")
        XCTAssertTrue(base.there("Developer/tree") && base.there(".cache/whisper/m"), "review items")
        XCTAssertEqual(store.history.map(\.automatic), [true])

        try base.write("Developer/app/target/CACHEDIR.TAG"); base.age("Developer/app/target")
        await store.cleanAutomatically()
        XCTAssertTrue(target(), "once a day")
    }

    func testTreemapFillsTheSpaceWithoutOverlap() {
        let rect = CGRect(x: 0, y: 0, width: 600, height: 300), frames = Treemap.layout([50, 1, 20, 20, 9, 0], in: rect)
        XCTAssertEqual(frames.reduce(0) { $0 + $1.width * $1.height }, 180_000, accuracy: 1)
        XCTAssertEqual(frames[0].width * frames[0].height, 90_000, accuracy: 1)
        for (i, a) in frames.enumerated() {
            XCTAssertTrue(rect.insetBy(dx: -0.01, dy: -0.01).contains(a) || a.isEmpty)
            for b in frames.dropFirst(i + 1) { XCTAssertTrue(a.insetBy(dx: 0.01, dy: 0.01).intersection(b).isEmpty || b.isEmpty) }
        }
    }

    func testPickingAFolderAndItsFileCountsOnceAndPutBackRestoresIt() async throws {
        let base = SafetyTests(); try base.setUpWithError(); defer { base.tearDown() }
        let file = base.home + "/Movies/trip/a.mov"
        try base.write("Movies/trip/a.mov", ""); try Data(repeating: 1, count: 6_000_000).write(to: URL(fileURLWithPath: file))
        let sweeper = base.scanner(), files = FilesStore { sweeper }
        func settle() async throws { for _ in 0..<200 where files.phase != .ready { try await Task.sleep(for: .milliseconds(20)) } }
        files.scan(); try await settle()
        files.here = base.home + "/Movies/trip"
        files.picked = [file, base.home + "/Movies/trip"]
        let size = try XCTUnwrap(files.map?.find(file)?.size)
        XCTAssertEqual(files.chosenSize, size)
        files.moveToTrash(); try await settle()
        XCTAssertFalse(base.there("Movies/trip")); XCTAssertEqual(files.moved.count, 1)
        XCTAssertEqual(files.here, base.home + "/Movies", "goes up to a folder still on the map")
        files.putBack(files.moved); try await settle()
        XCTAssertTrue(base.there("Movies/trip/a.mov")); XCTAssertNil(files.problem); XCTAssertNotNil(files.map?.find(file))
    }

    /// What the buttons on the Duplicates and Apps pages do, from picking to Put Back.
    func testTrashAndPutBackKeepEveryListRight() async throws {
        let base = SafetyTests(); try base.setUpWithError(); defer { base.tearDown() }
        let same = String(repeating: "x", count: 6_000_000), copies = ["Documents/talk.mov", "Desktop/talk copy.mov", "Downloads/talk.mov"]
        for path in copies { try base.write(path, same) }
        try base.write("Applications/Pad.app/Contents/Info.plist", "<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>com.acme.pad</string><key>CFBundleName</key><string>Pad</string></dict></plist>")
        try base.write("Library/Application Support/Pad/db")
        let sweeper = base.scanner(), files = FilesStore { sweeper }
        func settle() async throws {
            for _ in 0..<600 where files.phase != .ready { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(files.phase, .ready)
        }
        func left() -> Int { copies.filter(base.there).count }

        files.findApps(); try await settle()
        files.findDuplicates(); try await settle()
        let group = try XCTUnwrap(files.copies?.first); XCTAssertEqual(group.files.count, 3)
        files.picked = Set(group.files.map(\.path))
        files.moveToTrash(keepingOne: true); try await settle()
        XCTAssertEqual(left(), 3, "with every copy picked, none goes"); XCTAssertEqual(files.skipped.count, 3)
        files.picked = Set(group.files.dropFirst().map(\.path))
        files.moveToTrash(keepingOne: true); try await settle()
        XCTAssertEqual(left(), 1); XCTAssertEqual(files.copies?.count, 0); XCTAssertTrue(files.picked.isEmpty)
        files.putBack(files.moved); try await settle()
        XCTAssertEqual(left(), 3); XCTAssertNil(files.problem)
        files.findDuplicates(); try await settle()
        XCTAssertEqual(files.copies?.first?.files.count, 3)

        files.scan(); try await settle()
        XCTAssertNil(files.copies, "a new map needs a new comparison")

        files.picked = Set((files.apps ?? []).map(\.id)); files.uninstall(withFiles: true); try await settle()
        XCTAssertFalse(base.there("Applications/Pad.app") || base.there("Library/Application Support/Pad")); XCTAssertEqual(files.apps?.count, 0)
        XCTAssertNil(files.map?.find(base.home + "/Applications/Pad.app"))
        let moved = files.moved
        files.scan(); files.putBack(moved) // put back while a scan is running
        try await settle()
        XCTAssertEqual(files.apps?.map(\.name), ["Pad"]); XCTAssertTrue(base.there("Library/Application Support/Pad/db"))
    }
}
