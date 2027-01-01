import AppKit
import Foundation

/// An installed app with the files it keeps in the Library, or such files whose app is gone.
public struct AppFiles: Identifiable, Sendable {
    public var id: String { path ?? bundleID }
    public var bundleID: String, name: String
    /// Nil when the app is gone.
    public var path: String?
    public var version: String?
    public var lastUsed: Date?
    /// The app itself comes first.
    public var files: [Node] = []
    public var size: Int64 { files.reduce(0) { $0 + $1.size } }
}

extension Sweeper {
    private var appFolders: [String] { (system ? ["/Applications"] : []) + [home + "/Applications"] }

    /// Every app in the Applications folders, without its files measured.
    func installed() -> [AppFiles] {
        appFolders.flatMap(children).flatMap { $0.hasSuffix(".app") ? [$0] : isRealFolder($0) ? children($0) : [] }.compactMap(app)
    }

    private func app(at path: String) -> AppFiles? {
        // Safari and friends only appear to be in /Applications; macOS keeps them elsewhere.
        guard path.hasSuffix(".app"), isRealFolder(path), canonical(path) == path,
              let data = FileManager.default.contents(atPath: path + "/Contents/Info.plist"),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String, Self.isBundleID(id, parts: 2) else { return nil }
        return AppFiles(bundleID: id, name: ((path as NSString).lastPathComponent as NSString).deletingPathExtension, path: path,
                        version: info["CFBundleShortVersionString"] as? String)
    }

    private static func isBundleID(_ text: String, parts: Int) -> Bool {
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        return pieces.count >= parts && pieces.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } }
    }

    /// Where apps keep files named after their bundle ID, and the endings those names can have.
    private static let places: [(folder: String, endings: [String])] = [
        ("Application Support", [""]), ("Caches", ["", ".ShipIt"]), ("Containers", [""]), ("Application Scripts", [""]), ("HTTPStorages", ["", ".binarycookies"]),
        ("WebKit", [""]), ("Logs", [""]), ("Saved Application State", [".savedState"]), ("Preferences", [".plist"]), ("LaunchAgents", [".plist"]),
    ]

    /// Files that carry exactly this bundle ID, or exactly the app's own name.
    private func related(id: String, name: String?) -> [String] {
        let library = home + "/Library/"
        var paths = Self.places.flatMap { place in place.endings.map { library + place.folder + "/" + id + $0 } }
        if let name { paths += ["Application Support", "Caches", "Logs"].map { library + $0 + "/" + name } }
        // `exists` ignores letter case, so ask for the real name.
        let offLimits = offLimits
        paths.removeAll { offLimits.contains(($0 as NSString).deletingLastPathComponent) }
        var seen = Set<String>()
        return paths.compactMap(canonical).filter { path in
            guard seen.insert(path).inserted, !isListed(path) else { return false }
            return canonical((path as NSString).deletingLastPathComponent) == (path as NSString).deletingLastPathComponent && path.hasPrefix(library)
                && Self.places.contains { (path as NSString).deletingLastPathComponent == library + $0.folder }
        }
    }

    private func related(_ app: AppFiles, among all: [AppFiles]) -> [String] {
        let others = all.filter { $0.path != app.path }
        // A second copy, or an app with the same name, still needs the files.
        if others.contains(where: { $0.bundleID.lowercased() == app.bundleID.lowercased() }) { return [] }
        let shared = others.contains { $0.name.lowercased() == app.name.lowercased() }
        return related(id: app.bundleID, name: shared || Self.isSharedName(app.name) ? nil : app.name)
    }

    /// Folders with these names hold more than one app's files.
    private static func isSharedName(_ name: String) -> Bool {
        ["google", "microsoft", "adobe", "apple", "jetbrains", "mozilla", "homebrew", "claude"].contains(name.lowercased())
    }

    /// Installed apps and everything that belongs to each.
    public func apps(found: @escaping @Sendable (AppFiles) -> Void) async {
        let all = installed()
        await withTaskGroup(of: Void.self) { group in
            for app in all where app.path != Bundle.main.bundlePath {
                group.addTask {
                    var app = app
                    app.files = ([app.path!] + related(app, among: all)).map(weigh)
                    if system, let item = MDItemCreate(nil, app.path! as CFString) { app.lastUsed = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date }
                    found(app)
                }
            }
        }
    }

    /// Files of apps that are gone: named like a bundle ID, from a maker with nothing installed, untouched for a month.
    public func leftovers() async -> [AppFiles] {
        var ids: [String: String] = [:]
        let offLimits = offLimits
        for place in Self.places where place.folder != "LaunchAgents" && !offLimits.contains(home + "/Library/" + place.folder) {
            for path in children(home + "/Library/" + place.folder) {
                let name = (path as NSString).lastPathComponent
                guard let ending = place.endings.filter({ name.hasSuffix($0) }).max(by: { $0.count < $1.count }) else { continue }
                let id = String(name.dropLast(ending.count))
                if Self.isBundleID(id, parts: 3) { ids[id.lowercased()] = id }
            }
        }
        let makers = installedMakers()
        return ids.values.compactMap { id in
            guard isGone(id, makers: makers) else { return nil }
            let paths = related(id: id, name: nil)
            let now = now()
            guard paths.allSatisfy({ now.timeIntervalSince(measureTree($0, now: now).newest) > 30 * 86400 }) else { return nil }
            let item = AppFiles(bundleID: id, name: id, files: paths.map(weigh))
            return item.size >= min(smallest, 1_000_000) ? item : nil
        }.sorted { $0.size > $1.size }
    }

    private static func maker(_ id: String) -> String { id.lowercased().split(separator: ".").prefix(2).joined(separator: ".") }
    private func installedMakers() -> Set<String> { Set(installed().map { Self.maker($0.bundleID) }) }

    private func isGone(_ id: String, makers: Set<String>) -> Bool {
        if id.lowercased().hasPrefix("com.apple.") || makers.contains(Self.maker(id)) { return false }
        return !system || NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) == nil // an app kept somewhere else
    }

    private func weigh(_ path: String) -> Node {
        var st = stat()
        guard lstat(path, &st) == 0 else { return Node(path: path) }
        return Node(path: path, size: measureTree(path, now: now()).size, isFolder: st.st_mode & S_IFMT == S_IFDIR,
                    changed: date(st.st_mtimespec), inode: st.st_ino)
    }

    /// Moves apps and the files chosen with them to the Trash. An app goes first: if it has to stay, so do its files.
    public func uninstall(_ apps: [AppFiles], progress: @escaping @Sendable (String) -> Void = { _ in }) async -> [History.Entry] {
        let busy = snapshot?() ?? Busy.snapshot(home: home, onlyPrograms: true), run = Date()
        history.trim()
        var entries: [History.Entry] = []
        for app in apps {
            progress(app.name)
            // Work out again what belongs to it, and move nothing else.
            let all = installed(), allowed: Set<String>
            if let path = app.path {
                guard let now = all.first(where: { $0.path == path }), now.bundleID == app.bundleID, path != Bundle.main.bundlePath else {
                    entries.append(.init(run: run, automatic: false, tool: .apps, title: app.name, location: path, removed: 0, problem: "Changed since the scan")); continue
                }
                allowed = Set([path] + related(now, among: all))
            } else {
                allowed = isGone(app.bundleID, makers: installedMakers()) ? Set(related(id: app.bundleID, name: nil)) : []
            }
            for file in app.files {
                // Apps rewrite their files all the time, so look at each one afresh. What belongs is decided by name.
                var entry = move(weigh(file.path), tool: .apps, run: run, busy: busy) { path in
                    isListed(path) ? "On your Never Touch list" : allowed.contains(path) ? nil : "No longer belongs to an app you’re removing"
                }
                if file.path == app.path, entry.problem == "In use" { entry.problem = "Running. Quit it first" }
                entries.append(entry)
                if file.path == app.path, entry.problem != nil { break }
            }
        }
        return entries
    }
}
