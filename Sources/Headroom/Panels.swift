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

struct SettingsView: View {
    @Environment(Store.self) private var store
    @AppStorage("showInMenuBar") private var showInMenuBar = true
    @AppStorage("warnBelow") private var warnBelow = Store.defaultWarning
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var folders = UserDefaults.standard.stringArray(forKey: "projectFolders") ?? []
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
        .formStyle(.grouped).frame(width: 440).fixedSize(horizontal: false, vertical: true)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            guard let path = try? result.get().path(percentEncoded: false) else { return }
            let clean = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
            guard Sweeper.canHoldProjects(clean) else { problem = "Choose a folder that holds your projects, not your home folder or a system folder."; return }
            if !folders.contains(clean) { save(folders + [clean]) }
        }
        .alert("That didn’t work", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {} message: { Text(problem ?? "") }
    }

    private func save(_ new: [String]) {
        folders = new
        UserDefaults.standard.set(new, forKey: "projectFolders")
        store.scan()
    }
}
