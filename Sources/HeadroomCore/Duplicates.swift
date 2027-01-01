import CryptoKit
import Foundation

/// Files with exactly the same contents.
public struct Copies: Identifiable, Sendable {
    public var id: String
    public var files: [Node]
    /// What deleting all but one would free.
    public var extra: Int64 { files.reduce(0) { $0 + $1.size } - (files.map(\.size).max() ?? 0) }

    /// All but the one most worth keeping: not in Downloads or on the Desktop, then the oldest.
    public func extras(home: String) -> [Node] {
        let passing = { (n: Node) in [home + "/Downloads/", home + "/Desktop/"].contains(where: n.path.hasPrefix) ? 1 : 0 }
        return Array(files.sorted { (passing($0), $0.changed, $0.path) < (passing($1), $1.changed, $1.path) }.dropFirst())
    }
}

extension Sweeper {
    /// Compares the user's own files on the map: by length, then a sample, then every byte.
    public func duplicates(in map: Node, atLeast size: Int64 = Sweeper.smallestOnMap) async -> [Copies] {
        var byLength: [Int64: [Node]] = [:]
        for file in map.largeFiles(atLeast: size, in: self) {
            var st = stat()
            if lstat(file.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG { byLength[Int64(st.st_size), default: []].append(file) }
        }
        let groups = byLength.values.filter { $0.count > 1 }
        return await withTaskGroup(of: [Copies].self) { work in
            var waiting = groups.makeIterator(), found: [Copies] = []
            func start() { if let group = waiting.next() { work.addTask { Self.same(group) } } }
            for _ in 0..<4 { start() }
            for await some in work { found += some; start() }
            return found.sorted { ($0.extra, $1.id) > ($1.extra, $0.id) }
        }
    }

    private static func same(_ files: [Node]) -> [Copies] {
        func split(_ files: [Node], _ key: (String) -> String?) -> [(String, [Node])] {
            Dictionary(grouping: files.compactMap { f in key(f.path).map { ($0, f) } }, by: \.0).map { ($0.key, $0.value.map(\.1)) }.filter { $0.1.count > 1 }
        }
        return split(files, { hash($0, whole: false) }).flatMap { split($0.1, { hash($0, whole: true) }) }.compactMap { id, files in
            // macOS can copy a file without using more space. Deleting such a copy would free nothing.
            var seen = Set<UInt64>()
            let separate = files.filter { f in cloneID(f.path).map { seen.insert($0).inserted } ?? true }
            return separate.count > 1 ? Copies(id: id, files: separate) : nil
        }
    }

    private static func hash(_ path: String, whole: Bool) -> String? {
        guard !Task.isCancelled, let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        var sha = SHA256()
        do {
            if whole {
                while let part = try autoreleasepool(invoking: { try file.read(upToCount: 4 << 20) }), !part.isEmpty { sha.update(data: part) }
            } else {
                let end = try file.seekToEnd()
                for at in [0, end / 2, end > 65536 ? end - 65536 : 0] { try file.seek(toOffset: at); sha.update(data: try file.read(upToCount: 65536) ?? Data()) }
            }
        } catch { return nil }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func cloneID(_ path: String) -> UInt64? {
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.forkattr = attrgroup_t(ATTR_CMNEXT_CLONEID)
        var buffer = [UInt8](repeating: 0, count: 16)
        guard getattrlist(path, &wanted, &buffer, buffer.count, UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW)) == 0 else { return nil }
        let id = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt64.self) }
        return id == 0 ? nil : id
    }

    /// Whether another copy stays behind, unchanged since it was compared.
    func keepsACopy(of node: Node, in copies: [Copies], removing chosen: [Node]) -> Bool {
        guard let group = copies.first(where: { $0.files.contains { $0.path == node.path } }) else { return true }
        // Edited since it was compared, so it may not be a copy any more.
        guard group.files.contains(where: { $0.path == node.path && $0.inode == node.inode && $0.changed == node.changed }) else { return false }
        return group.files.contains { other in
            var st = stat()
            return !chosen.contains { $0.path == other.path || other.path.hasPrefix($0.path + "/") }
                && lstat(other.path, &st) == 0 && st.st_ino == other.inode && date(st.st_mtimespec) == other.changed
        }
    }
}
