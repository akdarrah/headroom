import HeadroomCore
import SwiftUI

struct MainView: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            header.padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 14)
            Divider()
            if !store.outcomes.isEmpty, store.phase != .ready || store.hasScanned { OutcomeBanner() }
            list
        }
        .background(.background)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Scan Again", systemImage: "arrow.clockwise") { store.scan() }
                    .disabled(store.phase != .ready).help("Scan again")
            }
            ToolbarItem(placement: .primaryAction) {
                Button("History", systemImage: "clock") { openWindow(id: "history") }.help("What Headroom has deleted")
            }
            ToolbarItem(placement: .primaryAction) { SettingsLink().help("Settings") }
        }
        .task { if !store.hasScanned { store.scan() } }
        .confirmationDialog("Delete \(store.chosenSize.size) from this Mac?", isPresented: $store.confirming) {
            Button("Delete", role: .destructive) { store.clean() }
        } message: { Text(store.confirmation) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(store.disk.free.size) available").font(.title2.weight(.semibold)).monospacedDigit()
                        .contentTransition(.numericText())
                    Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if store.phase != .ready { ProgressView().controlSize(.small).padding(.trailing, 6) }
                goals
                Button { store.confirming = true } label: {
                    Text(store.chosen.isEmpty ? "Free Up Space" : "Free Up \(store.chosenSize.size)")
                        .monospacedDigit().padding(.horizontal, 6)
                }
                .prominent().controlSize(.large).keyboardShortcut(.defaultAction)
                .disabled(store.phase != .ready || store.chosen.isEmpty)
            }
            StorageBar(disk: store.disk, safe: store.safeSize, review: store.reviewSize, legend: true)
        }
        .animation(.smooth, value: store.disk.free)
    }

    private var goals: some View {
        Menu("Select") {
            Button("Everything Safe") { store.select(freeing: .max) }
            Divider()
            ForEach([5, 10, 20, 50, 100] as [Int64], id: \.self) { gb in
                Button("Enough to Free \(gb) GB") { store.select(freeing: gb * 1_000_000_000) }
                    .disabled(store.suggestedSize < gb * 1_000_000_000)
            }
        }
        .controlSize(.large).fixedSize().disabled(store.phase != .ready || store.suggestedSize == 0)
        .help("Select just enough safe items, starting with the ones you haven’t used for longest")
    }

    private var status: String {
        switch store.phase {
        case .ready: "of \(store.disk.total.size)"
        case .scanning: "Looking for space you can free up…"
        case .cleaning(let name): name.isEmpty ? "Checking what’s in use…" : "Deleting \(name)…"
        }
    }

    @ViewBuilder private var list: some View {
        if store.items.isEmpty {
            if store.phase == .ready, store.hasScanned {
                ContentUnavailableView("Nothing to Clear", systemImage: "checkmark.circle", description: Text("Headroom didn’t find anything worth deleting."))
            } else {
                Spacer().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            List {
                TierSection(tier: .safe, title: "Safe to Delete", note: "Caches, build output, old logs and old temporary files.")
                TierSection(tier: .review, title: "Review First", note: "Not selected for you. Check what you’d lose.")
            }
            .listStyle(.inset)
            .disabled(isCleaning)
        }
    }

    private var isCleaning: Bool { if case .cleaning = store.phase { return true } else { return false } }
}

private struct TierSection: View {
    @Environment(Store.self) private var store
    let tier: Tier, title: String, note: String

    var body: some View {
        let groups = store.groups(tier)
        if !groups.isEmpty {
            Section {
                ForEach(groups) { GroupRow(group: $0) }
            } header: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(note).font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Text((tier == .safe ? store.safeSize : store.reviewSize).size).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
                .padding(.vertical, 3)
            }
        }
    }
}

private struct GroupRow: View {
    @Environment(Store.self) private var store
    let group: Store.Group
    @State private var expanded = false

    var body: some View {
        let free = group.items.filter { $0.blocked == nil }
        DisclosureGroup(isExpanded: $expanded) {
            ForEach(group.items) { ItemRow(item: $0) }
        } label: {
            HStack(spacing: 9) {
                Toggle(sources: free.isEmpty ? [.constant(false)] : free.map(store.selection), isOn: \.self) { Text("Select all \(group.tool.rawValue)") }
                    .labelsHidden().toggleStyle(.checkbox).disabled(free.isEmpty)
                Image(systemName: group.tool.symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(group.tool.color.gradient, in: .rect(cornerRadius: 6, style: .continuous))
                    .accessibilityHidden(true)
                Text(group.tool.rawValue)
                Text(count(free.count)).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Text(free.isEmpty ? "—" : group.size.size).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
            .contentShape(.rect)
            .onTapGesture { withAnimation { expanded.toggle() } }
        }
    }

    private func count(_ free: Int) -> String {
        let kept = group.items.count - free
        let items = free == 1 ? "1 item" : "\(free) items"
        return kept == 0 ? items : free == 0 ? "\(kept) can’t be deleted now" : "\(items), \(kept) can’t be deleted now"
    }
}

private struct ItemRow: View {
    @Environment(Store.self) private var store
    let item: Item

    var body: some View {
        HStack(spacing: 9) {
            Toggle(isOn: store.selection(item)) { Text("Select \(item.title)") }
                .labelsHidden().toggleStyle(.checkbox).disabled(item.blocked != nil)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1).truncationMode(.middle).foregroundStyle(item.blocked == nil ? .primary : .secondary)
                Group {
                    if let reason = item.blocked {
                        Label(reason, systemImage: "lock.fill")
                    } else if let warning = item.warning {
                        Label(warning.prefix(1).uppercased() + warning.dropFirst(), systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    } else {
                        Text(item.detail)
                    }
                }
                .font(.caption).foregroundStyle(.secondary).labelStyle(CompactLabel()).lineLimit(1).help(item.warning ?? item.detail)
            }
            Spacer(minLength: 12)
            if let date = item.lastUsed, date > .distantPast {
                Text(date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.tertiary).help("Last changed or used")
            }
            Text(item.size.size).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 70, alignment: .trailing)
        }
        .padding(.vertical, 1)
        .contextMenu {
            if item.location != "/" {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.location)]) }
            }
            if let folder = item.folder { Button("Never Touch This") { store.neverTouch(folder) }.disabled(store.phase != .ready) }
        }
    }
}

private struct CompactLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon.imageScale(.small); configuration.title }
    }
}

private struct OutcomeBanner: View {
    @Environment(Store.self) private var store
    @State private var showSkipped = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: store.removed > 0 ? "checkmark.circle.fill" : "info.circle.fill").foregroundStyle(store.removed > 0 ? .green : .secondary)
            Text(store.removed > 0 ? "Deleted \(store.removed.size)" : "Nothing was deleted")
            if !store.skipped.isEmpty {
                Button("\(store.skipped.count) skipped") { showSkipped = true }.buttonStyle(.link)
                    .popover(isPresented: $showSkipped, arrowEdge: .bottom) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(store.skipped) { outcome in
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(outcome.item.title)
                                        Text(outcome.problem ?? "").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .padding(14).frame(width: 320, alignment: .leading)
                        }
                        .frame(maxHeight: 280)
                    }
            }
            Spacer()
            Button("Dismiss", systemImage: "xmark") { store.dismissOutcome() }.labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .font(.callout).padding(.horizontal, 20).padding(.vertical, 8)
        .background((store.removed > 0 ? Color.green : .secondary).opacity(0.08))
    }
}

struct StorageBar: View {
    let disk: Disk, safe: Int64, review: Int64
    var legend = false

    var body: some View {
        let used = max(disk.total - disk.free - safe - review, 0)
        VStack(alignment: .leading, spacing: 7) {
            GeometryReader { space in
                let width = { (bytes: Int64) in max(space.size.width * CGFloat(bytes) / CGFloat(max(disk.total, 1)), 0) }
                HStack(spacing: 1) {
                    Rectangle().fill(Color.secondary.opacity(0.55)).frame(width: width(used))
                    if review > 0 { Rectangle().fill(.orange.gradient).frame(width: width(review)) }
                    if safe > 0 { Rectangle().fill(.blue.gradient).frame(width: width(safe)) }
                    Rectangle().fill(.quaternary)
                }
            }
            .frame(height: legend ? 20 : 10)
            .clipShape(.rect(cornerRadius: legend ? 6 : 4, style: .continuous))
            .animation(.smooth, value: safe + review)
            .accessibilityElement()
            .accessibilityLabel("\(disk.free.size) available, \(safe.size) safe to delete, \(review.size) to review")
            if legend {
                HStack(spacing: 16) {
                    key(Color.secondary.opacity(0.55), "Everything else", used)
                    key(.orange, "Review first", review)
                    key(.blue, "Safe to delete", safe)
                }
                .font(.caption).accessibilityHidden(true)
            }
        }
    }

    private func key(_ color: Color, _ name: String, _ bytes: Int64) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(name)
            Text(bytes.size).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

extension Store {
    func selection(_ item: Item) -> Binding<Bool> {
        Binding { self.selected.contains(item.id) && item.blocked == nil } set: { on in
            self.select(item, on)
        }
    }
}

extension View {
    /// Liquid Glass where the system has it.
    @ViewBuilder func prominent() -> some View {
        if #available(macOS 26, *) { buttonStyle(.glassProminent) } else { buttonStyle(.borderedProminent) }
    }
}
