import Foundation

public enum Tier: String, Codable, Sendable { case safe, review }

public enum Tool: String, Codable, CaseIterable, Sendable {
    case rust = "Rust", node = "Node.js", xcode = "Xcode", simulators = "Simulators", android = "Android"
    case python = "Python", containers = "Containers", worktrees = "Git Worktrees", claude = "Claude Code"
    case models = "AI Models", browsers = "Browsers", apps = "App Caches", logs = "Logs", temp = "Temporary Files"
    case other = "Other Tools", files = "Your Files", backups = "Device Backups"
}

public enum Action: Codable, Sendable, Equatable {
    case remove
    case worktree(gitDir: String)
    case simulator(udid: String)
    case runtime(id: String)
    case colima
    /// Docker's own prune command, for "builder" or "image".
    case docker(String)
}

public struct Unit: Codable, Sendable, Equatable {
    public var path: String
    public var size: Int64
}

public struct Item: Codable, Identifiable, Sendable {
    public var id: String
    public var tool: Tool
    public var title: String
    public var detail: String
    public var tier: Tier
    public var action: Action = .remove

    /// Every candidate must sit strictly below this folder.
    var root: String
    var candidates: [String]
    /// Keep anything changed within this many seconds.
    var idle: TimeInterval = 3600
    /// Preselect only when unchanged for this many seconds.
    var fresh: TimeInterval = 0
    /// One busy or recently changed entry keeps them all.
    var allOrNothing = false
    /// Leave alone any entry holding a git checkout.
    var skipCheckouts = false
    /// Temporary files: moving one here counts as a change, and sockets are kept.
    var isTemporary = false
    /// Set when everything in this folder is on offer, now and later.
    var wholeFolder: String?
    var isBuildFolder = false
    var isProjectLog = false
    /// A Claude job's state file, which must still say it is finished.
    var jobState: String?

    // Filled in by Sweeper.measure.
    public internal(set) var units: [Unit] = []
    public internal(set) var size: Int64 = 0
    public internal(set) var lastUsed: Date?
    public internal(set) var blocked: String?
    public internal(set) var warning: String?
    public internal(set) var preselected = false

    init(id: String? = nil, _ tool: Tool, _ title: String, _ detail: String, _ tier: Tier, root: String, candidates: [String]) {
        self.id = id ?? candidates.first ?? root
        self.tool = tool; self.title = title; self.detail = detail; self.tier = tier
        self.root = root; self.candidates = candidates
    }

    /// The one folder this item is about, when there is only one.
    public var folder: String? { wholeFolder ?? (candidates.count == 1 && action != .colima ? candidates[0] : nil) }
    public var location: String { candidates.count == 1 ? candidates[0] : root }
}

/// Bytes the items free together. A build folder inside a selected worktree counts once.
public func totalSize(_ items: [Item]) -> Int64 {
    let paths = Set(items.flatMap { $0.units.map(\.path) })
    var seen = Set<String>(), total: Int64 = 0
    for item in items {
        if item.units.isEmpty { total += item.size }
        for unit in item.units where seen.insert(unit.path).inserted {
            var parent = (unit.path as NSString).deletingLastPathComponent
            while parent.count > 1, !paths.contains(parent) { parent = (parent as NSString).deletingLastPathComponent }
            if parent.count <= 1 { total += unit.size }
        }
    }
    return total
}

public struct Disk: Sendable {
    public var total: Int64, free: Int64
    public static func current() -> Disk {
        var s = statfs()
        guard statfs(NSHomeDirectory(), &s) == 0 else { return Disk(total: 0, free: 0) }
        return Disk(total: Int64(s.f_blocks) * Int64(s.f_bsize), free: Int64(s.f_bavail) * Int64(s.f_bsize))
    }
}
