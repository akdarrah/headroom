import HeadroomCore
import SwiftUI
import UserNotifications

extension Sweeper {
    /// The real Mac, with the user's settings.
    static func configured() -> Sweeper {
        Sweeper(projectFolders: UserDefaults.standard.stringArray(forKey: "projectFolders") ?? [],
                neverTouch: { UserDefaults.standard.stringArray(forKey: "neverTouch") ?? [] })
    }
}

@MainActor @Observable
final class Store {
    enum Phase: Equatable { case ready, scanning, cleaning(String) }

    private(set) var disk = Disk.current()
    private(set) var items: [Item] = []
    private(set) var phase = Phase.ready
    private(set) var outcomes: [Sweeper.Outcome] = []
    private(set) var hasScanned = false
    private(set) var selected: Set<String> = []
    /// Items the user turned off stay off, across scans and launches.
    private var unchecked = Set(UserDefaults.standard.stringArray(forKey: "unchecked") ?? [])
    private var scanAgain = false

    func select(_ item: Item, _ on: Bool) {
        if on { selected.insert(item.id) } else { selected.remove(item.id) }
        guard item.tier == .safe else { return }
        if on { unchecked.remove(item.id) } else { unchecked.insert(item.id) }
        UserDefaults.standard.set(Array(unchecked), forKey: "unchecked")
    }

    private let sweeper: () -> Sweeper
    /// The delete question is on screen.
    var confirming = false
    @ObservationIgnored private var lastActive = Date.distantPast
    /// Nobody has used Headroom for ten minutes, so an automatic clean can't pull the list from under them.
    @ObservationIgnored lazy var isUnattended: () -> Bool = { [unowned self] in
        !NSApp.isActive && Date().timeIntervalSince(lastActive) > 600
    }

    /// Tests pass their own sweeper so they can never reach the real home folder.
    init(sweeper: @escaping () -> Sweeper = Sweeper.configured) {
        self.sweeper = sweeper
        UserDefaults.standard.register(defaults: ["warnBelow": Self.defaultWarning])
        checkSpace()
        // ponytail: polling is enough for a number that only matters when it gets low
        Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkSpace()
                self?.cleanIfDue()
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lastActive = Date() }
        }
    }

    var chosen: [Item] { items.filter { selected.contains($0.id) && $0.blocked == nil } }
    var chosenSize: Int64 { totalSize(chosen) }
    var safeSize: Int64 { totalSize(items.filter { $0.tier == .safe && $0.blocked == nil }) }
    var reviewSize: Int64 { totalSize(items.filter { $0.blocked == nil }) - safeSize }
    var skipped: [Sweeper.Outcome] { outcomes.filter { $0.problem != nil } }
    var removed: Int64 { outcomes.reduce(0) { $0 + $1.removed } }

    /// Names everything the user added from Review First and what each one costs.
    var confirmation: String {
        let lost = chosen.filter { $0.tier == .review }
            .sorted { $0.warning != nil && $1.warning == nil }
            .map { "• \($0.title): \($0.warning ?? $0.detail)" }
        guard !lost.isEmpty else { return "Only caches, build output, old logs and old temporary files are selected. You can’t undo this." }
        let names = lost.prefix(8).joined(separator: "\n") + (lost.count > 8 ? "\nand \(lost.count - 8) more" : "")
        return "This includes items you chose from Review First:\n\n\(names)\n\nYou can’t undo this."
    }

    /// The ID includes the tier: both list sections can show the same tool, and List mixes up rows that share an ID.
    struct Group: Identifiable { var tier: Tier; var tool: Tool; var items: [Item]; var size: Int64; var id: String { tier.rawValue + tool.rawValue } }

    func groups(_ tier: Tier) -> [Group] {
        Dictionary(grouping: items.filter { $0.tier == tier }, by: \.tool)
            .map { tool, items in
                let sorted = items.sorted { ($0.blocked == nil ? 0 : 1, -$0.size, $0.id) < ($1.blocked == nil ? 0 : 1, -$1.size, $1.id) }
                return Group(tier: tier, tool: tool, items: sorted, size: totalSize(sorted.filter { $0.blocked == nil }))
            }
            .sorted { ($0.size, $1.tool.rawValue) > ($1.size, $0.tool.rawValue) }
    }

    func scan() {
        guard phase == .ready else { scanAgain = true; return }
        outcomes = []
        phase = .scanning // now, so a second press cannot start another scan
        Task { await rescan() }
    }

    private func rescan() async {
        scanAgain = false
        phase = .scanning
        items = []; selected = []
        let (stream, feed) = AsyncStream.makeStream(of: Item.self)
        let sweeper = self.sweeper()
        Task.detached { await sweeper.scan { feed.yield($0) }; feed.finish() }
        for await item in stream {
            items.append(item)
            if item.preselected, !unchecked.contains(item.id) { selected.insert(item.id) }
        }
        hasScanned = true
        checkSpace()
        if scanAgain { return await rescan() }
        phase = .ready
    }

    func clean() {
        let chosen = chosen
        guard phase == .ready, !chosen.isEmpty else { return }
        phase = .cleaning("")
        Task { await delete(chosen) }
    }

    private func delete(_ chosen: [Item], automatic: Bool = false, wanted: @escaping @Sendable () async -> Bool = { true }) async {
        phase = .cleaning("")
        outcomes = []
        let sweeper = self.sweeper()
        outcomes = await Task.detached {
            await sweeper.clean(chosen, automatic: automatic, wanted: wanted) { item in Task { @MainActor in self.report(item) } }
        }.value
        await rescan()
    }

    // MARK: Choosing for a goal

    /// What Headroom would select by itself, without what the user turned off.
    private var suggested: [Item] { items.filter { $0.preselected && !unchecked.contains($0.id) } }
    var suggestedSize: Int64 { totalSize(suggested) }

    /// Only this selection changes: what the user turned off for good stays as it was.
    func select(freeing goal: Int64) { selected = Set(pick(suggested, freeing: goal).map(\.id)) }

    // MARK: Never touch

    private(set) var kept = UserDefaults.standard.stringArray(forKey: "neverTouch") ?? [] {
        didSet { UserDefaults.standard.set(kept, forKey: "neverTouch") }
    }

    func allow(_ folder: String) { kept.removeAll { $0 == folder }; scan() }

    func neverTouch(_ folder: String) {
        if !kept.contains(folder) { kept.append(folder) }
        let sweeper = self.sweeper()
        items = items.map(sweeper.protect)
    }

    // MARK: Automatic cleaning

    var history: [History.Run] { sweeper().history.runs() }

    private func cleanIfDue() {
        Task { await cleanAutomatically() }
    }

    /// Off unless the user turned it on. Scans first, then deletes only what is safe with nobody watching.
    func cleanAutomatically() async {
        let defaults = UserDefaults.standard
        let schedule = Schedule(rawValue: defaults.string(forKey: "automatic") ?? "") ?? .never
        let last = defaults.object(forKey: "lastAutomatic") as? Date
        guard phase == .ready, !confirming, isUnattended(), schedule.isDue(last: last, isLow: isLow) else { return }
        defaults.set(Date(), forKey: "lastAutomatic") // first, so a crash can't make it run again and again
        outcomes = []
        await rescan()
        // Someone came back, or changed their mind, while it was looking. Try again later.
        guard !confirming, isUnattended(), defaults.string(forKey: "automatic") == schedule.rawValue else {
            defaults.set(last, forKey: "lastAutomatic"); return
        }
        let chosen = items.filter { $0.unattended && !unchecked.contains($0.id) }
        guard !chosen.isEmpty else { return }
        // Stops partway when someone comes back or turns it off.
        await delete(chosen, automatic: true) { @MainActor in
            self.isUnattended() && UserDefaults.standard.string(forKey: "automatic") == schedule.rawValue
        }
        if removed > 0 {
            notify("cleaned", "Headroom freed \(removed.size)", "It cleared caches, build output and old files. See History for the list.")
        }
    }

    private func report(_ item: Item) {
        if case .cleaning = phase { phase = .cleaning(item.title) }
    }

    func dismissOutcome() { outcomes = [] }

    // MARK: Low space

    static let defaultWarning = 20
    private var warning: Int64 { Int64(UserDefaults.standard.integer(forKey: "warnBelow")) * 1_000_000_000 }
    var isLow: Bool { disk.free < warning }

    func checkSpace() {
        disk = Disk.current()
        let defaults = UserDefaults.standard
        let last = defaults.object(forKey: "lastWarned") as? Date ?? .distantPast
        guard isLow, Bundle.main.bundleIdentifier != nil, Date().timeIntervalSince(last) > 86400 else { return }
        defaults.set(Date(), forKey: "lastWarned")
        notify("low-space", "Your disk is almost full", "\(disk.free.size) left. Open Headroom to see what you can clear.")
    }

    private func notify(_ id: String, _ title: String, _ body: String) {
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundlePath.hasSuffix(".app") else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }
}
