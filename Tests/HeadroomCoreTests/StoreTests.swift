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
}
