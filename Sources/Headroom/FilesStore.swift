import AppKit
import HeadroomCore
import SwiftUI

/// The disk map, large files, duplicates and apps: everything that goes to the Trash.
@MainActor @Observable
final class FilesStore {
    enum Phase: Equatable { case ready, scanning(Int), moving(String) }

    private(set) var phase = Phase.ready
    private(set) var map: Node?
    private(set) var large: [Node] = []
    private(set) var copies: [Copies]?
    private(set) var apps: [AppFiles]?
    private(set) var leftovers: [AppFiles] = []
    private(set) var results: [History.Entry] = []
    private(set) var problem: String?
    /// Paths on the file pages, app IDs on the Apps page. Each page starts with nothing picked.
    var picked: Set<String> = []
    /// The folder the map is showing.
    var here = ""
    private var scanAgain = false
    private let sweeper: () -> Sweeper

    init(sweeper: @escaping () -> Sweeper = Sweeper.configured) { self.sweeper = sweeper }

    nonisolated static let large: Int64 = 50_000_000
    var chosen: [Node] { picked.compactMap { map?.find($0) } }
    /// Something inside a chosen folder counts once.
    var chosenSize: Int64 { chosen.filter { n in !picked.contains { n.path.hasPrefix($0 + "/") } }.reduce(0) { $0 + $1.size } }
    var moved: [History.Entry] { results.filter { $0.trashed != nil } }
    var skipped: [History.Entry] { results.filter { $0.problem != nil } }

    func whyKeep(_ node: Node) -> String? { sweeper().whyKeep(node.path) }

    func scan() {
        guard phase == .ready else { scanAgain = true; return }
        begin()
        Task { await measure(); finish() }
    }

    func findDuplicates() {
        guard phase == .ready else { return }
        let again = copies != nil
        begin(); copies = nil
        Task {
            if map == nil || again { await measure() }
            let sweeper = self.sweeper()
            if let map { copies = await Task.detached { await sweeper.duplicates(in: map) }.value }
            finish()
        }
    }

    func findApps() {
        guard phase == .ready else { return }
        begin()
        Task { await listApps(); finish() }
    }

    /// Every list already on show.
    private func refresh() {
        guard phase == .ready else { scanAgain = true; return }
        begin()
        Task {
            if apps != nil { await listApps() }
            if map != nil { await measure() }
            finish()
        }
    }

    private func begin() { phase = .scanning(0); picked = []; results = [] }
    private func finish() {
        phase = .ready
        if scanAgain { scanAgain = false; refresh() }
    }

    private func measure() async {
        let sweeper = self.sweeper()
        let new = await sweeper.map { n in Task { @MainActor in self.report(n) } }
        copies = nil // compared on the old map
        await show(new)
        if map?.find(here) == nil { here = new.path }
    }

    private func listApps() async {
        let sweeper = self.sweeper()
        let (stream, feed) = AsyncStream.makeStream(of: AppFiles.self)
        Task.detached { await sweeper.apps { feed.yield($0) }; feed.finish() }
        var found: [AppFiles] = []
        for await app in stream { found.append(app) }
        leftovers = await Task.detached { await sweeper.leftovers() }.value
        apps = found.sorted { $0.size > $1.size }
    }

    private func report(_ n: Int) { if case .scanning = phase { phase = .scanning(n) } }

    private func show(_ new: Node) async {
        let sweeper = self.sweeper()
        large = await Task.detached { new.largeFiles(atLeast: Self.large, in: sweeper) }.value
        map = new
    }

    var chosenApps: [AppFiles] { ((apps ?? []) + leftovers).filter { picked.contains($0.id) } }

    func uninstall(withFiles: Bool) {
        let chosen = chosenApps.map { app in
            var app = app
            if !withFiles, let path = app.path { app.files.removeAll { $0.path != path } }
            return app
        }
        guard phase == .ready, !chosen.isEmpty else { return }
        phase = .moving("")
        results = []
        Task {
            let sweeper = self.sweeper()
            let done = await Task.detached {
                await sweeper.uninstall(chosen) { name in Task { @MainActor in if case .moving = self.phase { self.phase = .moving(name) } } }
            }.value
            await listApps()
            if let map { await show(map.removing(Set(done.filter { $0.problem == nil }.map(\.location)))) }
            picked = []; results = done; finish()
        }
    }

    /// With `keepingOne`, for the Duplicates page, one of each set of copies always stays.
    func moveToTrash(keepingOne: Bool = false) {
        let nodes = chosen, copies = keepingOne ? copies ?? [] : []
        guard phase == .ready, !nodes.isEmpty else { return }
        phase = .moving("")
        results = []
        Task {
            let sweeper = self.sweeper()
            let done = await Task.detached {
                await sweeper.trash(nodes, copies: copies) { name in Task { @MainActor in if case .moving = self.phase { self.phase = .moving(name) } } }
            }.value
            if let map { await show(map.removing(Set(done.filter { $0.problem == nil }.map(\.location)))) }
            let gone = Set(done.filter { $0.problem == nil }.map(\.location))
            self.copies = self.copies?.compactMap { group in
                var group = group
                group.files.removeAll { file in gone.contains { file.path == $0 || file.path.hasPrefix($0 + "/") } }
                return group.files.count > 1 ? group : nil
            }
            picked = []
            results = done
            while map?.find(here) == nil, here.count > 1 { here = (here as NSString).deletingLastPathComponent }
            finish()
        }
    }

    func putBack(_ entries: [History.Entry]) {
        let sweeper = self.sweeper()
        let failed = entries.compactMap { entry in sweeper.putBack(entry).map { "\(entry.title): \($0)" } }
        problem = failed.isEmpty ? nil : failed.joined(separator: "\n")
        results = []
        guard failed.count < entries.count else { return }
        // What came back belongs in the lists again.
        refresh()
    }
    func dismiss() { results = []; problem = nil }
}
