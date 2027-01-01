import Foundation

/// Simulators, runtimes and Colima, each removed with its own tool.
enum Machines {
    private static let colimaDisks = ["/.colima/_lima/colima", "/.colima/_lima/_disks/colima"]

    static func items(home: String) -> [Item] {
        var items = (simulators() ?? []).map { device -> Item in
            let folder = (device.dataPath as NSString).deletingLastPathComponent
            var item = Item(id: "sim-" + device.udid, .simulators, device.name, "Apps and data on it are lost.", .review,
                            root: (folder as NSString).deletingLastPathComponent, candidates: [folder])
            item.action = .simulator(udid: device.udid)
            return item
        }
        items += runtimes().filter { $0.deletable }.map { runtime in
            var item = Item(id: "runtime-" + runtime.identifier, .simulators, "\(runtime.platform) \(runtime.version) runtime",
                            "Its simulators stop working until you download it again in Xcode.", .review, root: "/", candidates: [])
            item.action = .runtime(id: runtime.identifier)
            return item
        }
        let usage = exists("/usr/local/bin/docker") || exists("/opt/homebrew/bin/docker") ? dockerUsage() ?? [:] : [:]
        for (kind, type) in dockerTypes where (usage[type] ?? 0) > 0 {
            var item = Item(id: "docker-" + kind, .containers, kind == "builder" ? "Docker build cache" : "Unused Docker images",
                            kind == "builder" ? "The next build of each image takes longer. Anything used in the last day is kept." : "No container uses them. Images made in the last day are kept. Images you built and never pushed must be built again.",
                            .review, root: "/", candidates: [])
            item.action = .docker(kind)
            items.append(item)
        }
        let disks = colimaDisks.map { home + $0 }.filter(isRealFolder)
        if !disks.isEmpty {
            var item = Item(id: "colima", .containers, "Colima", "Deletes every container, image and volume, including databases inside them.",
                            .review, root: home + "/.colima", candidates: disks)
            item.action = .colima
            items.append(item)
        }
        return items
    }

    static func measure(_ original: Item, busy: Busy, now: Date) -> Item {
        var item = original
        switch item.action {
        case .simulator(let udid):
            guard let device = simulators()?.first(where: { $0.udid == udid }) else { item.blocked = "No longer there"; return item }
            item.lastUsed = device.lastUsedAt
            if device.state != "Shutdown" { item.blocked = "Running" }
        case .runtime(let id):
            guard let runtime = runtimes().first(where: { $0.identifier == id }) else { item.blocked = "No longer there"; return item }
            item.lastUsed = runtime.lastUsedAt
            item.size = runtime.sizeBytes ?? 0
            if !busy.reliable { item.blocked = "Couldn’t check whether it’s in use" }
            else if let devices = simulators() { if devices.contains(where: { $0.state != "Shutdown" }) { item.blocked = "A simulator is running" } }
            else { item.blocked = "Couldn’t check for running simulators" }
        case .docker(let kind):
            guard let size = dockerSize(kind) else { item.blocked = "Docker isn’t answering"; return item }
            item.size = size
            if !busy.reliable { item.blocked = "Couldn’t check whether it’s in use" }
            return item
        case .colima:
            let status = run("colima", ["status"], timeout: 20)
            if status.status == 0 { item.blocked = "Running. Run colima stop first" }
            else if !status.error.contains("not running") { item.blocked = "Couldn’t check whether it’s running" }
        case .remove, .worktree: return item
        }
        for path in item.candidates {
            let m = measureTree(path, now: now)
            item.size += m.size
            if item.blocked == nil { item.units.append(Unit(path: path, size: m.size)) }
            if item.lastUsed == nil { item.lastUsed = m.newest }
            if item.blocked == nil, busy.uses(path) { item.blocked = busy.reliable ? "In use" : "Couldn’t check whether it’s in use" }
        }
        if item.blocked != nil { item.units = [] }
        return item
    }

    private static let dockerTypes = ["builder": "Build Cache", "image": "Images"]

    /// Runs Docker against this Mac's own socket, pinned so neither another context nor a remote builder can step in. Nil when it points elsewhere.
    static func docker(_ arguments: [String], timeout: TimeInterval = 30) -> Output? {
        let host = run("docker", ["context", "inspect", "--format", "{{.Endpoints.docker.Host}}"], timeout: 10).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard host.hasPrefix("unix://") else { return nil }
        return run("docker", arguments, timeout: timeout, extra: ["DOCKER_HOST": host, "BUILDX_BUILDER": "default"])
    }

    /// What Docker says it could free, by type. Nil when it isn't running.
    static func dockerUsage() -> [String: Int64]? {
        guard let out = docker(["system", "df", "--format", "{{json .}}"]), out.status == 0 else { return nil }
        return dockerUsage(out.text)
    }
    static func dockerSize(_ kind: String) -> Int64? { dockerTypes[kind].flatMap { dockerUsage()?[$0] } }
    static func dockerUsage(_ text: String) -> [String: Int64] {
        struct Row: Decodable { var Reclaimable, `Type`: String }
        var sizes: [String: Int64] = [:]
        for line in text.split(separator: "\n") {
            guard let row = try? JSONDecoder().decode(Row.self, from: Data(line.utf8)) else { continue }
            let size = row.Reclaimable.prefix { $0 != " " }, number = size.prefix { $0.isNumber || $0 == "." }
            let scale: [String: Double] = ["B": 1, "kB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12]
            if let n = Double(number), let unit = scale[String(size.dropFirst(number.count))] { sizes[row.Type] = Int64(n * unit) }
        }
        return sizes
    }

    struct Device: Decodable { var udid, name, state, dataPath: String; var lastUsedAt: Date? }
    struct Runtime: Decodable {
        var identifier, version: String; var deletable: Bool; var sizeBytes: Int64?; var lastUsedAt: Date?; var platformIdentifier: String?
        var platform: String {
            let id = platformIdentifier ?? ""
            return id.contains("watch") ? "watchOS" : id.contains("appletv") ? "tvOS" : id.contains("xr") ? "visionOS" : "iOS"
        }
    }

    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    /// Nil when the list could not be read.
    static func simulators() -> [Device]? {
        struct List: Decodable { var devices: [String: [Device]] }
        guard xcodeDeveloperDir != nil else { return nil }
        let list = try? decoder.decode(List.self, from: Data(run("xcrun", ["simctl", "list", "devices", "-j"]).text.utf8))
        return list?.devices.values.flatMap { $0 }
    }

    static func runtimes() -> [Runtime] {
        guard xcodeDeveloperDir != nil else { return [] }
        let list = try? decoder.decode([String: Runtime].self, from: Data(run("xcrun", ["simctl", "runtime", "list", "-j"]).text.utf8))
        return list.map { Array($0.values) } ?? []
    }
}
