import Foundation
import HeadroomCore

// Read-only: prints what Headroom would offer to clear.
final class Results: @unchecked Sendable {
    private let lock = NSLock(); private var items: [Item] = []
    func add(_ i: Item) { lock.withLock { items.append(i) } }
    var sorted: [Item] { lock.withLock { items.sorted { $0.size > $1.size } } }
}
let results = Results()
// Inside the app bundle the app's settings are already the standard ones.
let app = "com.akdarrah.headroom"
let defaults = Bundle.main.bundleIdentifier == app ? UserDefaults.standard : UserDefaults(suiteName: app)
await Sweeper(projectFolders: defaults?.stringArray(forKey: "projectFolders") ?? [], neverTouch: { UserDefaults(suiteName: app)?.stringArray(forKey: "neverTouch") ?? UserDefaults.standard.stringArray(forKey: "neverTouch") ?? [] }).scan { results.add($0) }
let items = results.sorted
if CommandLine.arguments.contains("--json") {
    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
    print(String(decoding: try encoder.encode(items), as: UTF8.self))
} else {
    func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    for item in items {
        let mark = item.blocked != nil ? "-" : item.preselected ? "x" : " "
        print("[\(mark)] \(size(item.size))\t\(item.tier.rawValue)\t\(item.tool.rawValue): \(item.title)" + (item.blocked ?? item.warning).map { "  (\($0))" }.orEmpty)
    }
    print("\nSelected: \(size(totalSize(items.filter(\.preselected))))   Available to review: \(size(totalSize(items.filter { $0.tier == .review && $0.blocked == nil })))")
}
extension Optional where Wrapped == String { var orEmpty: String { self ?? "" } }
