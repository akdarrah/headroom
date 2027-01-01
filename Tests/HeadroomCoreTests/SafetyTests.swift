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

    func testShortAndLongTempPathsMatch() {
        let b = Busy(paths: ["/tmp/a/sock", "/private/var/folders/x/y"], commands: "app --data-dir=/tmp/b")
        for path in ["/private/tmp/a", "/var/folders/x", "/private/var/folders/x/y", "/private/tmp/b", "/tmp/b"] { XCTAssertTrue(b.uses(path), path) }
        XCTAssertFalse(b.uses("/private/tmp/c"))
    }
    func testTemporaryFilesCountFromArrivalAndKeepSockets() throws {
        try write("Documents/set/only-copy"); age("Documents"); try write("tmp/x")
        try FileManager.default.moveItem(atPath: home + "/Documents/set", toPath: home + "/tmp/set")
        var item = Item(.temp, "t", "", .safe, root: home + "/tmp", candidates: [home + "/tmp/set"])
        item.isTemporary = true; item.idle = 3 * 86400
        XCTAssertEqual(scanner().measure(item, busy: Busy(paths: [])).blocked, "Changed in the last three days")
        var later = scanner(); later.now = { Date().addingTimeInterval(4 * 86400) }
        XCTAssertNil(later.measure(item, busy: Busy(paths: [])).blocked)
        var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
        FileManager.default.changeCurrentDirectoryPath(home + "/tmp/set") // socket paths are short, so bind a relative one
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array("s".utf8)) }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0); defer { close(fd); FileManager.default.changeCurrentDirectoryPath("/") }
        XCTAssertEqual(withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }, 0)
        XCTAssertEqual(later.measure(item, busy: Busy(paths: [])).blocked, "In use")
    }
    func testProgramRunningInAProjectKeepsItsBuildFolders() async throws {
        try rustProject(); age("Developer/app/target")
        var s = scanner(); let folder = home + "/Developer/app"
        s.snapshot = { Busy(paths: [], folders: [folder]) }
        let items = await scan(s)
        XCTAssertEqual(items.first?.blocked, "A program is running in this project")
    }
    func testKeepsEditorHistoryBrowserProfilesAndTokens() async throws {
        for path in ["Library/Caches/JetBrains/IDEA/LocalHistory/a", "Library/Caches/Google/AndroidStudio1/LocalHistory/a", "Library/Caches/Google/Chrome/a",
                     "Library/Caches/ms-playwright/mcp-chrome/Cookies", "Library/Caches/ms-playwright/chromium-1/a", "Library/Caches/pypoetry/cache/a", "Library/Caches/pypoetry/virtualenvs/v/a",
                     "Library/Caches/Unknown/Cookies", ".cache/lm-studio/conversations/a", ".cache/lm-studio/models/a", ".cache/huggingface/token", ".cache/huggingface/hub/a"] { try write(path) }
        age("Library"); age(".cache")
        let s = scanner(), items = await scan(s)
        XCTAssertEqual(Set(items.map(\.id)).count, items.count, "rows sharing an ID are ticked together")
        XCTAssertFalse(items.contains { $0.preselected && $0.candidates.contains { $0.contains("JetBrains") || $0.contains("Studio") } })
        _ = await s.clean(items.filter { $0.preselected || $0.tool == .models }) { _ in }
        for path in ["Library/Caches/JetBrains/IDEA/LocalHistory/a", "Library/Caches/Google/AndroidStudio1/LocalHistory/a", "Library/Caches/ms-playwright/mcp-chrome/Cookies", ".cache/huggingface/token",
                     "Library/Caches/pypoetry/virtualenvs/v/a", "Library/Caches/Unknown/Cookies", ".cache/lm-studio/conversations/a"] { XCTAssertTrue(there(path), path) }
        XCTAssertFalse(there("Library/Caches/Google/Chrome/a")); XCTAssertFalse(there(".cache/huggingface/hub/a"))
    }
    func testOnlyIgnoredLogsAreOffered() async throws {
        try rustProject(); try write("Developer/app/.gitignore", "target\nlogs/junk.log\n")
        for name in ["junk", "tracked", "loose"] { try write("Developer/app/logs/\(name).log", String(repeating: "x", count: 1_100_000)) }
        try git("Developer/app", "add", "logs/tracked.log"); age("Developer/app/logs"); age("Developer/app/target")
        let s = scanner()
        _ = await s.clean(await scan(s)) { _ in }
        XCTAssertFalse(there("Developer/app/logs/junk.log")); XCTAssertTrue(there("Developer/app/logs/tracked.log")); XCTAssertTrue(there("Developer/app/logs/loose.log"))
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
        try write("Developer/tree/.env"); try write("Developer/tree/target/CACHEDIR.TAG"); age("Developer/tree")
        let s = scanner(), item = try treeItem(await scan(s))
        XCTAssertNil(item.blocked); XCTAssertFalse(item.preselected)
        XCTAssertTrue(item.warning?.contains("unpushed") == true); XCTAssertTrue(item.warning?.hasSuffix("also deletes .env") == true, "build output is not worth naming")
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
    func testWorktreeWorkThatGitHidesIsBlocked() async throws {
        try worktree(); try git("Developer/app", "config", "status.showUntrackedFiles", "no")
        try write("Developer/tree/new.txt"); age("Developer/tree")
        var item = try treeItem(await scan(scanner()))
        XCTAssertEqual(item.blocked, "1 uncommitted change")
        try FileManager.default.removeItem(atPath: home + "/Developer/tree/new.txt")
        try git("Developer/tree", "update-index", "--skip-worktree", "Cargo.toml"); try write("Developer/tree/Cargo.toml", "edited"); age("Developer/tree")
        item = try treeItem(await scan(scanner()))
        XCTAssertEqual(item.blocked, "Has files git was told not to check")
    }
    func testWorktreeNamesIgnoredFilesAndKeepsSigningPasswords() async throws {
        try worktree(); try write("Developer/tree/.gitignore", "target\ntmp\n.godot\n"); try git("Developer/tree", "commit", "-qam", "ignore")
        try write("Developer/tree/tmp/notes.md"); try write("Developer/tree/target/notes"); age("Developer/tree")
        var item = try treeItem(await scan(scanner()))
        XCTAssertTrue(item.warning?.hasSuffix("also deletes target/, tmp/") == true, item.warning ?? "")
        try write("Developer/tree/.godot/export_credentials.cfg"); age("Developer/tree")
        item = try treeItem(await scan(scanner()))
        XCTAssertEqual(item.blocked, "Holds Godot signing passwords")
    }
    func testDeletesOnlyWhatTheScanShowed() async throws {
        try write(".npm/_npx/busy/a"); try write(".npm/_npx/idle/a"); age(".npm")
        let items = await scan(scanner(busy: [home + "/.npm/_npx/busy/a"]))
        _ = await scanner().clean(items) { _ in }
        XCTAssertTrue(there(".npm/_npx/busy/a")); XCTAssertFalse(there(".npm/_npx/idle"))
    }
    func testFutureDatesCountAsRecent() async throws {
        try write(".npm/_npx/1/a"); age(".npm")
        var t = [timeval(tv_sec: time(nil) + 86400, tv_usec: 0), timeval(tv_sec: time(nil) + 86400, tv_usec: 0)]
        utimes(home + "/.npm/_npx/1/a", &t)
        let items = await scan(scanner())
        XCTAssertEqual(items.first?.blocked, "Changed in the last hour")
    }
    func testWorktreeHoldingAnotherCheckoutIsBlocked() async throws {
        try worktree(); try write("Developer/tree/target/inner/file"); try git("Developer/tree/target/inner", "init", "-q"); age("Developer/tree")
        let item = try treeItem(await scan(scanner()))
        XCTAssertEqual(item.blocked, "Holds another git checkout")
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
        try write(".claude/projects/p/log.jsonl"); try write(".claude/jobs/a/tmp/repo/.git/HEAD"); try write(".claude/jobs/a/tmp/repo/work"); age(".claude")
        let s = scanner(), items = await scan(s)
        XCTAssertEqual(items.count, 1)
        try write(".claude/jobs/a/state.json", #"{"state":"working"}"#)
        let resumed = await s.clean(items) { _ in }
        XCTAssertEqual(resumed[0].problem, "The job is running again")
        try write(".claude/jobs/a/state.json", #"{"state":"done","inFlight":{"tasks":0}}"#)
        _ = await s.clean(items) { _ in }
        XCTAssertTrue(there(".claude/jobs/a/tmp/repo/work"))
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
    /// Creates its own simulator and deletes only that. Run with HEADROOM_TEST_SIMULATOR=1.
    func testDeletesOnlyTheChosenSimulator() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HEADROOM_TEST_SIMULATOR"] == "1")
        let made = HeadroomCore.run("xcrun", ["simctl", "create", "Headroom Test", "com.apple.CoreSimulator.SimDeviceType.iPhone-17"])
        let udid = made.text.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(made.status, 0, made.error)
        let before = try XCTUnwrap(Machines.simulators()).map(\.udid)
        let s = scanner(), item = s.measure(try XCTUnwrap(Machines.items(home: home).first { $0.action == .simulator(udid: udid) }), busy: Busy(paths: []))
        XCTAssertNil(item.blocked); XCTAssertFalse(item.preselected)
        XCTAssertEqual(s.measure(item, busy: Busy(paths: [])).size, item.size, "measuring twice must not double the size")
        let done = await s.clean([item]) { _ in }
        XCTAssertNil(done[0].problem)
        XCTAssertEqual(Set(try XCTUnwrap(Machines.simulators()).map(\.udid)), Set(before).subtracting([udid]))
    }
    func testReadOnlyModuleCacheIsRemoved() async throws {
        try write("go/pkg/mod/m/f"); age("go"); chmod(home + "/go/pkg/mod/m", 0o555)
        let s = scanner(), done = await s.clean(await scan(s)) { _ in }
        XCTAssertNil(done.first?.problem); XCTAssertFalse(there("go/pkg/mod/m"))
    }
}

func XCTUnwrapAsync<T>(_ value: T?) async throws -> T { try XCTUnwrap(value) }

/// What the newer rules offer, and what they must leave out.
final class MoreRulesTests: XCTestCase {
    let base = SafetyTests()
    override func setUpWithError() throws { try base.setUpWithError() }
    override func tearDown() { base.tearDown() }

    func testOldLanguageVersionsKeepNewestDefaultAndAskedFor() async throws {
        for v in ["v18.1.0", "v20.2.0", "v22.3.0", "v24.0.0"] { try base.write(".nvm/versions/node/\(v)/bin/node") }
        try base.write(".nvm/alias/default", "20\n"); try base.write("Developer/shop/.nvmrc", "v22\n")
        for v in ["3.1.0", "3.2.0", "3.3.0"] { try base.write(".rbenv/versions/\(v)/bin/ruby") }
        try base.write("Developer/mono/api/.tool-versions", "ruby 3.1.0\n")
        for t in ["nightly-aarch64-apple-darwin", "stable-aarch64-apple-darwin", "1.70-aarch64-apple-darwin"] { try base.write(".rustup/toolchains/\(t)/bin/rustc") }
        try base.write(".rustup/settings.toml", "default_toolchain = \"nightly-aarch64-apple-darwin\"")
        for dir in [".nvm", ".rbenv", ".rustup"] { base.age(dir) }
        let items = await base.scan(base.scanner())
        XCTAssertEqual(Set(items.map(\.title)), ["Node.js 18.1.0", "Ruby 3.2.0", "Rust 1.70-aarch64-apple-darwin"])
        XCTAssertTrue(items.allSatisfy { $0.tier == .review && !$0.preselected && !$0.unattended })
    }

    func testArchivesBackupsAndCachesLandInTheRightTier() async throws {
        try base.write("Library/Developer/Xcode/Archives/2026-01-01/App 1.xcarchive/Info.plist"); try base.write("Library/Application Support/MobileSync/Backup/abc/Manifest.db")
        try base.write(".m2/repository/a/b.jar"); try base.write(".m2/settings.xml"); try base.write(".nuget/packages/a/b"); try base.write(".ivy2/cache/x"); try base.write(".ivy2/.credentials")
        try base.write("Developer/web/package.json"); try base.write("Developer/web/.svelte-kit/out"); try base.write("Developer/ex/_build/out")
        for dir in ["Library", ".m2", ".nuget", ".ivy2", "Developer"] { base.age(dir) }
        let items = await base.scan(base.scanner()), tiers = Dictionary(uniqueKeysWithValues: items.map { ($0.title, $0.tier) })
        XCTAssertEqual(tiers, ["Archive: App 1": .review, "abc": .review, "Maven packages": .review, "Ivy cache": .review, "NuGet packages": .review, "web/.svelte-kit": .safe])
        _ = await base.scanner().clean(items) { _ in }
        XCTAssertTrue(base.there(".m2/settings.xml") && base.there(".ivy2/.credentials") && base.there("Developer/ex/_build/out"))
        XCTAssertFalse(base.there(".m2/repository/a") || base.there("Developer/web/.svelte-kit"))
    }

    func testUnclearVersionsAreNotOffered() async throws {
        for v in ["v18.1.0", "v20.2.0", "v22.3.0"] { try base.write(".nvm/versions/node/\(v)/bin/node") }
        try base.write(".nvm/alias/default", "lts/*\n")
        for v in ["3.9.1", "3.10.1", "3.11.1", "3.12.1", "3.12.5", "3.13.1", "miniconda3-latest"] { try base.write(".pyenv/versions/\(v)/bin/python") }
        try base.write(".pyenv/versions/3.9.1/envs/work/x"); try base.write("Developer/api/.venv/pyvenv.cfg", "home = /x\nversion = 3.10.1\n")
        try base.write("Developer/.python-version", "3.11\n")
        try base.write("Library/Caches/pypoetry/virtualenvs/api-x/pyvenv.cfg", "version_info = 3.12.5.final.0\n")
        for dir in [".nvm", ".pyenv", "Developer"] { base.age(dir) }
        let items = await base.scan(base.scanner())
        XCTAssertEqual(items.filter { $0.title.contains(" 3.") || $0.title.hasPrefix("Node.js ") || $0.title.contains("conda") }.map(\.title), ["Python 3.12.1"])
    }

    func testCachesThatHoldTheUsersOwnThings() async throws {
        try base.write("Library/Caches/deno/location_data/a/kv.sqlite3"); try base.write("Library/Caches/deno/npm/x")
        try base.write(".cache/pre-commit/patch1700000000-1"); try base.write(".cache/pre-commit/repoabc/x")
        try base.write("Library/Caches/Coursier/arc/jdk/bin/java"); try base.write("Library/Caches/Coursier/v1/x")
        try base.write("Developer/app/pubspec.yaml"); try base.write("Developer/app/.dart_tool/chrome-device/Default/Cookies")
        for dir in ["Library", ".cache", "Developer"] { base.age(dir) }
        let s = base.scanner(), items = await base.scan(s)
        XCTAssertEqual(Set(items.map(\.title)), ["Deno cache", "Coursier packages"])
        _ = await s.clean(items) { _ in }
        for path in ["Library/Caches/deno/location_data/a/kv.sqlite3", ".cache/pre-commit/patch1700000000-1", "Library/Caches/Coursier/arc/jdk/bin/java"] { XCTAssertTrue(base.there(path), path) }
        XCTAssertFalse(base.there("Library/Caches/deno/npm") || base.there("Library/Caches/Coursier/v1/x"))
    }

    func testReadsDockersSizes() {
        let text = """
        {"Active":"2","Reclaimable":"22.57kB (0%)","Size":"426.5MB","TotalCount":"3","Type":"Images"}
        {"Active":"0","Reclaimable":"1.5GB","Size":"1.5GB","TotalCount":"9","Type":"Build Cache"}
        {"Reclaimable":"?","Type":"Containers"}
        """
        XCTAssertEqual(Machines.dockerUsage(text), ["Images": 22570, "Build Cache": 1_500_000_000])
    }
}

/// Automatic cleaning, the Never Touch list, goals and history.
final class AutomaticTests: XCTestCase {
    let base = SafetyTests()
    override func setUpWithError() throws { try base.setUpWithError() }
    override func tearDown() { base.tearDown() }

    func testUnattendedLeavesReviewWarnedAndBlockedAlone() async throws {
        try base.worktree(); try base.write(".cache/whisper/m"); try base.write(".npm/_npx/1/a"); try base.write(".Trash/mine.txt")
        for path in ["Developer/app/target", "Developer/tree", ".npm", ".cache", ".Trash"] { base.age(path) }
        let items = await base.scan(base.scanner())
        XCTAssertEqual(Set(items.filter(\.unattended).map(\.tool)), [.rust, .node])
        XCTAssertTrue(items.contains { $0.title == "Trash" && !$0.unattended })
        var warned = try XCTUnwrap(items.first(where: \.unattended)); warned.warning = "x"
        XCTAssertFalse(warned.unattended)
        let blind = await base.scan(base.scanner(reliable: false))
        XCTAssertFalse(blind.isEmpty); XCTAssertFalse(blind.contains(where: \.unattended), "no check, no automatic cleaning")
    }

    func testNeverTouchHoldsAtScanAndAtDeletion() async throws {
        try base.rustProject(); base.age("Developer/app/target")
        let before = await base.scan(base.scanner())
        XCTAssertEqual(before.filter(\.unattended).count, 1)
        // At, above and inside the build folder, and through a symlink.
        try FileManager.default.createSymbolicLink(atPath: base.home + "/link", withDestinationPath: base.home + "/Developer/app")
        for path in ["Developer/app/target", "Developer/app", "Developer/app/target/debug/app", "link", "/"] {
            let full = path == "/" ? path : base.home + "/" + path
            var s = Sweeper(home: base.home, neverTouch: { [full] }, system: false)
            s.smallest = 0; s.snapshot = { Busy(paths: []) }
            let items = await base.scan(s)
            XCTAssertEqual(items.map(\.blocked), ["On your Never Touch list"], path)
            let done = await s.clean(before) { _ in } // chosen before the folder was listed
            XCTAssertEqual(done.map(\.problem), ["On your Never Touch list"], path)
            XCTAssertTrue(base.there("Developer/app/target/debug/app"))
        }
        let other = Sweeper(home: base.home, neverTouch: { [home = base.home] in [home + "/Developer/ap"] }, system: false)
        XCTAssertNil(other.protect(before[0]).blocked, "a name that merely starts the same is not listed")
    }

    func testNeverTouchKeepsOnePartOfAnItem() throws {
        let s = Sweeper(home: base.home, neverTouch: { [home = base.home] in [home + "/c/a"] }, system: false)
        var item = Item(.apps, "t", "", .safe, root: base.home + "/c", candidates: [base.home + "/c/a", base.home + "/c/b"])
        item.units = [Unit(path: base.home + "/c/a", size: 5), Unit(path: base.home + "/c/b", size: 7)]; item.size = 12
        XCTAssertEqual(s.protect(item).units.map(\.size), [7]); XCTAssertEqual(s.protect(item).size, 7)
        item.allOrNothing = true
        XCTAssertNotNil(s.protect(item).blocked)
    }

    func testNeverTouchKnowsTheTemporaryFolderByEitherName() {
        for listed in ["/tmp", "/private/tmp", "/private", "/tmp/a"] {
            for path in ["/tmp/a", "/private/tmp/a"] {
                let item = Item(.temp, "t", "", .safe, root: "/tmp", candidates: [path])
                XCTAssertNotNil(Sweeper(home: base.home, neverTouch: { [listed] }, system: false).protect(item).blocked, "\(listed) \(path)")
            }
        }
    }

    func testChangesDuringACleanCountAtOnce() async throws {
        try base.rustProject("Developer/a"); try base.rustProject("Developer/b"); base.age("Developer/a/target"); base.age("Developer/b/target")
        final class List: @unchecked Sendable { var paths: [String] = []; var checks = 0 }
        let list = List(), both = base.home + "/Developer"
        var s = Sweeper(home: base.home, neverTouch: { list.paths }, system: false)
        s.smallest = 0; s.snapshot = { Busy(paths: []) }
        let items = await base.scan(s); XCTAssertEqual(items.count, 2)
        let stopped = await s.clean(items, wanted: { false }) { _ in }
        XCTAssertTrue(stopped.isEmpty)
        let done = await s.clean(items, wanted: { list.checks += 1; if list.checks == 2 { list.paths = [both] }; return true }) { _ in }
        XCTAssertEqual(done.map(\.problem), [nil, "On your Never Touch list"])
    }

    func testGoalPicksOldestFirstAndStops() {
        func item(_ name: String, _ size: Int64, daysAgo: Double) -> Item {
            var i = Item(.apps, name, "", .safe, root: "/r", candidates: ["/r/" + name])
            i.units = [Unit(path: "/r/" + name, size: size)]; i.size = size; i.lastUsed = Date(timeIntervalSinceNow: -daysAgo * 86400); return i
        }
        let items = [item("new", 50, daysAgo: 1), item("old", 30, daysAgo: 9), item("mid", 30, daysAgo: 5)]
        XCTAssertEqual(pick(items, freeing: 40).map(\.title), ["old", "mid"])
        XCTAssertEqual(pick(items, freeing: 30).map(\.title), ["old"])
        XCTAssertEqual(pick(items, freeing: .max).count, 3)
    }

    func testSchedule() {
        let now = Date(), hour = now.addingTimeInterval(-3600), twoDays = now.addingTimeInterval(-2 * 86400)
        XCTAssertFalse(Schedule.never.isDue(last: nil, isLow: true))
        XCTAssertFalse(Schedule.low.isDue(last: nil, isLow: false))
        XCTAssertTrue(Schedule.low.isDue(last: twoDays, isLow: true)); XCTAssertFalse(Schedule.low.isDue(last: hour, isLow: true))
        XCTAssertTrue(Schedule.daily.isDue(last: twoDays, isLow: false)); XCTAssertFalse(Schedule.weekly.isDue(last: twoDays, isLow: true))
    }

    func testHistoryRecordsWhatHappenedAndStaysSmall() async throws {
        try base.rustProject(); base.age("Developer/app/target")
        let s = base.scanner(), items = await base.scan(s)
        _ = await s.clean(items, automatic: true) { _ in }
        _ = await s.clean(items) { _ in } // already gone
        let runs = s.history.runs()
        XCTAssertEqual(runs.map(\.automatic), [false, true])
        XCTAssertEqual(runs.map(\.removed), [0, items[0].size])
        XCTAssertEqual(runs[1].entries[0].location, base.home + "/Developer/app/target")
        XCTAssertEqual(runs[1].entries[0].paths, [base.home + "/Developer/app/target"])
        s.history.trim(over: 10)
        XCTAssertEqual(s.history.runs().map(\.automatic), [false])
    }
}
