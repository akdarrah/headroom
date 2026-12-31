import XCTest
@testable import HeadroomCore

/// Every test runs in a throwaway home folder. Nothing here touches real files.
final class SafetyTests: XCTestCase {
    var home = ""
    let old = Date(timeIntervalSinceNow: -10 * 86400)

    override func setUpWithError() throws {
        let dir = NSTemporaryDirectory() + "headroom-test-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        home = try XCTUnwrap(canonical(dir))
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: home) }

    // MARK: Helpers

    @discardableResult func write(_ path: String, _ text: String = "data") throws -> String {
        let full = home + "/" + path
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: full, atomically: false, encoding: .utf8)
        return full
    }
    /// Makes a tree look ten days old.
    func age(_ path: String) {
        var all: [String] = []
        walk(home + "/" + path) { all.append(String(cString: $0.pointee.fts_path)); return true }
        for p in all { var t = [timeval(tv_sec: Int(old.timeIntervalSince1970), tv_usec: 0), timeval(tv_sec: Int(old.timeIntervalSince1970), tv_usec: 0)]; lutimes(p, &t) }
    }
    func git(_ dir: String, _ args: String...) throws {
        let out = HeadroomCore.run("git", ["-C", home + "/" + dir, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + args)
        XCTAssertEqual(out.status, 0, out.error)
    }
    func scanner(busy: [String] = [], reliable: Bool = true) -> Sweeper {
        var s = Sweeper(home: home, system: false)
        s.smallest = 0
        s.snapshot = { reliable ? Busy(paths: busy) : .broken }
        return s
    }
    final class Box: @unchecked Sendable { let lock = NSLock(); var items: [Item] = []; func add(_ i: Item) { lock.withLock { items.append(i) } } }
    func scan(_ s: Sweeper) async -> [Item] { let b = Box(); await s.scan { b.add($0) }; return b.items }
    func there(_ path: String) -> Bool { exists(home + "/" + path) }

    func rustProject(_ dir: String = "Developer/app") throws {
        try write(dir + "/Cargo.toml"); try write(dir + "/src/main.rs"); try write(dir + "/.gitignore", "target\n.env\n")
        try git(dir, "init", "-q", "-b", "main"); try git(dir, "add", "."); try git(dir, "commit", "-qm", "x")
        try write(dir + "/target/CACHEDIR.TAG"); try write(dir + "/target/debug/app")
    }
    func worktree(detached: Bool = false) throws {
        try rustProject()
        try git("Developer/app", "worktree", "add", "-q", detached ? "--detach" : "-b", detached ? "../tree" : "side", detached ? "HEAD" : "../tree")
    }

    // MARK: Build folders

    func testCleansBuildOutputAndKeepsSource() async throws {
        try rustProject(); age("Developer/app/target")
        let s = scanner(), items = await scan(s)
        XCTAssertEqual(items.count, 1)
        XCTAssertTrue(items[0].preselected)
        let done = await s.clean(items) { _ in }
        XCTAssertNil(done[0].problem)
        XCTAssertFalse(there("Developer/app/target"))
        XCTAssertTrue(there("Developer/app/src/main.rs"))
    }
    func testFolderNamedTargetWithoutProofIsIgnored() async throws {
        try write("Developer/app/target/novel.txt"); age("Developer")
        let items = await scan(scanner())
        XCTAssertTrue(items.isEmpty)
    }
    func testBuildFolderTrackedOrNotIgnoredIsBlocked() async throws {
        try rustProject()
        try git("Developer/app", "add", "-f", "target/debug/app"); age("Developer/app/target")
        var items = await scan(scanner())
        XCTAssertEqual(items.first?.blocked, "Holds files tracked by git")
        try git("Developer/app", "rm", "-q", "--cached", "target/debug/app"); try write("Developer/app/.gitignore", ""); age("Developer/app/target")
        items = await scan(scanner())
        XCTAssertEqual(items.first?.blocked, "Not ignored by git")
    }
    func testUsedTodayIsNotPreselected() async throws {
        try rustProject(); age("Developer/app/target")
        var t = [timeval(tv_sec: time(nil) - 7200, tv_usec: 0), timeval(tv_sec: time(nil) - 7200, tv_usec: 0)]
        utimes(home + "/Developer/app/target/debug/app", &t)
        let item = try await XCTUnwrapAsync(await scan(scanner()).first)
        XCTAssertNil(item.blocked); XCTAssertFalse(item.preselected)
    }

    // MARK: In use

    func testRecentBusyAndUnreliableAreKept() async throws {
        try rustProject()
        var items = await scan(scanner())
        XCTAssertEqual(items.first?.blocked, "Changed in the last hour")
        age("Developer/app/target")
        items = await scan(scanner(busy: [home + "/Developer/app/target/debug/app"]))
        XCTAssertEqual(items.first?.blocked, "In use")
        items = await scan(scanner(reliable: false))
        XCTAssertNotNil(items.first?.blocked)
    }
    func testBecomingBusyAfterTheScanStopsDeletion() async throws {
        try rustProject(); age("Developer/app/target")
        let items = await scan(scanner())
        let done = await scanner(busy: [home + "/Developer/app/target/debug/app"]).clean(items) { _ in }
        XCTAssertEqual(done[0].problem, "In use")
        try write("Developer/app/target/debug/new")
        let again = await scanner().clean(items) { _ in }
        XCTAssertEqual(again[0].problem, "Changed in the last hour")
        XCTAssertTrue(there("Developer/app/target/debug/app"))
    }
    func testUvKeepsOnlyBusyEntries() async throws {
        try write(".cache/uv/archive-v0/live/a"); try write(".cache/uv/archive-v0/dead/a"); age(".cache/uv")
        let s = scanner(busy: [home + "/.cache/uv/archive-v0/live/a"])
        _ = await s.clean(await scan(s)) { _ in }
        XCTAssertTrue(there(".cache/uv/archive-v0/live/a")); XCTAssertFalse(there(".cache/uv/archive-v0/dead"))
    }
    func testBusyMatchesWholeNamesAndCommands() {
        let b = Busy(paths: ["/a/foo-bar/x", "/a/foo/y", "/z"], commands: "node /q/_npx/1/bin")
        XCTAssertTrue(b.uses("/a/foo")); XCTAssertTrue(b.uses("/z")); XCTAssertTrue(b.uses("/q/_npx/1"))
        XCTAssertFalse(b.uses("/a/fo")); XCTAssertFalse(b.uses("/a/foo-b"))
    }
    func testRealSnapshotSeesOurOwnChild() throws {
        let file = try write("held")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/tail"); p.arguments = ["-f", "held"]
        p.currentDirectoryURL = URL(fileURLWithPath: home); p.standardOutput = FileHandle.nullDevice
        try p.run(); defer { p.terminate() }
        Thread.sleep(forTimeInterval: 0.5)
        let busy = Busy.snapshot(home: home)
        XCTAssertTrue(busy.reliable); XCTAssertTrue(busy.uses(file)); XCTAssertFalse(busy.uses(home + "/other"))
    }

    // MARK: Symlinks and roots

    func testSymlinksAreNeverFollowed() async throws {
        try write("Documents/precious.txt"); try write(".npm/_npx/1/a")
        try FileManager.default.createSymbolicLink(atPath: home + "/.npm/_npx/link", withDestinationPath: home + "/Documents")
        try FileManager.default.createSymbolicLink(atPath: home + "/.npm/_cacache", withDestinationPath: home + "/Documents")
        age(".npm/_npx")
        let s = scanner()
        _ = await s.clean(await scan(s)) { _ in }
        XCTAssertTrue(there("Documents/precious.txt")); XCTAssertFalse(there(".npm/_npx/1"))
        XCTAssertTrue(there(".npm/_npx"), "the cache folder itself stays")
    }
    func testRefusesPathsOutsideTheRoot() throws {
        try write("Developer/app/a"); try write(".npm/x")
        let s = scanner()
        for path in [home, home + "/Developer", home + "/.npm", "/", home + "/.npm/../Developer/app", "/usr/lib"] {
            XCTAssertFalse(s.isAllowed(path, below: home + "/.npm"), path)
        }
        XCTAssertTrue(s.isAllowed(home + "/.npm/x", below: home + "/.npm"))
        XCTAssertFalse(s.isAllowed(home + "/.npm", below: home))
        XCTAssertFalse(Sweeper.canHoldProjects(home, home: home)); XCTAssertFalse(Sweeper.canHoldProjects("/", home: home))
        XCTAssertFalse(Sweeper.canHoldProjects("/usr/local", home: home)); XCTAssertTrue(Sweeper.canHoldProjects(home + "/Developer", home: home))
    }

    // MARK: Worktrees

    func treeItem(_ items: [Item]) throws -> Item { try XCTUnwrap(items.first { $0.tool == .worktrees }) }

    func testCleanWorktreeIsRemovedAndBranchSurvives() async throws {
        try worktree(); try write("Developer/tree/new.txt"); try git("Developer/tree", "add", "."); try git("Developer/tree", "commit", "-qm", "work")
        try write("Developer/tree/.env"); age("Developer/tree")
        let s = scanner(), item = try treeItem(await scan(s))
        XCTAssertNil(item.blocked); XCTAssertFalse(item.preselected)
        XCTAssertTrue(item.warning?.contains("unpushed") == true); XCTAssertTrue(item.warning?.contains(".env") == true)
        let done = await s.clean([item]) { _ in }
        XCTAssertNil(done[0].problem); XCTAssertFalse(there("Developer/tree"))
        try git("Developer/app", "cat-file", "-e", "side:new.txt")
    }
    func testDirtyLockedAndDetachedWorktreesAreBlocked() async throws {
        try worktree(detached: true); try write("Developer/tree/new.txt"); age("Developer/tree")
        var item = try treeItem(await scan(scanner()))
        XCTAssertEqual(item.blocked, "1 uncommitted change")
        try git("Developer/tree", "add", "."); try git("Developer/tree", "commit", "-qm", "work"); age("Developer/tree")
        item = try treeItem(await scan(scanner()))
        XCTAssertEqual(item.blocked, "1 commit on no branch")
        try git("Developer/tree", "branch", "keep"); try git("Developer/app", "worktree", "lock", "../tree"); age("Developer/tree")
        item = try treeItem(await scan(scanner()))
        XCTAssertEqual(item.blocked, "Locked")
        XCTAssertTrue(there("Developer/tree/new.txt"))
    }
    func testWorktreeAndItsBuildFolderTogether() async throws {
        try worktree(); try write("Developer/tree/target/CACHEDIR.TAG"); try write("Developer/tree/target/big", String(repeating: "x", count: 100_000)); age("Developer/tree")
        let s = scanner(), items = await scan(s).filter { $0.location.hasPrefix(home + "/Developer/tree") }
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(totalSize(items), try treeItem(items).size, "nested folders count once")
        let done = await s.clean(items) { _ in }
        XCTAssertTrue(done.allSatisfy { $0.problem == nil }); XCTAssertFalse(there("Developer/tree"))
    }

    // MARK: Claude and emulators

    func testOnlyFinishedJobsLoseScratchFiles() async throws {
        for (id, state) in [("a", #"{"state":"done","inFlight":{"tasks":0}}"#), ("b", #"{"state":"working"}"#), ("c", #"{"state":"done","inFlight":{"tasks":2}}"#)] {
            try write(".claude/jobs/\(id)/state.json", state); try write(".claude/jobs/\(id)/tmp/x")
        }
        try write(".claude/projects/p/log.jsonl"); age(".claude")
        let s = scanner(), items = await scan(s)
        XCTAssertEqual(items.count, 1)
        _ = await s.clean(items) { _ in }
        XCTAssertFalse(there(".claude/jobs/a/tmp/x")); XCTAssertTrue(there(".claude/jobs/a/tmp"))
        XCTAssertTrue(there(".claude/jobs/b/tmp/x")); XCTAssertTrue(there(".claude/jobs/c/tmp/x")); XCTAssertTrue(there(".claude/projects/p/log.jsonl"))
    }
    func testKeepsNewestClaudeVersionsNumerically() async throws {
        for v in ["2.1.9", "2.1.10", "2.1.100", "bundles"] { try write(".local/share/claude/versions/" + v) }
        age(".local")
        let s = scanner()
        _ = await s.clean(await scan(s)) { _ in }
        XCTAssertFalse(there(".local/share/claude/versions/2.1.9"))
        for v in ["2.1.10", "2.1.100", "bundles"] { XCTAssertTrue(there(".local/share/claude/versions/" + v)) }
    }
    func testEmulatorLosesBothFiles() async throws {
        try write(".android/avd/q.avd/config.ini", "image.sysdir.1=system-images/android-36/g/arm/\n"); try write(".android/avd/q.ini")
        try write("Library/Android/sdk/system-images/android-36/g/arm/i"); try write("Library/Android/sdk/system-images/android-30/g/arm/i")
        age(".android"); age("Library")
        let s = scanner(), items = await scan(s)
        XCTAssertEqual(items.count, 2, "the image an emulator needs is not offered")
        _ = await s.clean(items) { _ in }
        XCTAssertFalse(there(".android/avd/q.avd")); XCTAssertFalse(there(".android/avd/q.ini"))
        XCTAssertTrue(there("Library/Android/sdk/system-images/android-36/g/arm/i"))
    }
    func testReadOnlyModuleCacheIsRemoved() async throws {
        try write("go/pkg/mod/m/f"); age("go"); chmod(home + "/go/pkg/mod/m", 0o555)
        let s = scanner(), done = await s.clean(await scan(s)) { _ in }
        XCTAssertNil(done.first?.problem); XCTAssertFalse(there("go/pkg/mod/m"))
    }
}

func XCTUnwrapAsync<T>(_ value: T?) async throws -> T { try XCTUnwrap(value) }
