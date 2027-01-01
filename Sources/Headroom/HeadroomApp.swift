import HeadroomCore
import SwiftUI

struct RootView: View {
    enum Page: String, CaseIterable, Identifiable {
        case cleanUp = "Clean Up", diskMap = "Disk Map", largeFiles = "Large Files", duplicates = "Duplicates", apps = "Apps"
        var id: Self { self }
        var symbol: String {
            switch self {
            case .cleanUp: "sparkles"
            case .diskMap: "square.split.2x2"
            case .largeFiles: "doc"
            case .duplicates: "doc.on.doc"
            case .apps: "app.dashed"
            }
        }
    }
    @AppStorage("page") private var page = Page.cleanUp

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: Binding { page } set: { page = $0 ?? .cleanUp }) { Label($0.rawValue, systemImage: $0.symbol) }
                .navigationSplitViewColumnWidth(min: 150, ideal: 165, max: 220)
        } detail: {
            switch page {
            case .cleanUp: MainView()
            case .diskMap: DiskMapView()
            case .largeFiles: LargeFilesView()
            case .duplicates: DuplicatesView()
            case .apps: AppsView()
            }
        }
        .navigationTitle(page.rawValue)
    }
}

@main
struct HeadroomApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var store = Store()
    @State private var files = FilesStore()
    @AppStorage("showInMenuBar") private var showInMenuBar = true
    @AppStorage("page") private var page = RootView.Page.cleanUp

    private func scan() {
        switch page {
        case .cleanUp: store.scan()
        case .diskMap, .largeFiles: files.scan()
        case .duplicates: files.findDuplicates()
        case .apps: files.findApps()
        }
    }

    var body: some Scene {
        Window("Headroom", id: "main") {
            RootView().environment(store).environment(files).frame(minWidth: 760, minHeight: 460)
        }
        .defaultSize(width: 920, height: 680)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Scan Again") { scan() }.keyboardShortcut("r").disabled(page == .cleanUp ? store.phase != .ready : files.phase != .ready)
            }
        }

        Window("History", id: "history") {
            HistoryView().environment(store).environment(files).frame(minWidth: 420, minHeight: 280)
        }
        .defaultSize(width: 520, height: 460)

        Settings { SettingsView().environment(store) }

        MenuBarExtra(isInserted: $showInMenuBar) {
            MenuBarView().environment(store)
        } label: {
            Image(systemName: store.isLow ? "internaldrive.fill" : "internaldrive")
            Text(store.disk.free.formatted(.byteCount(style: .file, allowedUnits: .gb)))
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(UserDefaults.standard.object(forKey: "showInMenuBar") as? Bool ?? true)
    }
}

extension Int64 {
    var size: String { formatted(.byteCount(style: .file, spellsOutZero: false)) }
}

extension Tool {
    var symbol: String {
        switch self {
        case .rust: "hammer.fill"
        case .node: "shippingbox.fill"
        case .xcode: "wrench.and.screwdriver.fill"
        case .simulators: "iphone"
        case .android: "candybarphone"
        case .python: "chevron.left.forwardslash.chevron.right"
        case .containers: "square.stack.3d.up.fill"
        case .worktrees: "arrow.triangle.branch"
        case .claude: "sparkles"
        case .models: "brain.fill"
        case .browsers: "globe"
        case .apps: "square.grid.2x2.fill"
        case .logs: "doc.text.fill"
        case .temp: "clock.fill"
        case .other: "terminal.fill"
        case .files: "doc.fill"
        case .backups: "ipad.and.iphone"
        }
    }
    var color: Color {
        switch self {
        case .rust, .claude: .orange
        case .node, .android: .green
        case .xcode, .browsers: .blue
        case .simulators, .containers: .cyan
        case .python: .yellow
        case .worktrees: .purple
        case .models: .pink
        case .apps: .indigo
        case .logs, .temp, .other, .files, .backups: .gray
        }
    }
}
