import Foundation

public extension Item {
    /// What Headroom may delete with nobody watching: plain folders from the Safe tier, never a worktree,
    /// simulator or virtual machine, never anything with a warning.
    var unattended: Bool { tier == .safe && preselected && blocked == nil && warning == nil && action == .remove }
}

/// The items to delete to free at least `goal` bytes, starting with the ones left alone longest.
/// Returns everything when they can't add up to the goal.
public func pick(_ items: [Item], freeing goal: Int64) -> [Item] {
    var picked: [Item] = []
    for item in items.sorted(by: { ($0.lastUsed ?? .distantPast, $0.id) < ($1.lastUsed ?? .distantPast, $1.id) }) {
        if totalSize(picked) >= goal { break }
        picked.append(item)
    }
    return picked
}

public enum Schedule: String, CaseIterable, Sendable {
    case never, low, daily, weekly

    public func isDue(last: Date?, isLow: Bool, now: Date = Date()) -> Bool {
        let wait: TimeInterval
        switch self {
        case .never: return false
        case .low: guard isLow else { return false }; wait = 86400
        case .daily: wait = 86400
        case .weekly: wait = 7 * 86400
        }
        guard let last, last <= now else { return true } // a date in the future means the clock changed
        return now.timeIntervalSince(last) >= wait
    }
}

/// One line per item in Application Support, added as each item finishes, so quitting loses at most the one in progress.
public struct History: Sendable {
    public struct Entry: Codable, Sendable, Equatable {
        public var run: Date, automatic: Bool
        public var tool: Tool, title, location: String
        public var removed: Int64
        public var problem: String?
        /// Where it is in the Trash. Nothing is freed until the Trash is emptied.
        public var trashed: String?
        /// Tells it apart from something else that later gets the same name in the Trash.
        var inode: UInt64?
        public var canPutBack: Bool {
            var st = stat()
            return trashed.map { lstat($0, &st) == 0 && st.st_ino == inode } ?? false
        }
        /// What the item was made of, up to 200 paths.
        public var paths: [String]?
    }
    public struct Run: Identifiable, Sendable {
        public var id: Date { entries[0].run }
        public var automatic: Bool { entries[0].automatic }
        public var entries: [Entry]
        public var removed: Int64 { entries.reduce(0) { $0 + $1.removed } }
        public var isTrash: Bool { entries.contains { $0.trashed != nil } }
    }

    let file: String
    private static let lock = NSLock() // cleaning and moving to the Trash can happen at once
    public init(home: String) { file = home + "/Library/Application Support/Headroom/history.jsonl" }

    /// Newest first.
    public func runs() -> [Run] {
        let decoder = JSONDecoder()
        let entries = lines().compactMap { try? decoder.decode(Entry.self, from: Data($0)) }
        return Dictionary(grouping: entries, by: \.run).values.map { Run(entries: $0) }.sorted { $0.id > $1.id }
    }

    func add(_ entry: Entry) {
        guard let json = try? JSONEncoder().encode(entry) else { return }
        let line = [0x0A] + json + [0x0A] // starts a new line in case the last one was cut short
        try? FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        Self.lock.lock(); defer { Self.lock.unlock() }
        let fd = open(file, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return }
        try? FileHandle(fileDescriptor: fd, closeOnDealloc: true).write(contentsOf: line)
    }

    /// Keeps the file small: past the limit, drops the older half.
    func trim(over limit: Int = 4_000_000) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? Int, size > limit else { return }
        let all = lines()
        guard !all.isEmpty else { return } // couldn't be read
        try? Data(all.suffix(all.count / 2).joined(separator: [0x0A]) + [0x0A]).write(to: URL(fileURLWithPath: file), options: .atomic)
    }

    private func lines() -> [Data.SubSequence] { (FileManager.default.contents(atPath: file) ?? Data()).split(separator: 0x0A) }
}
