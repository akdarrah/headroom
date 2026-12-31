import Foundation

/// A snapshot of every path something on this Mac is using.
struct Busy: Sendable {
    private var paths: [String] = []   // sorted
    private var commands: [UInt8] = []
    /// False when the check itself failed; then everything counts as in use.
    private(set) var reliable = true

    init(paths: [String], commands: String = "") {
        self.paths = paths.sorted()
        self.commands = Array(commands.utf8)
    }

    static var broken: Busy { var b = Busy(paths: []); b.reliable = false; return b }

    static func snapshot(home: String) -> Busy {
        var open = Output(status: -1, text: "", error: ""), ps = open
        DispatchQueue.concurrentPerform(iterations: 2) { i in
            // lsof exits 1 for harmless warnings, so judge it by its output.
            if i == 0 { open = run("lsof", ["-nPw", "-a", "-u", String(getuid()), "-p", "^\(getpid())", "-Fn"]) }
            else { ps = run("ps", ["-axww", "-o", "args="]) }
        }
        var paths = open.text.split(separator: "\n").compactMap { $0.hasPrefix("n/") ? String($0.dropFirst()) : nil }
        let working = open.status != -1 && !paths.isEmpty && ps.status == 0
        for bin in [home + "/.local/bin", home + "/bin", "/usr/local/bin", "/opt/homebrew/bin"] {
            for link in children(bin) where (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) != nil {
                if let target = canonical(link) { paths.append(target) }
            }
        }
        var agents = ""
        for plist in children(home + "/Library/LaunchAgents") where plist.hasSuffix(".plist") {
            if let data = FileManager.default.contents(atPath: plist),
               let object = try? PropertyListSerialization.propertyList(from: data, format: nil) { agents += "\n\(object)" }
        }
        var busy = Busy(paths: Array(Set(paths)), commands: ps.text + agents)
        busy.reliable = working
        return busy
    }

    func uses(_ path: String) -> Bool {
        guard reliable else { return true }
        // First entry >= path; an exact match, or the first child, is found by the two searches.
        for key in [path, path + "/"] {
            var low = 0, high = paths.count
            while low < high {
                let mid = (low + high) / 2
                if paths[mid] < key { low = mid + 1 } else { high = mid }
            }
            if low < paths.count, paths[low] == path || paths[low].hasPrefix(path + "/") { return true }
        }
        return memmem(commands, commands.count, path, path.utf8.count) != nil // far faster than Data.range(of:)
    }
}
