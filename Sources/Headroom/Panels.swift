import HeadroomCore
import ServiceManagement
import SwiftUI

struct MenuBarView: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(store.disk.free.size) available").font(.headline).foregroundStyle(store.isLow ? .red : .primary)
                Spacer()
                Text("of \(store.disk.total.size)").font(.caption).foregroundStyle(.secondary)
            }
            StorageBar(disk: store.disk, safe: store.safeSize, review: store.reviewSize)
            if store.hasScanned {
                Text("\(store.safeSize.size) safe to delete, \(store.reviewSize.size) to review").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Open Headroom") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                .prominent()
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14).frame(width: 290)
        .onAppear { store.checkSpace() }
    }
}

struct HistoryView: View {
    @Environment(Store.self) private var store
    @State private var runs: [History.Run] = []

    var body: some View {
        Group {
            if runs.isEmpty {
                ContentUnavailableView("No History Yet", systemImage: "clock", description: Text("What Headroom deletes is listed here."))
            } else {
                List {
                    Section {
                        ForEach(runs) { run in
                            DisclosureGroup {
                                ForEach(run.entries.indices, id: \.self) { i in row(run.entries[i]) }
                            } label: {
                                HStack {
                                    Text(run.id, format: .dateTime.weekday().month().day().hour().minute())
                                    if run.automatic { Text("Automatic").font(.caption).foregroundStyle(.secondary) }
                                    Spacer()
                                    Text(run.removed.size).monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                        }
                    } header: {
                        HStack { Text("Freed so far"); Spacer(); Text(runs.reduce(0) { $0 + $1.removed }.size).monospacedDigit() }
                    }
                }
                .listStyle(.inset)
            }
        }
        .onAppear { runs = store.history }
        .onChange(of: store.phase) { if store.phase == .ready { runs = store.history } }
    }

    private func row(_ entry: History.Entry) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title).lineLimit(1).truncationMode(.middle)
                Text(entry.problem ?? entry.tool.rawValue).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(entry.problem != nil && entry.removed == 0 ? "Skipped" : entry.removed.size).monospacedDigit().foregroundStyle(.secondary)
        }
        .help(entry.location)
    }
}

struct SettingsView: View {
    @Environment(Store.self) private var store
    @AppStorage("showInMenuBar") private var showInMenuBar = true
    @AppStorage("warnBelow") private var warnBelow = Store.defaultWarning
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @AppStorage("automatic") private var automatic = Schedule.never.rawValue
    @State private var folders = UserDefaults.standard.stringArray(forKey: "projectFolders") ?? []
    @State private var neverTouch = UserDefaults.standard.stringArray(forKey: "neverTouch") ?? []
    @State private var choosingNeverTouch = false
    @State private var problem: String?
    @State private var choosing = false

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { _, on in
                        guard on != (SMAppService.mainApp.status == .enabled) else { return }
                        do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() } catch {
                            problem = error.localizedDescription
                            openAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                Toggle("Show free space in the menu bar", isOn: $showInMenuBar)
                Picker("Warn when space falls below", selection: $warnBelow) {
                    ForEach([10, 20, 50, 100], id: \.self) { Text("\($0) GB").tag($0) }
                    Divider()
                    Text("Never").tag(0)
                }
            }
            Section {
                Picker("Clean automatically", selection: $automatic) {
                    Text("Never").tag(Schedule.never.rawValue)
                    Text("When space is low").tag(Schedule.low.rawValue)
                    Text("Every day").tag(Schedule.daily.rawValue)
                    Text("Every week").tag(Schedule.weekly.rawValue)
                }
            } footer: {
                Text(automatic == Schedule.low.rawValue && warnBelow == 0
                     ? "This needs a warning level above. With Never, nothing counts as low."
                     : "Deletes only what’s under Safe to Delete and that you haven’t turned off. Runs while Headroom is open and you haven’t used it for ten minutes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                ForEach(neverTouch, id: \.self) { folder in
                    LabeledContent((folder as NSString).abbreviatingWithTildeInPath) {
                        Button("Remove", systemImage: "minus.circle") { saveNeverTouch(neverTouch.filter { $0 != folder }) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                Button("Add Folder…") { choosingNeverTouch = true }
                    .fileImporter(isPresented: $choosingNeverTouch, allowedContentTypes: [.folder]) { result in
                        guard let path = try? result.get().path(percentEncoded: false) else { return }
                        let clean = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
                        if !neverTouch.contains(clean) { saveNeverTouch(neverTouch + [clean]) }
                    }
            } header: { Text("Never Touch") } footer: {
                Text("Headroom leaves these folders and everything in them alone.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                ForEach(folders, id: \.self) { folder in
                    LabeledContent((folder as NSString).abbreviatingWithTildeInPath) {
                        Button("Remove", systemImage: "minus.circle") { save(folders.filter { $0 != folder }) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                Button("Add Folder…") { choosing = true }
            } header: { Text("Project Folders") } footer: {
                Text("Headroom already looks in common places such as ~/Developer, ~/Projects and ~/Code.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { neverTouch = UserDefaults.standard.stringArray(forKey: "neverTouch") ?? [] } // the list's own menu adds to it too
        .formStyle(.grouped).frame(width: 440).fixedSize(horizontal: false, vertical: true)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            guard let path = try? result.get().path(percentEncoded: false) else { return }
            let clean = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
            guard Sweeper.canHoldProjects(clean) else { problem = "Choose a folder that holds your projects, not your home folder or a system folder."; return }
            if !folders.contains(clean) { save(folders + [clean]) }
        }
        .alert("That didn’t work", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {} message: { Text(problem ?? "") }
    }

    private func saveNeverTouch(_ new: [String]) {
        neverTouch = new
        UserDefaults.standard.set(new, forKey: "neverTouch")
        store.scan()
    }

    private func save(_ new: [String]) {
        folders = new
        UserDefaults.standard.set(new, forKey: "projectFolders")
        store.scan()
    }
}
