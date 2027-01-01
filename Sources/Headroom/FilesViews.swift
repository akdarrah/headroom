import HeadroomCore
import SwiftUI

/// What the bar at the bottom and the question before moving need to know.
struct Picks {
    var size: Int64, lines: [String], paths: [String]
}

/// A path with the home folder as ~, also for the test home in HEADROOM_HOME.
private func shown(_ path: String) -> String {
    guard let home = ProcessInfo.processInfo.environment["HEADROOM_HOME"], path.hasPrefix(home + "/") else { return (path as NSString).abbreviatingWithTildeInPath }
    return "~" + path.dropFirst(home.count)
}

extension FilesStore {
    var filePicks: Picks {
        let chosen = chosen.sorted { $0.size > $1.size }
        return Picks(size: chosenSize, lines: chosen.map { shown($0.path) }, paths: chosen.map(\.path))
    }
}

/// The banners, the bar at the bottom and the question that every page but Clean Up shares.
struct FilesPage<Content: View>: View {
    @Environment(FilesStore.self) private var files
    @AppStorage("hideAccessNote") private var hideAccessNote = false
    @State private var confirming = false
    let waiting: String
    var isReady: Bool
    /// Missing access makes this page's sizes too small.
    var notesAccess = false
    var picks: Picks
    let scan: () -> Void
    let act: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            if notesAccess, !hideAccessNote, !Sweeper.hasFullAccess {
                banner("lock.fill", .secondary, "Headroom skips other apps’ private folders, so some sizes are too small. Full Disk Access lets it see them.") {
                    Link("Open Settings", destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                } dismiss: { hideAccessNote = true }
            }
            if let problem = files.problem { banner("exclamationmark.triangle.fill", .orange, problem) {} }
            if !files.results.isEmpty {
                let size = files.moved.reduce(0) { $0 + $1.removed }
                banner(files.moved.isEmpty ? "info.circle.fill" : "checkmark.circle.fill", files.moved.isEmpty ? .secondary : .green,
                       (files.moved.isEmpty ? "Nothing was moved." : "Moved \(size.size) to the Trash. Empty the Trash to free the space.")
                       + (files.skipped.isEmpty ? "" : " Kept \(files.skipped.count): \(files.skipped[0].title), \(files.skipped[0].problem ?? "").")) {
                    if !files.moved.isEmpty { Button("Put Back") { files.putBack(files.moved) }.controlSize(.small) }
                }
            }
            if isReady {
                content().disabled(files.phase != .ready).opacity(files.phase == .ready ? 1 : 0.5)
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(waiting)
                    Text(progress).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Text(status).font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                Spacer()
                if files.phase != .ready, isReady { ProgressView().controlSize(.small) }
                if !files.picked.isEmpty { Button("Deselect All") { files.picked = [] } }
                Button(files.picked.isEmpty ? "Move to Trash" : "Move \(picks.size.size) to Trash") { confirming = true }
                    .prominent().disabled(files.picked.isEmpty || files.phase != .ready)
            }
            .padding(.horizontal, 16).padding(.vertical, 9)
        }
        .background(.background)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Scan Again", systemImage: "arrow.clockwise") { scan() }.disabled(files.phase != .ready).help("Look again")
            }
        }
        .onAppear { files.picked = [] } // never act on something picked on another page
        .task(id: files.phase == .ready) { if !isReady, files.phase == .ready { scan() } }
        .confirmationDialog("Move \(picks.size.size) to the Trash?", isPresented: $confirming) {
            Button("Move to Trash", action: act)
        } message: { Text(question) }
    }

    private var question: String {
        let names = picks.lines.prefix(8).map { "• \($0)" }.joined(separator: "\n") + (picks.lines.count > 8 ? "\nand \(picks.lines.count - 8) more" : "")
        let synced = picks.paths.contains { FileManager.default.isUbiquitousItem(at: URL(fileURLWithPath: $0)) }
        return names + "\n\nYou can put them back until you empty the Trash." + (synced ? " Some are in iCloud, so they also leave your other devices." : "")
    }
    private var progress: String { if case .scanning(let n) = files.phase, n > 0 { "\(n.formatted()) files so far" } else { "This can take a minute or two." } }
    private var status: String {
        switch files.phase {
        case .scanning(let n): !isReady ? "" : n > 0 ? "Measuring again… \(n.formatted()) files" : "Looking again…"
        case .moving(let name): name.isEmpty ? "Checking what’s in use…" : "Moving \(name)…"
        case .ready: files.picked.isEmpty ? "Nothing selected" : files.picked.count == 1 ? "1 selected" : "\(files.picked.count) selected"
        }
    }

    private func banner(_ symbol: String, _ color: Color, _ text: String, @ViewBuilder action: () -> some View, dismiss: (() -> Void)? = nil) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).lineLimit(3)
            Spacer()
            action()
            Button("Dismiss", systemImage: "xmark") { dismiss?() ?? files.dismiss() }.labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .font(.callout).padding(.horizontal, 16).padding(.vertical, 8).background(color.opacity(0.08))
    }
}

/// A file or folder with a tick box, its size and when it last changed.
struct NodeRow: View {
    @Environment(FilesStore.self) private var files
    let node: Node
    var subtitle: String?
    var open: (() -> Void)?

    var body: some View {
        let reason = files.whyKeep(node)
        HStack(spacing: 9) {
            Toggle(isOn: Binding { files.picked.contains(node.path) } set: { if $0 { files.picked.insert(node.path) } else { files.picked.remove(node.path) } }) {
                Text("Select \(node.name)")
            }
            .labelsHidden().toggleStyle(.checkbox).disabled(reason != nil).help(reason ?? "")
            Image(nsImage: NSWorkspace.shared.icon(forFile: node.path)).resizable().frame(width: 18, height: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(node.name).lineLimit(1).truncationMode(.middle)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
            }
            Spacer(minLength: 12)
            if let reason, open == nil { Text(reason).font(.caption).foregroundStyle(.tertiary) }
            if node.changed.timeIntervalSince1970 > 0 {
                Text(node.changed, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.tertiary).help("Last changed")
            }
            Text(node.size.size).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 70, alignment: .trailing)
            if let open {
                Button("Open \(node.name)", systemImage: "chevron.right", action: open).labelStyle(.iconOnly).buttonStyle(.borderless)
                    .opacity(node.isFolder ? 1 : 0).disabled(!node.isFolder).accessibilityHidden(!node.isFolder)
            }
        }
        .contentShape(.rect)
        .onTapGesture(count: 2) { if node.isFolder { open?() } }
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: node.path)]) }
        }
    }
}

struct LargeFilesView: View {
    enum Order: String, CaseIterable { case size = "Largest", age = "Oldest" }
    @Environment(FilesStore.self) private var files
    @State private var order = Order.size
    @State private var kind = Kind.all

    var body: some View {
        FilesPage(waiting: "Looking for large files…", isReady: files.map != nil, picks: files.filePicks, scan: files.scan, act: { files.moveToTrash() }) {
            let sorted = files.large.filter(kind.matches).sorted { order == .size ? $0.size > $1.size : $0.changed < $1.changed }
            VStack(spacing: 0) {
                HStack {
                    Text("\(sorted.count) files over 50 MB").font(.headline)
                    Text(sorted.reduce(0) { $0 + $1.size }.size).foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Picker("Show", selection: $kind) { ForEach(Kind.allCases, id: \.self) { Text($0.rawValue) } }.labelsHidden().fixedSize()
                        .onChange(of: kind) { files.picked = [] } // nothing picked may be out of sight
                    Picker("Sort by", selection: $order) { ForEach(Order.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).fixedSize()
                }
                .padding(.horizontal, 16).padding(.vertical, 9)
                if sorted.isEmpty {
                    ContentUnavailableView("No Large Files", systemImage: "doc", description: Text(kind == .all ? "Nothing of yours is over 50 MB." : "None of these are over 50 MB."))
                } else {
                    List(sorted) { NodeRow(node: $0, subtitle: shown(($0.path as NSString).deletingLastPathComponent)) }.listStyle(.inset)
                }
            }
        }
    }
}

struct DuplicatesView: View {
    @Environment(FilesStore.self) private var files

    var body: some View {
        FilesPage(waiting: "Comparing your files…", isReady: files.copies != nil, picks: files.filePicks, scan: files.findDuplicates, act: { files.moveToTrash(keepingOne: true) }) {
            let copies = files.copies ?? []
            if copies.isEmpty {
                ContentUnavailableView("No Duplicates", systemImage: "doc.on.doc", description: Text("None of your files over 5 MB are the same."))
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Text(copies.count == 1 ? "1 file has copies" : "\(copies.count) files have copies").font(.headline)
                        Text("\(copies.reduce(0) { $0 + $1.extra }.size) extra").foregroundStyle(.secondary).monospacedDigit()
                        Spacer()
                        Button("Select Extra Copies") { files.picked = Set(copies.flatMap { $0.extras(home: NSHomeDirectory()) }.map(\.path)) }
                            .help("Leaves one of each: the oldest that isn’t in Downloads or on the Desktop")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    List(copies) { group in
                        Section {
                            ForEach(group.files) { NodeRow(node: $0, subtitle: shown(($0.path as NSString).deletingLastPathComponent)) }
                        } header: {
                            HStack { Text("\(group.files.count) copies"); Spacer(); Text("\(group.extra.size) extra").monospacedDigit() }
                        }
                    }
                    .listStyle(.inset)
                }
            }
        }
    }
}

struct AppsView: View {
    @Environment(FilesStore.self) private var files
    @State private var withFiles = true

    var body: some View {
        let chosen = files.chosenApps
        let picks = Picks(size: chosen.reduce(0) { $0 + (withFiles || $1.path == nil ? $1.size : $1.files.first?.size ?? 0) },
                          lines: chosen.map { $0.path == nil ? "\($0.name) (files left behind)" : withFiles && $0.files.count > 1 ? "\($0.name), with its settings and data" : $0.name },
                          paths: [])
        FilesPage(waiting: "Looking through your apps…", isReady: files.apps != nil, notesAccess: true, picks: picks, scan: files.findApps, act: { files.uninstall(withFiles: withFiles) }) {
            VStack(spacing: 0) {
                HStack {
                    Text(files.apps?.count == 1 ? "1 app" : "\(files.apps?.count ?? 0) apps").font(.headline)
                    Spacer()
                    Toggle("Also remove each app’s settings and data", isOn: $withFiles).toggleStyle(.checkbox)
                }
                .padding(.horizontal, 16).padding(.vertical, 9)
                List {
                    Section("Installed") { ForEach(files.apps ?? []) { AppRow(app: $0, withFiles: withFiles) } }
                    if !files.leftovers.isEmpty {
                        Section {
                            ForEach(files.leftovers) { AppRow(app: $0, withFiles: true) }
                        } header: {
                            HStack(spacing: 8) { Text("Left Behind"); Text("No matching app found, and unchanged for a month. May hold things you made.").fontWeight(.regular) }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }
}

private struct AppRow: View {
    @Environment(FilesStore.self) private var files
    let app: AppFiles, withFiles: Bool

    var body: some View {
        DisclosureGroup {
            ForEach(app.files) { file in
                HStack {
                    Text(shown(file.path)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(withFiles || file.path == app.path ? file.size.size : "Kept").monospacedDigit()
                }
                .font(.callout).foregroundStyle(.secondary)
                .contextMenu { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)]) } }
            }
        } label: {
            HStack(spacing: 9) {
                Toggle(isOn: Binding { files.picked.contains(app.id) } set: { if $0 { files.picked.insert(app.id) } else { files.picked.remove(app.id) } }) { Text("Select \(app.name)") }
                    .labelsHidden().toggleStyle(.checkbox)
                if let path = app.path {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 24, height: 24).accessibilityHidden(true)
                } else {
                    Image(systemName: "questionmark.app.dashed").font(.system(size: 18)).foregroundStyle(.secondary).frame(width: 24, height: 24).accessibilityHidden(true)
                }
                Text(app.name).lineLimit(1)
                if let version = app.version { Text(version).font(.caption).foregroundStyle(.tertiary).lineLimit(1) }
                Spacer(minLength: 12)
                if let used = app.lastUsed { Text("Used \(used, format: .relative(presentation: .named))").font(.caption).foregroundStyle(.tertiary) }
                Text(app.size.size).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 70, alignment: .trailing)
            }
            .padding(.vertical, 1)
        }
    }
}

struct DiskMapView: View {
    @Environment(FilesStore.self) private var files

    var body: some View {
        FilesPage(waiting: "Measuring your disk…", isReady: files.map != nil, notesAccess: true, picks: files.filePicks, scan: files.scan, act: { files.moveToTrash() }) {
            if let map = files.map, let node = map.find(files.here) ?? files.map {
                VStack(spacing: 0) {
                    path(to: node, from: map).padding(.horizontal, 16).padding(.vertical, 9)
                    Treemap(node: node) { files.here = $0.path }.frame(minHeight: 150, maxHeight: .infinity).padding(.horizontal, 16).padding(.bottom, 10)
                    List {
                        ForEach(node.children) { child in NodeRow(node: child) { files.here = child.path } }
                        if node.rest > 0 {
                            LabeledContent { Text(node.rest.size).monospacedDigit() } label: { Text(restName(node)) }.foregroundStyle(.secondary)
                        }
                    }
                    .listStyle(.inset).frame(minHeight: 150, maxHeight: .infinity)
                }
            }
        }
    }

    private func restName(_ node: Node) -> String {
        node.path == "/" ? "macOS, snapshots and files Headroom can’t read" : "Smaller items"
    }

    private func path(to node: Node, from map: Node) -> some View {
        var steps = [node]
        while let first = steps.first, first.path != map.path, let parent = map.find((first.path as NSString).deletingLastPathComponent) { steps.insert(parent, at: 0) }
        return HStack(spacing: 4) {
            ForEach(steps) { step in
                if step.path != map.path { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                Button(step.name) { files.here = step.path }.buttonStyle(.plain).lineLimit(1)
                    .fontWeight(step.path == node.path ? .semibold : .regular).foregroundStyle(step.path == node.path ? .primary : .secondary)
            }
            Spacer()
            Text(node.size.size).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

/// Each child as a rectangle, sized by how much it holds. Click a folder to go in.
struct Treemap: View {
    let node: Node
    let open: (Node) -> Void

    var body: some View {
        GeometryReader { space in
            let shown = Array(node.children.prefix(40))
            let rest = node.size - shown.reduce(0) { $0 + $1.size }
            let sizes = (shown.map(\.size) + (rest > 0 ? [rest] : [])).map(Double.init)
            let frames = Self.layout(sizes, in: CGRect(origin: .zero, size: space.size))
            ForEach(frames.indices, id: \.self) { i in
                let child = i < shown.count ? shown[i] : nil, frame = frames[i].insetBy(dx: 1, dy: 1)
                if frame.width > 1, frame.height > 1 {
                    Button { if let child, child.isFolder { open(child) } } label: {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(color(child).gradient.opacity(child == nil ? 0.35 : max(0.9 - Double(i) * 0.05, 0.4)))
                            .overlay(alignment: .topLeading) {
                                if frame.width > 62, frame.height > 30 {
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(child?.name ?? "Other").fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                        Text((child?.size ?? rest).size).monospacedDigit().opacity(0.8).lineLimit(1)
                                    }
                                    .font(.caption).foregroundStyle(.white).padding(6)
                                }
                            }
                    }
                    .buttonStyle(.plain).frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
                    .help("\(child?.name ?? "Everything smaller, or not readable"): \((child?.size ?? rest).size)")
                    .accessibilityLabel("\(child?.name ?? "Other"), \((child?.size ?? rest).size)")
                }
            }
        }
    }

    private func color(_ child: Node?) -> Color { child.map { $0.isFolder ? .blue : .teal } ?? .gray }

    /// Squarified treemap: fills strips along the shorter side, keeping each rectangle as square as it can.
    nonisolated static func layout(_ sizes: [Double], in rect: CGRect) -> [CGRect] {
        let order = sizes.indices.sorted { sizes[$0] > sizes[$1] }, sum = sizes.reduce(0, +)
        var frames = [CGRect](repeating: .zero, count: sizes.count), left = rect, i = 0
        guard sum > 0, rect.width > 0, rect.height > 0 else { return frames }
        let scale = rect.width * rect.height / sum
        while i < order.count {
            let side = min(left.width, left.height)
            guard side > 0 else { break }
            var strip: [Int] = [], area = 0.0, worst = Double.infinity
            while i < order.count {
                let new = area + sizes[order[i]] * scale
                let ratio = (strip + [order[i]]).map { k -> Double in
                    let a = sizes[k] * scale, thick = new / side, long = a / thick
                    return a > 0 ? max(thick / long, long / thick) : .infinity
                }.max() ?? .infinity
                if !strip.isEmpty, ratio > worst { break }
                strip.append(order[i]); area = new; worst = ratio; i += 1
            }
            let thick = area / side
            var at = 0.0
            for k in strip {
                let long = thick > 0 ? sizes[k] * scale / thick : 0
                frames[k] = left.width >= left.height ? CGRect(x: left.minX, y: left.minY + at, width: thick, height: long)
                                                      : CGRect(x: left.minX + at, y: left.minY, width: long, height: thick)
                at += long
            }
            if left.width >= left.height { left.origin.x += thick; left.size.width -= thick } else { left.origin.y += thick; left.size.height -= thick }
        }
        return frames
    }
}
