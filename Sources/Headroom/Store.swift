import HeadroomCore
import SwiftUI
import UserNotifications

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
        guard item.preselected else { return }
        if on { unchecked.remove(item.id) } else { unchecked.insert(item.id) }
        UserDefaults.standard.set(Array(unchecked), forKey: "unchecked")
    }

    private let sweeper: () -> Sweeper

    /// Tests pass their own sweeper so they can never reach the real home folder.
    init(sweeper: @escaping () -> Sweeper = {
        Sweeper(projectFolders: UserDefaults.standard.stringArray(forKey: "projectFolders") ?? [])
    }) {
        self.sweeper = sweeper
        UserDefaults.standard.register(defaults: ["warnBelow": Self.defaultWarning])
        checkSpace()
        // ponytail: polling is enough for a number that only matters when it gets low
        Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkSpace() }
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
        outcomes = []
        Task {
            let sweeper = self.sweeper()
            outcomes = await Task.detached {
                await sweeper.clean(chosen) { item in Task { @MainActor in self.report(item) } }
            }.value
            await rescan()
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
        let free = disk.free.size
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = "Your disk is almost full"
            content.body = "\(free) left. Open Headroom to see what you can clear."
            try? await center.add(UNNotificationRequest(identifier: "low-space", content: content, trigger: nil))
        }
    }
}
