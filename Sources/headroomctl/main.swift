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
let sweeper = Sweeper(projectFolders: defaults?.stringArray(forKey: "projectFolders") ?? [], neverTouch: { UserDefaults(suiteName: app)?.stringArray(forKey: "neverTouch") ?? UserDefaults.standard.stringArray(forKey: "neverTouch") ?? [] })
func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
if CommandLine.arguments.contains("--map") {
    let map = await sweeper.map()
    func show(_ node: Node, _ depth: Int) {
        print(String(repeating: "  ", count: depth) + "\(size(node.size))\t\(node.name)")
        if depth < 2 { for child in node.children.prefix(8) { show(child, depth + 1) } }
    }
    if let i = CommandLine.arguments.firstIndex(of: "--at"), let n = map.find(CommandLine.arguments[i + 1]) { show(n, 0); exit(0) }
    show(map, 0)
    print("\nLarge files:")
    for file in map.largeFiles(atLeast: 50_000_000, in: sweeper).sorted(by: { $0.size > $1.size }).prefix(40) { print("\(size(file.size))\t\(file.path)") }
    exit(0)
}
await sweeper.scan { results.add($0) }
let items = results.sorted
if CommandLine.arguments.contains("--json") {
    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
    print(String(decoding: try encoder.encode(items), as: UTF8.self))
} else {
    for item in items {
        let mark = item.blocked != nil ? "-" : item.preselected ? "x" : " "
        print("[\(mark)] \(size(item.size))\t\(item.tier.rawValue)\t\(item.tool.rawValue): \(item.title)" + (item.blocked ?? item.warning).map { "  (\($0))" }.orEmpty)
    }
    print("\nSelected: \(size(totalSize(items.filter(\.preselected))))   Available to review: \(size(totalSize(items.filter { $0.tier == .review && $0.blocked == nil })))")
}
extension Optional where Wrapped == String { var orEmpty: String { self ?? "" } }
