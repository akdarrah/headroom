import Foundation

/// A snapshot of every path something on this Mac is using.
struct Busy: Sendable {
    private var paths: [String] = []   // sorted
    private var commands: [UInt8] = []
    /// Working folders of programs other than shells and Claude sessions.
    private var folders: [String] = []
    /// False when the check itself failed; then everything counts as in use.
    private(set) var reliable = true

    init(paths: [String], commands: String = "", folders: [String] = []) {
        self.paths = paths.map(shortened).sorted()
        self.commands = Array(shortened(commands).utf8)
        self.folders = folders.map(shortened)
    }

    static var broken: Busy { var b = Busy(paths: []); b.reliable = false; return b }

    /// With `onlyPrograms`, a command-line shortcut or login item that points at something does not count as using it.
    static func snapshot(home: String, onlyPrograms: Bool = false) -> Busy {
        var open = Output(status: -1, text: "", error: ""), ps = open
        DispatchQueue.concurrentPerform(iterations: 2) { i in
            // lsof exits 1 for harmless warnings, so judge it by its output.
            if i == 0 { open = run("lsof", ["-nPw", "-a", "-u", String(getuid()), "-p", "^\(getpid())", "-Fcfn"]) }
            else { ps = run("ps", ["-axww", "-o", "args="]) }
        }
        // lsof prints c<command>, then f<descriptor> and n<path> for each file.
        var paths: [String] = [], folders: [String] = [], command = "", isFolder = false
        for line in open.text.split(separator: "\n") {
            let value = String(line.dropFirst())
            switch line.first {
            case "c": command = value
            case "f": isFolder = value == "cwd"
            case "n" where value.hasPrefix("/"):
                paths.append(value)
                if isFolder, !isShell(command) { folders.append(value) }
            default: break
            }
        }
        let working = open.status != -1 && !paths.isEmpty && ps.status == 0
        for bin in [home + "/.local/bin", home + "/bin", home + "/.cargo/bin", "/usr/local/bin", "/opt/homebrew/bin"] where !onlyPrograms {
            for link in children(bin) where (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) != nil {
                if let target = canonical(link) { paths.append(target) }
            }
        }
        var agents = ""
        let launchers = [home + "/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"].flatMap(children)
        for plist in launchers where !onlyPrograms && plist.hasSuffix(".plist") {
            if let data = FileManager.default.contents(atPath: plist),
               let object = try? PropertyListSerialization.propertyList(from: data, format: nil) { agents += "\n" + strings(in: object).joined(separator: "\n") }
        }
        var busy = Busy(paths: Array(Set(paths)), commands: ps.text + agents, folders: folders)
        busy.reliable = working
        return busy
    }

    private static func isShell(_ command: String) -> Bool {
        ["zsh", "bash", "sh", "fish", "login", "tmux", "claude"].contains(command)
            || command.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil // Claude Code runs under its version number
    }

    private static func strings(in object: Any) -> [String] {
        if let text = object as? String { return [text] }
        if let list = object as? [Any] { return list.flatMap(strings) }
        if let map = object as? [String: Any] { return map.values.flatMap(strings) }
        return []
    }

    /// A program is running from inside this folder.
    func runs(in folder: String) -> Bool {
        let folder = shortened(folder)
        return !reliable || folders.contains { $0 == folder || $0.hasPrefix(folder + "/") }
    }

    /// A program was started from exactly this folder, such as the top of a monorepo.
    func starts(in folder: String) -> Bool {
        folders.contains(shortened(folder))
    }

    func uses(_ full: String) -> Bool {
        guard reliable else { return true }
        let path = shortened(full)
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
