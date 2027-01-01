import XCTest
@testable import HeadroomCore

/// The disk map and moving files to the Trash, in a throwaway home with its own Trash.
final class FilesTests: XCTestCase {
    let base = SafetyTests()
    override func setUpWithError() throws { try base.setUpWithError() }
    override func tearDown() { base.tearDown() }
    var home: String { base.home }
    @discardableResult func big(_ path: String, kb: Int = 64) throws -> String {
        let full = try base.write(path, ""); try Data(repeating: 7, count: kb * 1024).write(to: URL(fileURLWithPath: full)); return full
    }
    func map() async -> Node { await base.scanner().map(smallest: 16_000) }

    func testMapAddsUpCountsHardLinksOnceAndNeverFollowsSymlinks() async throws {
        try big("Movies/a.mov"); try big("Movies/deep/er/b.mov", kb: 128); try base.write("Movies/tiny")
        try FileManager.default.linkItem(atPath: home + "/Movies/a.mov", toPath: home + "/Movies/same.mov")
        try FileManager.default.createSymbolicLink(atPath: home + "/Movies/loop", withDestinationPath: home)
        let root = await map(), movies = try XCTUnwrap(root.find(home + "/Movies"))
        XCTAssertEqual(movies.size, 196_608 + 4096) // both movies once, plus the tiny file
        XCTAssertEqual(movies.rest, 4096)
        XCTAssertEqual(root.find(home + "/Movies/deep/er/b.mov")?.size, 131_072)
        let less = root.removing([home + "/Movies/deep"])
        XCTAssertEqual(less.size, root.size - 131_072); XCTAssertNil(less.find(home + "/Movies/deep"))
    }

    func testWhatMayNeverBeTrashed() throws {
        for path in ["HEAD", "objects/pack/p", "refs/x"] { try base.write("Developer/bare.git/" + path) }
        let s = Sweeper(home: home, neverTouch: { [home] in [home + "/Movies/keep"] }, system: false)
        for path in ["", "/Library", "/Library/Application Support/x", "/.ssh", "/.ssh/id", "/Documents", "/Desktop", "/Movies", "/Applications",
                     "/Developer/app/.git", "/Developer/app/.git/objects/a", "/Movies/keep", "/Movies/keep/a", "/Pictures/P.photoslibrary/originals/1.heic", "/Documents/../.ssh/id",
                     "/Documents/.vault/x", "/Developer/bare.git/objects/pack/p"] {
            XCTAssertNotNil(s.whyKeep(home + path), path)
        }
        for path in ["/System/x", "/Applications/Safari.app", "/", home + "x/file"] { XCTAssertNotNil(s.whyKeep(path), path) }
        for path in ["/Movies/a.mov", "/Developer/app", "/Documents/old", "/Pictures/P.photoslibrary"] { XCTAssertNil(s.whyKeep(home + path), path) }
    }

    func testLargeFilesLeavesOutBuildFoldersLibrariesAndRepositories() async throws {
        for path in ["Movies/a.mov", "Developer/app/target/x", "Developer/app/.git/pack", "Library/Caches/x", "Developer/app/demo.mp4"] { try big(path) }
        let found = await map().largeFiles(atLeast: 50_000, in: base.scanner())
        XCTAssertEqual(Set(found.map(\.name)), ["a.mov", "demo.mp4"])
    }

    func testTrashAndPutBack() async throws {
        let a = try big("Movies/a.mov"); try big("Movies/trip/b.mov")
        let root = await map(), s = base.scanner()
        let picked = [a, home + "/Movies/trip", home + "/Movies/trip/b.mov"].compactMap(root.find)
        XCTAssertEqual(picked.count, 3)
        let done = await s.trash(picked)
        XCTAssertEqual(done.map(\.problem), [nil, nil], "a file inside a chosen folder goes with it")
        XCTAssertFalse(base.there("Movies/a.mov") || base.there("Movies/trip"))
        XCTAssertTrue(s.history.runs()[0].isTrash)
        XCTAssertNil(s.putBack(done[0])); XCTAssertTrue(base.there("Movies/a.mov"))
        XCTAssertNotNil(s.putBack(done[0]), "already back")
        try base.write("Movies/trip/new")
        XCTAssertEqual(s.putBack(done[1]), "Something else is there now"); XCTAssertTrue(base.there("Movies/trip/new"))
    }

    func testTrashKeepsWhatChangedIsInUseOrCantBeChecked() async throws {
        let a = try big("Movies/a.mov"), b = try big("Movies/b.mov"), c = try big("Movies/c.mov")
        let root = await map(), nodes = [a, b, c].compactMap(root.find)
        try FileManager.default.removeItem(atPath: a); try big("Movies/a.mov") // a different file, same name
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 99)], ofItemAtPath: c)
        let done = await base.scanner(busy: [b]).trash(nodes)
        XCTAssertEqual(done.map(\.problem), ["Changed since the scan", "In use", "Changed since the scan"])
        let blind = await base.scanner(reliable: false).trash([try XCTUnwrap(root.find(b))])
        XCTAssertEqual(blind[0].problem, "Couldn’t check whether it’s in use")
        XCTAssertTrue(base.there("Movies/a.mov") && base.there("Movies/b.mov") && base.there("Movies/c.mov"))
    }

    func testTrashRefusesAFolderSwappedForASymlink() async throws {
        let a = try big("Movies/trip/a.mov"); try big("Documents/real/a.mov")
        let root = await map(), node = try XCTUnwrap(root.find(a))
        try FileManager.default.removeItem(atPath: home + "/Movies/trip")
        try FileManager.default.createSymbolicLink(atPath: home + "/Movies/trip", withDestinationPath: home + "/Documents/real")
        let done = await base.scanner().trash([node])
        XCTAssertEqual(done[0].problem, "Moved since the scan"); XCTAssertTrue(base.there("Documents/real/a.mov"))
    }

    func testPutBackNeverReturnsSomethingElse() async throws {
        let a = try big("Movies/a.mov"), root = await map(), s = base.scanner()
        let done = await s.trash([try XCTUnwrap(root.find(a))])
        let bin = try XCTUnwrap(done[0].trashed)
        try FileManager.default.moveItem(atPath: bin, toPath: bin + ".elsewhere"); try Data("other".utf8).write(to: URL(fileURLWithPath: bin))
        XCTAssertFalse(s.history.runs()[0].entries[0].canPutBack); XCTAssertNotNil(s.putBack(done[0])); XCTAssertFalse(base.there("Movies/a.mov"))
    }

    func testFolderWithNewWorkStays() async throws {
        try big("Movies/trip/deep/a.mov"); base.age("Movies")
        let root = await map(), node = try XCTUnwrap(root.find(home + "/Movies/trip"))
        try big("Movies/trip/deep/new.mov")
        let done = await base.scanner().trash([node])
        XCTAssertEqual(done[0].problem, "Changed since the scan"); XCTAssertTrue(base.there("Movies/trip/deep/new.mov"))
    }
}
