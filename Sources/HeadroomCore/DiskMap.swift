import Foundation

/// A file or folder on the disk map. Anything under `smallest` is only counted in its parent's size.
public struct Node: Identifiable, Sendable, Equatable {
    public var id: String { path }
    public var path: String
    public var size: Int64 = 0
    public var isFolder = false
    /// For a folder, the latest change to anything in it.
    public var changed = Date.distantPast
    public var children: [Node] = []
    var inode: UInt64 = 0

    public var name: String { path == "/" ? "This Mac" : (path as NSString).lastPathComponent }
    /// What the children don't account for: small files, and files Headroom can't read.
    public var rest: Int64 { max(size - children.reduce(0) { $0 + $1.size }, 0) }

    public func find(_ path: String) -> Node? {
        if path == self.path { return self }
        guard let child = children.first(where: { path == $0.path || path.hasPrefix($0.path + "/") }) else { return nil }
        return child.find(path)
    }

    /// The same map without these paths, with every size above them corrected.
    public func removing(_ gone: Set<String>) -> Node {
        var copy = self
        copy.children = []
        for child in children {
            if gone.contains(child.path) { copy.size -= child.size; continue }
            let new = child.removing(gone)
            copy.size -= child.size - new.size
            copy.children.append(new)
        }
        return copy
    }

    /// Big files of the user's own, leaving out what the other parts of Headroom look after.
    public func largeFiles(atLeast size: Int64, in sweeper: Sweeper) -> [Node] {
        if self.size < size { return [] }
        let name = self.name
        if isFolder {
            if Rules.builds[name] != nil || name == ".git" { return [] }
            return children.flatMap { $0.largeFiles(atLeast: size, in: sweeper) }
        }
        return sweeper.whyKeep(path) == nil ? [self] : []
    }
}

/// To the nanosecond as far as a Date can hold it, so an edit in the same second still shows.
func date(_ t: timespec) -> Date { Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_nsec) / 1e9) }

/// What a large file is, from its name.
public enum Kind: String, CaseIterable, Sendable {
    case all = "All Files", installers = "Installers", archives = "Archives", videos = "Videos"
    private var endings: Set<String> {
        switch self {
        case .all: []
        case .installers: ["dmg", "pkg", "iso", "xip", "ipsw", "mpkg"]
        case .archives: ["zip", "tar", "gz", "tgz", "xz", "bz2", "7z", "rar", "zst"]
        case .videos: ["mov", "mp4", "m4v", "mkv", "avi", "webm", "h264", "mxf"]
        }
    }
    public func matches(_ node: Node) -> Bool { self == .all || endings.contains((node.path as NSString).pathExtension.lowercased()) }
}

private final class Links: @unchecked Sendable {
    private let lock = NSLock(); private var seen = Set<UInt64>()
    func first(_ inode: UInt64) -> Bool { lock.withLock { seen.insert(inode).inserted } }
}

extension Sweeper {
    public static let smallestOnMap: Int64 = 5_000_000

    /// Whether the user gave Headroom (or the terminal running it) Full Disk Access.
    public static var hasFullAccess: Bool {
        let fd = open(NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY) // the one in /Library opens for anyone
        if fd >= 0 { close(fd) }
        return fd >= 0
    }
    /// Without full access, opening these makes macOS stop Headroom and ask the user, once for each app. Leave them out instead.
    var offLimits: Set<String> {
        guard system, !Self.hasFullAccess else { return [] }
        return Set(["Containers", "Group Containers", "Mobile Documents", "CloudStorage", "Calendars", "Reminders", "Mail", "Messages", "Safari", "Photos",
                    "Daemon Containers", "Application Support/AddressBook", "Application Support/CallHistoryDB"].map { home + "/Library/" + $0 })
    }
    /// Shown as one thing, as Finder does. Looking inside some of these makes macOS ask for permission.
    private static let packages: Set<String> = ["photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "logicx", "band",
                                                "app", "xcarchive", "sparsebundle", "pvm", "utm", "vmwarevm", "framework", "bundle", "xcodeproj", "rtfd", "pages", "numbers", "key"]

    /// Measures the whole disk, or just the home folder in a test.
    public func map(smallest: Int64 = Sweeper.smallestOnMap, progress: @escaping @Sendable (Int) -> Void = { _ in }) async -> Node {
        // /System/Volumes/Data is the writable half of the disk. Its paths read the same without that prefix.
        let prefix = system ? "/System/Volumes/Data" : ""
        let root = system ? "/" : home
        let real = prefix + (root == "/" ? "" : root)
        var st = stat()
        guard lstat(real, &st) == 0 else { return Node(path: root, isFolder: true) }
        let skip = system && !Self.hasFullAccess ? offLimits : nil
        let links = Links(), device = st.st_dev, counter = Counter(progress)
        // Threads, not tasks: this is blocking work, and the pool below is as wide as the Mac allows.
        var node = await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(returning: Self.measure(real, as: root, depth: 0, device: device, smallest: smallest, links: links, counter: counter, skip: skip))
            }
        }
        if system {
            // Snapshots, macOS itself and folders Headroom may not read.
            let disk = Disk.current()
            node.size = max(node.size, disk.total - disk.free)
        }
        return node
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var count = 0; private let report: @Sendable (Int) -> Void
        init(_ report: @escaping @Sendable (Int) -> Void) { self.report = report }
        func add(_ n: Int) {
            let now: Int? = lock.withLock { let before = count; count += n; return before / 100_000 != count / 100_000 ? count : nil }
            if let now { report(now) }
        }
    }

    private struct Entry { var name: String, isFolder: Bool, changed: timespec, inode: UInt64, links: UInt32, size: Int64 }

    /// Everything in a folder in one call, several times faster than asking about each file.
    private static func list(_ dir: Int32) -> [Entry] {
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(bitPattern: ATTR_CMN_NAME | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_FILEID)
        wanted.fileattr = attrgroup_t(bitPattern: ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE)
        let capacity = 128 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 8)
        defer { buffer.deallocate() }
        var entries: [Entry] = []
        while true {
            let count = getattrlistbulk(dir, &wanted, buffer, capacity, 0)
            guard count > 0 else { return entries }
            var start = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(start.loadUnaligned(as: UInt32.self))
                let got = start.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
                // Values follow in the order of their bits, and only the ones the file system returned.
                var at = start + 4 + MemoryLayout<attribute_set_t>.size
                func next<T>(_ type: T.Type) -> T { defer { at += MemoryLayout<T>.size }; return at.loadUnaligned(as: T.self) }
                func has(_ bits: attrgroup_t, _ bit: Int32) -> Bool { bits & attrgroup_t(bitPattern: bit) != 0 }
                var e = Entry(name: "", isFolder: false, changed: timespec(), inode: 0, links: 1, size: 0)
                if has(got.commonattr, ATTR_CMN_NAME) {
                    let name = at, ref = next(attrreference_t.self)
                    e.name = String(cString: (name + Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
                }
                if has(got.commonattr, ATTR_CMN_OBJTYPE) { e.isFolder = next(UInt32.self) == VDIR.rawValue }
                if has(got.commonattr, ATTR_CMN_MODTIME) { e.changed = next(timespec.self) }
                if has(got.commonattr, ATTR_CMN_FILEID) { e.inode = next(UInt64.self) }
                if has(got.fileattr, ATTR_FILE_LINKCOUNT) { e.links = next(UInt32.self) }
                if has(got.fileattr, ATTR_FILE_ALLOCSIZE) { e.size = next(Int64.self) }
                if !e.name.isEmpty { entries.append(e) }
                start += length
            }
        }
    }

    private static func measure(_ real: String, as path: String, depth: Int, device: dev_t, smallest: Int64, links: Links, counter: Counter, skip: Set<String>?) -> Node {
        var result = Node(path: path, isFolder: true), st = stat()
        if skip != nil, path == "/Volumes" { return result } // other disks; just opening one can raise a question
        // Nil means full access. Photo and music libraries are behind a question too.
        if let skip, skip.contains(path) || ["photoslibrary", "musiclibrary", "tvlibrary"].contains((path as NSString).pathExtension.lowercased()) { return result }
        let dir = open(real, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { return result }
        guard fstat(dir, &st) == 0, st.st_dev == device else { close(dir); return result } // another disk is mounted here
        result.changed = date(st.st_mtimespec); result.inode = st.st_ino
        let entries = list(dir)
        close(dir)
        counter.add(entries.count)
        let base = path == "/" ? "" : path
        for e in entries where !e.isFolder && (e.links <= 1 || links.first(e.inode)) {
            result.size += e.size
            result.changed = max(result.changed, date(e.changed))
            if e.size >= smallest {
                result.children.append(Node(path: base + "/" + e.name, size: e.size, changed: date(e.changed), inode: e.inode))
            }
        }
        let folders = entries.filter(\.isFolder).map(\.name)
        var found = [Node?](repeating: nil, count: folders.count)
        let inner = { (i: Int) in measure(real + "/" + folders[i], as: base + "/" + folders[i], depth: depth + 1, device: device, smallest: smallest, links: links, counter: counter, skip: skip) }
        if depth < 5, folders.count > 1 {
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: folders.count) { i in let n = inner(i); lock.withLock { found[i] = n } }
        } else {
            for i in folders.indices { found[i] = inner(i) }
        }
        for case let child? in found {
            result.size += child.size
            result.changed = max(result.changed, child.changed)
            if child.size >= smallest { result.children.append(child) }
        }
        if depth > 0, packages.contains((path as NSString).pathExtension.lowercased()) { result.children = []; result.isFolder = false }
        result.children.sort { ($0.size, $1.path) > ($1.size, $0.path) }
        return result
    }

    // MARK: Moving the user's own files to the Trash

    /// Why this can't be moved to the Trash from Headroom, or nil when it can.
    /// Only the user's own files qualify: nothing in the Library, no hidden settings, no repository's insides.
    public func whyKeep(_ path: String) -> String? {
        guard path.hasPrefix(home + "/"), !path.contains("/../"), !path.hasSuffix("/..") else { return "Part of macOS or your apps" }
        let parts = path.dropFirst(home.count + 1).split(separator: "/")
        guard let top = parts.first else { return "Your home folder" }
        if top == "Library" { return "Belongs to your apps" }
        if parts.contains(where: { $0.hasPrefix(".") }) { return "Hidden, so probably settings" }
        var above = (path as NSString).deletingLastPathComponent
        while above.count > home.count {
            if ["HEAD", "objects", "refs"].allSatisfy({ exists(above + "/" + $0) }) { return "Part of a git repository" }
            above = (above as NSString).deletingLastPathComponent
        }
        if (protected + projectFolders).contains(where: { $0 == path || $0.hasPrefix(path + "/") }) || (parts.count == 1 && Self.standardFolders.contains(String(top))) {
            return "One of your main folders"
        }
        if isListed(path) { return "On your Never Touch list" }
        // Inside a photo library, app or similar: removing one piece breaks the whole.
        if parts.dropLast().contains(where: { Self.packages.contains(($0 as NSString).pathExtension.lowercased()) }) { return "Part of something bigger" }
        return nil
    }
    private static let standardFolders: Set<String> = ["Applications", "Public", "Sites", "Creative Cloud Files"]

    /// Moves what the user picked to the Trash, after checking each one again. With `copies`, one of each always stays.
    public func trash(_ nodes: [Node], copies: [Copies] = [], progress: @escaping @Sendable (String) -> Void = { _ in }) async -> [History.Entry] {
        let busy = snapshot?() ?? Busy.snapshot(home: home), run = Date()
        history.trim()
        // A folder brings its contents along.
        let chosen = nodes.filter { n in !nodes.contains { n.path.hasPrefix($0.path + "/") } }
        return chosen.map { node in
            progress(node.name)
            return move(node, tool: .files, run: run, busy: busy) { path in
                whyKeep(path) ?? (hasNewWork(node) ? "Changed since the scan" : nil) ?? (keepsACopy(of: node, in: copies, removing: chosen) ? nil : "The only copy left")
            }
        }
    }

    private func hasNewWork(_ node: Node) -> Bool {
        var st = stat()
        guard lstat(node.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return false } // files are compared exactly in `problem`
        return measureTree(node.path, now: now()).newest > node.changed
    }

    /// One item to the Trash, if `why` gives no reason against it and it is still what the scan saw.
    func move(_ node: Node, tool: Tool, run: Date, busy: Busy, unless why: (String) -> String?) -> History.Entry {
        var entry = History.Entry(run: run, automatic: false, tool: tool, title: node.name, location: node.path, removed: 0)
        entry.problem = why(node.path) ?? problem(moving: node, busy: busy)
        if entry.problem == nil {
            do { entry.trashed = try moveToTrash(node.path); entry.removed = node.size; entry.inode = node.inode } catch {
                entry.problem = access(node.path, W_OK) == 0 ? error.localizedDescription : "Needs an administrator. Move it to the Trash in Finder"
            }
        }
        history.add(entry)
        return entry
    }

    private func problem(moving node: Node, busy: Busy) -> String? {
        let parent = (node.path as NSString).deletingLastPathComponent
        var st = stat()
        guard lstat(node.path, &st) == 0 else { return "No longer there" }
        guard canonical(parent) == parent else { return "Moved since the scan" }
        guard st.st_ino == node.inode else { return "Changed since the scan" }
        if !node.isFolder, st.st_mode & S_IFMT == S_IFREG, date(st.st_mtimespec) != node.changed { return "Changed since the scan" }
        if !busy.reliable { return "Couldn’t check whether it’s in use" }
        return busy.uses(node.path) ? "In use" : nil
    }

    func moveToTrash(_ path: String) throws -> String {
        if system {
            var result: NSURL?
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &result)
            return result?.path ?? ""
        }
        // A test home has its own Trash.
        let bin = home + "/.Trash", target = bin + "/" + UUID().uuidString + "-" + (path as NSString).lastPathComponent
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: path, toPath: target)
        return target
    }

    /// Returns something from the Trash to where it was. Never replaces what is there now.
    public func putBack(_ entry: History.Entry) -> String? {
        guard let from = entry.trashed, entry.canPutBack else { return "It’s no longer in the Trash" }
        guard !exists(entry.location) else { return "Something else is there now" }
        do {
            try FileManager.default.createDirectory(atPath: (entry.location as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try FileManager.default.moveItem(atPath: from, toPath: entry.location)
            return nil
        } catch { return error.localizedDescription }
    }
}
