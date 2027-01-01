import AppKit
import HeadroomCore
import SwiftUI

/// The disk map, and moving the user's own files to the Trash.
@MainActor @Observable
final class FilesStore {
    enum Phase: Equatable { case ready, scanning(Int), moving(String) }

    private(set) var phase = Phase.ready
    private(set) var map: Node?
    private(set) var large: [Node] = []
    private(set) var results: [History.Entry] = []
    private(set) var problem: String?
    var picked: Set<String> = []
    /// The folder the map is showing.
    var here = ""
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
        guard phase == .ready else { return }
        phase = .scanning(0)
        picked = []; results = []
        Task {
            let sweeper = self.sweeper()
            let new = await sweeper.map { n in Task { @MainActor in self.report(n) } }
            await show(new)
            if map?.find(here) == nil { here = new.path }
            phase = .ready
        }
    }

    private func report(_ n: Int) { if case .scanning = phase { phase = .scanning(n) } }

    private func show(_ new: Node) async {
        let sweeper = self.sweeper()
        large = await Task.detached { new.largeFiles(atLeast: Self.large, in: sweeper) }.value
        map = new
    }

    func moveToTrash() {
        let nodes = chosen
        guard phase == .ready, !nodes.isEmpty else { return }
        phase = .moving("")
        results = []
        Task {
            let sweeper = self.sweeper()
            let done = await Task.detached {
                await sweeper.trash(nodes) { name in Task { @MainActor in if case .moving = self.phase { self.phase = .moving(name) } } }
            }.value
            if let map { await show(map.removing(Set(done.filter { $0.problem == nil }.map(\.location)))) }
            picked = []
            results = done
            while map?.find(here) == nil, here.count > 1 { here = (here as NSString).deletingLastPathComponent }
            phase = .ready
        }
    }

    func canPutBack(_ entry: History.Entry) -> Bool { entry.trashed.map { FileManager.default.fileExists(atPath: $0) } ?? false }

    func putBack(_ entries: [History.Entry]) {
        let sweeper = self.sweeper()
        let failed = entries.compactMap { entry in sweeper.putBack(entry).map { "\(entry.title): \($0)" } }
        problem = failed.isEmpty ? nil : failed.joined(separator: "\n")
        results = []
        if map != nil, failed.count < entries.count { scan() } // what came back belongs on the map again
    }
    func dismiss() { results = []; problem = nil }
}
