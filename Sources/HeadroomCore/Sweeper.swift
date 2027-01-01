import Foundation

public struct Sweeper: Sendable {
    public let home: String
    let projectFolders: [String]
    /// Paths the user never wants touched, nor anything above or inside them. Asked each time, so a change counts at once.
    let neverTouch: @Sendable () -> [String]
    public var history: History { History(home: home) }
    /// False when pointed at a test home: skip everything that lives outside it.
    let system: Bool
    var now: @Sendable () -> Date = { Date() }
    var snapshot: (@Sendable () -> Busy)?

    static let smallest: Int64 = 10_000_000
    var smallest = Sweeper.smallest

    public init(projectFolders extra: [String] = [], neverTouch: @escaping @Sendable () -> [String] = { [] }) {
        let override = ProcessInfo.processInfo.environment["HEADROOM_HOME"]
        self.init(home: override ?? NSHomeDirectory(), extra: extra, neverTouch: neverTouch, system: override == nil)
    }

    init(home: String, extra: [String] = [], neverTouch: @escaping @Sendable () -> [String] = { [] }, system: Bool) {
        let home = canonical(home) ?? home
        self.neverTouch = neverTouch
        self.home = home
        self.system = system
        var folders: [String] = []
        for path in Rules.commonProjectFolders.map({ home + "/" + $0 }) + extra {
            guard let real = canonical(path), isRealFolder(real), Self.canHoldProjects(real, home: home), !folders.contains(real) else { continue }
            folders.append(real)
        }
        // A folder inside another one is already covered.
        projectFolders = folders.filter { f in !folders.contains { f.hasPrefix($0 + "/") } }
    }

    public static func canHoldProjects(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        guard let real = canonical(path) else { return false }
        let outside = ["/System", "/Library", "/usr", "/bin", "/sbin", "/private", "/opt", "/Applications"].contains { real == $0 || real.hasPrefix($0 + "/") }
        if real.hasPrefix(home + "/") { return !real.hasPrefix(home + "/Library") }
        return !outside && real != "/" && real != "/Users" && real != home
    }

    /// Finds and measures everything, reporting each item as it is ready.
    public func scan(found: @escaping @Sendable (Item) -> Void) async {
        let busy = snapshot?() ?? Busy.snapshot(home: home)
        await withTaskGroup(of: [Item].self) { sources in
            sources.addTask { Rules.fixed(home: home, projects: projectFolders) }
            for folder in projectFolders {
                for project in children(folder) where isRealFolder(project) {
                    sources.addTask { Rules.project(project, in: folder) }
                }
            }
            if system {
                sources.addTask { Rules.temporary() }
                sources.addTask { Machines.items(home: home) }
            }
            await withTaskGroup(of: Void.self) { sizing in
                var running = 0
                for await items in sources {
                    for item in items {
                        if running >= 8 { await sizing.next(); running -= 1 }
                        running += 1
                        sizing.addTask {
                            let measured = measure(item, busy: busy)
                            if measured.size >= smallest, !Task.isCancelled { found(measured) }
                        }
                    }
                }
            }
        }
    }

    // MARK: Safety

    /// Folders that must survive whatever the rules say.
    var protected: [String] {
        ["", "/Library", "/Documents", "/Desktop", "/Pictures", "/Movies", "/Music", "/Downloads", "/.ssh", "/.gnupg", "/.config",
         "/.claude/projects", "/Library/Keychains", "/Library/Mail", "/Library/Messages", "/Library/Mobile Documents"].map { home + $0 }
    }

    func isAllowed(_ path: String, below root: String) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        return root.count > 1 && root != home
            && path.hasPrefix(root + "/") && !path.contains("/../") && !path.hasSuffix("/..")
            && canonical(root) == root && canonical(parent) == parent
            && !(protected + projectFolders).contains { $0 == path || $0.hasPrefix(path + "/") }
    }

    /// On the Never Touch list, inside something on it, or holding something on it.
    func isListed(_ path: String) -> Bool {
        let path = comparable(path)
        return neverTouch().contains { let kept = comparable(canonical($0) ?? $0); return kept.hasPrefix(path) || path.hasPrefix(kept) }
    }

    /// Takes out whatever is on the Never Touch list.
    public func protect(_ original: Item) -> Item {
        guard original.blocked == nil, original.candidates.contains(where: isListed) else { return original }
        var item = original
        item.units.removeAll { isListed($0.path) }
        if item.units.isEmpty || item.allOrNothing || item.action != .remove {
            item.units = []; item.blocked = "On your Never Touch list"; item.preselected = false
        } else {
            item.size = item.units.reduce(0) { $0 + $1.size }
        }
        return item
    }

    /// Works out what may be deleted right now. The scan and the deletion both go through here.
    func measure(_ item: Item, busy: Busy) -> Item { protect(check(item, busy: busy)) }

    private func check(_ original: Item, busy: Busy) -> Item {
        var item = original
        item.units = []; item.size = 0; item.lastUsed = nil; item.blocked = nil; item.warning = nil; item.preselected = false
        switch item.action {
        case .simulator, .runtime, .colima, .docker: return Machines.measure(item, busy: busy, now: now())
        case .remove, .worktree: break
        }

        var kept: String?, size: Int64 = 0, keptCheckout = false
        if let job = item.jobState, Rules.finishedJob(job) == nil { item.blocked = "The job is running again"; return item }
        let now = now()
        for path in item.candidates {
            var st = stat()
            guard lstat(path, &st) == 0 else { continue }
            guard isAllowed(path, below: item.root) else { kept = "Outside the expected folder"; continue }
            if item.isBuildFolder, let reason = buildProblem(path) { kept = reason; continue }
            if item.isProjectLog, let reason = gitProblem(path, needsRepository: true) { kept = reason; continue }
            let m = measureTree(path, now: now, arrival: item.isTemporary)
            size += m.size
            let recent = now.timeIntervalSince(m.newest) < item.idle
            if m.newest > item.lastUsed ?? .distantPast { item.lastUsed = m.newest }
            if m.crossesMount { kept = "Holds a mounted disk" }
            else if m.hasCredentials { kept = "Holds Godot signing passwords" }
            else if m.unreadable { kept = "Headroom can’t read all of it" }
            else if item.skipCheckouts && (m.hasCheckout || m.nestedCheckout) { kept = "Holds a git checkout"; keptCheckout = true }
            else if item.tool == .worktrees && m.nestedCheckout { kept = "Holds another git checkout" }
            else if item.isTemporary && m.hasSocket { kept = "In use" }
            else if busy.uses(path) { kept = busy.reliable ? "In use" : "Couldn’t check whether it’s in use" }
            else if item.isBuildFolder, runsInProject(path, below: item.root, busy: busy) { kept = "A program is running in this project" }
            else if recent {
                kept = item.idle > 86400 ? "Changed in the last three days" : item.idle > 3600 ? "Changed today" : "Changed in the last hour"
            } else {
                item.units.append(Unit(path: path, size: m.size))
            }
        }
        if let kept, item.units.isEmpty || item.allOrNothing { item.units = []; item.blocked = kept }
        if keptCheckout, item.blocked == nil, item.tier == .review { item.warning = "Keeps the folders that hold git checkouts" }
        if case .worktree(let gitDir) = item.action, item.blocked == nil, let path = item.candidates.first {
            checkWorktree(path, gitDir: gitDir, item: &item)
        }
        if item.blocked != nil { item.units = []; item.size = size }
        else { item.size = item.units.reduce(0) { $0 + $1.size } }
        item.preselected = item.tier == .safe && item.blocked == nil && !item.units.isEmpty
            && (item.fresh == 0 || now.timeIntervalSince(item.lastUsed ?? .distantPast) >= item.fresh)
        return item
    }

    private func git(_ arguments: [String]) -> Output {
        // Never let a repository's own config start a program.
        run("git", ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "status.showUntrackedFiles=normal"] + arguments, timeout: 600)
    }

    /// A program is running in the build folder's own project, or was started from a folder above it.
    private func runsInProject(_ path: String, below root: String, busy: Busy) -> Bool {
        var dir = (path as NSString).deletingLastPathComponent
        if busy.runs(in: dir) { return true }
        while dir.hasPrefix(root + "/") {
            if busy.starts(in: dir) { return true }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return false
    }

    private func buildProblem(_ path: String) -> String? {
        let name = (path as NSString).lastPathComponent, parent = (path as NSString).deletingLastPathComponent
        guard let build = Rules.builds[name], isRealFolder(path), build.proof(path, parent) else { return "Not a build folder" }
        return gitProblem(path, needsRepository: false)
    }

    /// Why git would miss this path, or nil when git ignores it and tracks nothing inside.
    private func gitProblem(_ path: String, needsRepository: Bool) -> String? {
        let name = (path as NSString).lastPathComponent, parent = (path as NSString).deletingLastPathComponent
        var dir = parent
        while dir.count > 1, !exists(dir + "/.git") { dir = (dir as NSString).deletingLastPathComponent }
        guard dir.count > 1 else { return needsRepository ? "Not in a git repository" : nil }
        let tracked = git(["-C", parent, "ls-files", "--", name])
        guard tracked.status == 0, tracked.text.isEmpty else { return "Holds files tracked by git" }
        return git(["-C", parent, "check-ignore", "-q", "--", name]).status == 0 ? nil : "Not ignored by git"
    }

    private func checkWorktree(_ path: String, gitDir: String, item: inout Item) {
        guard Rules.linkedGitDir(path + "/.git") == gitDir else { item.blocked = "Not a linked worktree"; return }
        let inner = git(["-C", path, "rev-parse", "--absolute-git-dir"])
        let status = git(["-C", path, "status", "--porcelain", "-z", "--ignored", "--untracked-files=normal", "--ignore-submodules=none"])
        let hidden = git(["-C", path, "ls-files", "-v"])
        guard inner.status == 0, status.status == 0, hidden.status == 0 else { item.blocked = "Git can’t read it"; return }
        if exists(inner.text.trimmingCharacters(in: .newlines) + "/locked") { item.blocked = "Locked"; return }
        // Files marked skip-worktree or assume-unchanged can hold edits that status never mentions.
        if hidden.text.split(separator: "\n").contains(where: { $0.first == "S" || $0.first?.isLowercase == true }) {
            item.blocked = "Has files git was told not to check"; return
        }
        let lines = status.text.split(separator: "\0")
        let changes = lines.filter { !$0.hasPrefix("!! ") }.count
        if changes > 0 { item.blocked = changes == 1 ? "1 uncommitted change" : "\(changes) uncommitted changes"; return }

        let attached = git(["-C", path, "symbolic-ref", "-q", "HEAD"]).status == 0
        let elsewhere = attached ? ["--remotes"] : ["--branches", "--remotes", "--tags"]
        let ahead = git(["-C", path, "rev-list", "--count", "HEAD", "--not"] + elsewhere)
        guard ahead.status == 0, let count = Int(ahead.text.trimmingCharacters(in: .whitespacesAndNewlines)) else { item.blocked = "Git can’t read it"; return }
        if count > 0, !attached { item.blocked = count == 1 ? "1 commit on no branch" : "\(count) commits on no branch"; return }

        // Ignored files such as .env vanish with the worktree, so name the ones that aren't build output.
        let ignored = lines.filter { $0.hasPrefix("!! ") }.map { String($0.dropFirst(3)) }.filter { entry in
            let full = path + "/" + (entry.hasSuffix("/") ? String(entry.dropLast()) : entry)
            let name = (full as NSString).lastPathComponent
            if [".DS_Store", "__pycache__"].contains(name) { return false }
            guard let build = Rules.builds[name], build.tier == .safe || name == "node_modules" else { return true }
            return !build.proof(full, (full as NSString).deletingLastPathComponent)
        }
        var notes: [String] = []
        if count > 0 { notes.append("\(count) unpushed \(count == 1 ? "commit" : "commits") (kept on its branch)") }
        if !ignored.isEmpty { notes.append("also deletes " + ignored.prefix(3).joined(separator: ", ") + (ignored.count > 3 ? " and \(ignored.count - 3) more" : "")) }
        if !notes.isEmpty { item.warning = notes.joined(separator: "; ") }
    }

    // MARK: Cleaning

    public struct Outcome: Sendable, Identifiable {
        public var id: String { item.id }
        public var item: Item
        public var removed: Int64
        public var problem: String?
    }

    /// Checks every item again, then deletes what still passes. Stops early once `wanted` says no.
    public func clean(_ items: [Item], automatic: Bool = false, wanted: @Sendable () async -> Bool = { true },
                      progress: @escaping @Sendable (Item) -> Void) async -> [Outcome] {
        // Worktrees go first: deleting a build folder inside one would make it look recently changed.
        let isWorktree: (Item) -> Bool = { if case .worktree = $0.action { return true } else { return false } }
        let ordered = items.filter(isWorktree) + items.filter { !isWorktree($0) }
        var busy = snapshot?() ?? Busy.snapshot(home: home), checked = Date()
        var outcomes: [Outcome] = []
        let history = history, run = Date()
        history.trim()
        func finish(_ outcome: Outcome) {
            outcomes.append(outcome)
            let item = outcome.item
            history.add(.init(run: run, automatic: automatic, tool: item.tool, title: item.title, location: item.location, removed: outcome.removed, problem: outcome.problem,
                              paths: outcome.removed > 0 ? item.units.prefix(200).map(\.path) : nil))
        }
        for item in ordered {
            guard await wanted() else { break }
            progress(item)
            // A long clean must notice programs that start partway through.
            if Date().timeIntervalSince(checked) > 5 { busy = snapshot?() ?? Busy.snapshot(home: home); checked = Date() }
            var fresh = measure(item, busy: busy)
            if fresh.action == .remove, fresh.blocked == nil {
                // Delete only what was on screen, not what has become deletable since.
                let shown = Set(item.units.map(\.path))
                fresh.units.removeAll { !shown.contains($0.path) }
                fresh.size = fresh.units.reduce(0) { $0 + $1.size }
            }
            if let reason = fresh.blocked { finish(Outcome(item: item, removed: 0, problem: reason)); continue }
            // Already gone, usually along with the worktree it was in.
            if fresh.units.isEmpty, fresh.action == .remove { finish(Outcome(item: item, removed: 0)); continue }
            if fresh.warning != item.warning || (item.preselected && !fresh.preselected) {
                finish(Outcome(item: item, removed: 0, problem: "Changed since the scan")); continue
            }
            finish(remove(fresh))
        }
        return outcomes
    }

    private func remove(_ item: Item) -> Outcome {
        func result(_ o: Output) -> Outcome {
            let why = o.error.trimmingCharacters(in: .whitespacesAndNewlines)
            return Outcome(item: item, removed: o.status == 0 ? item.size : 0, problem: o.status == 0 ? nil : why.isEmpty ? "The command failed" : why)
        }
        switch item.action {
        case .worktree(let gitDir):
            guard let path = item.units.first?.path else { return Outcome(item: item, removed: 0) }
            return result(git(["--git-dir=" + gitDir, "worktree", "remove", path]))
        case .simulator(let udid): return result(run("xcrun", ["simctl", "delete", udid], timeout: 300))
        case .runtime(let id): return result(run("xcrun", ["simctl", "runtime", "delete", id], timeout: 300))
        case .docker(let kind):
            let out = Machines.docker([kind, "prune", "--all", "--force", "--filter", "until=24h"], timeout: 600)
            guard out?.status == 0 else { return result(out ?? Output(status: -1, text: "", error: "Docker isn’t running on this Mac")) }
            // Some of it was too new to go, so ask what is left.
            let removed = max(item.size - (Machines.dockerSize(kind) ?? 0), 0)
            return Outcome(item: item, removed: removed, problem: removed == 0 ? "Made or used in the last day" : nil)
        case .colima: return result(run("colima", ["delete", "--data", "--force"], timeout: 300))
        case .remove:
            var removed: Int64 = 0, problem: String?
            for unit in item.units where isAllowed(unit.path, below: item.root) && !isListed(unit.path) {
                do { try FileManager.default.removeItem(atPath: unit.path); removed += unit.size } catch {
                    // Go's module cache is read-only. -P keeps chmod from following symlinks.
                    _ = run("chmod", ["-RP", "u+w", unit.path], timeout: 300)
                    do { try FileManager.default.removeItem(atPath: unit.path); removed += unit.size }
                    catch { if exists(unit.path) { problem = error.localizedDescription } }
                }
            }
            return Outcome(item: item, removed: removed, problem: problem)
        }
    }
}
