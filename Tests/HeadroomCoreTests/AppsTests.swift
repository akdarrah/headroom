import XCTest
@testable import HeadroomCore

/// Uninstalling, leftovers and duplicates, in a throwaway home with its own Applications, Library and Trash.
final class AppsTests: XCTestCase {
    let base = SafetyTests()
    override func setUpWithError() throws { try base.setUpWithError() }
    override func tearDown() { base.tearDown() }

    func install(_ name: String, _ id: String) throws {
        try base.write("Applications/\(name).app/Contents/Info.plist", "<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>\(id)</string></dict></plist>")
        try base.write("Applications/\(name).app/Contents/MacOS/run")
    }
    func apps(_ s: Sweeper) async -> [AppFiles] {
        final class Box: @unchecked Sendable { let lock = NSLock(); var all: [AppFiles] = []; func add(_ a: AppFiles) { lock.withLock { all.append(a) } } }
        let box = Box(); await s.apps { box.add($0) }; return box.all.sorted { $0.name < $1.name }
    }
    func names(_ app: AppFiles) -> Set<String> { Set(app.files.map { String($0.path.dropFirst(base.home.count + 1)) }) }

    func testUninstallTakesOnlyExactMatches() async throws {
        try install("Foo", "com.acme.foo"); try install("Foo Pro", "org.acme.foo.pro")
        for path in ["Application Support/Foo/db", "Caches/com.acme.foo/x", "Preferences/com.acme.foo.plist", "Saved Application State/com.acme.foo.savedState/w"] { try base.write("Library/" + path) }
        for path in ["Caches/org.acme.foo.pro/x", "Application Support/Foo Pro/db", "Application Support/Food/db", "Preferences/com.acme.foobar.plist", "Keychains/Foo/k"] { try base.write("Library/" + path) }
        let s = base.scanner(), all = await apps(s), foo = try XCTUnwrap(all.first)
        XCTAssertEqual(names(foo), ["Applications/Foo.app", "Library/Application Support/Foo", "Library/Caches/com.acme.foo", "Library/Preferences/com.acme.foo.plist",
                                    "Library/Saved Application State/com.acme.foo.savedState"])
        var tampered = foo; tampered.files.append(Node(path: base.home + "/Library/Keychains/Foo"))
        let done = await s.uninstall([tampered])
        XCTAssertEqual(done.filter { $0.problem != nil }.map(\.title), ["Foo"], "a file that isn't the app's stays")
        XCTAssertFalse(base.there("Applications/Foo.app") || base.there("Library/Application Support/Foo"))
        for path in ["Applications/Foo Pro.app", "Library/Caches/org.acme.foo.pro/x", "Library/Application Support/Food/db", "Library/Keychains/Foo/k"] { XCTAssertTrue(base.there(path), path) }
        for entry in done where entry.trashed != nil { XCTAssertNil(s.putBack(entry)) }
        XCTAssertTrue(base.there("Applications/Foo.app/Contents/MacOS/run") && base.there("Library/Application Support/Foo/db"))
    }

    func testRunningAppKeepsItsFilesAndASecondCopyKeepsThemToo() async throws {
        try install("Foo", "com.acme.foo"); try base.write("Library/Caches/com.acme.foo/x")
        let s = base.scanner(busy: [base.home + "/Applications/Foo.app/Contents/MacOS/run"]), all = await apps(s)
        let done = await s.uninstall(all)
        XCTAssertEqual(done.map(\.problem), ["Running. Quit it first"]); XCTAssertTrue(base.there("Library/Caches/com.acme.foo/x"))
        try install("Foo copy", "com.acme.foo")
        let both = await apps(base.scanner())
        XCTAssertEqual(both.map(\.files.count), [1, 1])
        let late = await base.scanner().uninstall([all[0]]) // scanned before the second copy arrived
        XCTAssertFalse(base.there("Applications/Foo.app")); XCTAssertTrue(base.there("Library/Caches/com.acme.foo/x")); XCTAssertEqual(late.count, 2)
    }

    func testLeftoversSkipAppleInstalledMakersRecentAndOddNames() async throws {
        try install("Foo", "com.acme.foo")
        for id in ["com.gone.app", "com.acme.helper", "com.apple.thing", "com.fresh.app", "not-an-id", "Some Folder"] { try base.write("Library/Caches/\(id)/x") }
        try base.write("Library/Application Support/com.gone.app/db")
        base.age("Library")
        var s = base.scanner(); s.now = { Date(timeIntervalSinceNow: 25 * 86400) } // the files are now 35 days old
        let fresh = base.home + "/Library/Caches/com.fresh.app/x"
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fresh)
        let found = await s.leftovers()
        XCTAssertEqual(found.map(\.bundleID), ["com.gone.app"]); XCTAssertEqual(found[0].files.count, 2)
        try install("Gone", "com.gone.app") // installed again before the user confirms
        let done = await s.uninstall(found)
        XCTAssertTrue(done.allSatisfy { $0.problem != nil }); XCTAssertTrue(base.there("Library/Application Support/com.gone.app/db"))
    }

    func testDuplicatesCompareEveryByteIgnoreClonesAndAlwaysKeepOne() async throws {
        var bytes = Data(repeating: 1, count: 400_000)
        func put(_ path: String, _ data: Data) throws { try base.write(path, ""); try data.write(to: URL(fileURLWithPath: base.home + "/" + path)) }
        try put("Documents/a.bin", bytes); try put("Downloads/a.bin", bytes); try put("Movies/a.bin", bytes)
        bytes[100_000] = 2; try put("Movies/almost.bin", bytes) // same length, same start, middle and end
        try put("Pictures/solo.bin", Data(repeating: 3, count: 300_000))
        XCTAssertEqual(clonefile(base.home + "/Pictures/solo.bin", base.home + "/Pictures/clone.bin", 0), 0)
        let s = base.scanner(), map = await s.map(smallest: 16_000), found = await s.duplicates(in: map, atLeast: 16_000)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(Set(found[0].files.map(\.path)), Set(["Documents", "Downloads", "Movies"].map { base.home + "/\($0)/a.bin" }))
        XCTAssertTrue(found[0].extras(home: base.home).contains { $0.path.contains("/Downloads/") }); XCTAssertEqual(found[0].extras(home: base.home).count, 2)
        let all = await s.trash(found[0].files, copies: found)
        XCTAssertEqual(all.map(\.problem), Array(repeating: "The only copy left", count: 3))
        // The copy meant to stay was changed after the comparison.
        try put("Documents/a.bin", Data("different".utf8))
        let two = await s.trash(found[0].files.filter { !$0.path.contains("/Documents/") }, copies: found)
        XCTAssertTrue(two.allSatisfy { $0.problem == "The only copy left" })
        let one = await s.trash(found[0].files.filter { $0.path.contains("/Downloads/") }, copies: found)
        XCTAssertNil(one[0].problem); XCTAssertTrue(base.there("Movies/a.bin"))
    }

    func testAppsFromOneMakerAndLinksNeverLoseAnothersFiles() async throws {
        try install("Fox", "org.fox.fox"); try install("Fox Developer", "org.fox.dev"); try install("Old", "com.x.old"); try install("New", "com.y.new")
        try base.write("Library/Application Support/Fox/Profiles/both"); try base.write("Library/Application Support/New/db")
        try FileManager.default.createSymbolicLink(atPath: base.home + "/Library/Application Support/Old", withDestinationPath: base.home + "/Library/Application Support/New")
        let all = await apps(base.scanner())
        for name in ["Fox", "Old"] { XCTAssertEqual(all.first { $0.name == name }?.files.count, 1, name) }
    }

    func testToolWithALaunchAgentIsNotLeftBehind() async throws {
        try base.write("Library/Application Support/com.tool.cli/db")
        try base.write("Library/LaunchAgents/runner.plist", "<plist version=\"1.0\"><dict><key>Label</key><string>com.tool.cli.daily</string></dict></plist>")
        try base.write("Library/Application Support/com.gone.app/db"); base.age("Library")
        var s = base.scanner(); s.now = { Date(timeIntervalSinceNow: 40 * 86400) }
        let found = await s.leftovers()
        XCTAssertEqual(found.map(\.bundleID), ["com.gone.app"])
    }

    func testAnEditedCopyIsNotACopyEvenAfterANewScan() async throws {
        for path in ["Documents/a.bin", "Movies/a.bin"] { try base.write(path, String(repeating: "x", count: 100_000)) }
        let s = base.scanner(), found = await s.duplicates(in: await s.map(smallest: 16_000), atLeast: 16_000)
        XCTAssertEqual(found.count, 1)
        try base.write("Documents/a.bin", String(repeating: "y", count: 100_000))
        let new = await s.map(smallest: 16_000), edited = try XCTUnwrap(new.find(base.home + "/Documents/a.bin"))
        let done = await s.trash([edited], copies: found)
        XCTAssertNotNil(done[0].problem); XCTAssertTrue(base.there("Documents/a.bin"))
    }
}
