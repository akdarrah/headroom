import Foundation

/// Fixed locations. Everything listed here is a folder whose *contents* may go; the folder itself stays.
enum Rules {
    private static let day: TimeInterval = 86400

    static func fixed(home h: String, projects: [String] = []) -> [Item] {
        var items: [Item] = []

        func add(_ tool: Tool, _ title: String, _ detail: String, _ dir: String, _ tier: Tier = .safe, id: String? = nil, depth: Int = 1,
                 only: ((String) -> Bool)? = nil,
                 configure: (inout Item) -> Void = { _ in }) {
            // Resolve only below home, so a cache folder symlinked elsewhere is refused by the root check.
            guard let real = canonical(dir), real == dir else { return }
            var entries = children(dir).filter { only?(($0 as NSString).lastPathComponent) ?? true }
            for _ in 1..<max(depth, 1) {
                entries = entries.flatMap { entry -> [String] in
                    let inside = isRealFolder(entry) ? children(entry) : []
                    return inside.isEmpty ? [entry] : inside
                }
            }
            guard !entries.isEmpty else { return }
            var item = Item(id: id ?? dir, tool, title, detail, tier, root: dir, candidates: entries)
            if only == nil { item.wholeFolder = dir }
            configure(&item)
            items.append(item)
        }
        let whole: (inout Item) -> Void = { $0.allOrNothing = true }
        let redownload = "Downloaded again when needed."
        let rebuild = "Rebuilt the next time you build."

        // Rust, Node, Python and friends
        for dir in ["registry/cache", "registry/src", "git/db", "git/checkouts"] {
            add(.rust, "Cargo \(dir)", redownload, h + "/.cargo/" + dir, configure: whole)
        }
        add(.node, "npm cache", redownload, h + "/.npm/_cacache", configure: whole)
        add(.node, "npx packages", redownload, h + "/.npm/_npx")
        add(.node, "npm logs", "Old install logs.", h + "/.npm/_logs") { $0.idle = day }
        add(.node, "Bun cache", redownload, h + "/.bun/install/cache", configure: whole)
        for dir in ["/Library/pnpm/store", "/.pnpm-store", "/.local/share/pnpm/store"] {
            add(.node, "pnpm store", "Projects may need pnpm install before they run again.", h + dir, .review, configure: whole)
        }
        add(.node, "Yarn cache", "Plug’n’Play projects need yarn install before they run again.", h + "/.yarn/berry/cache", .review, configure: whole)
        add(.python, "uv cache", redownload + " Entries used by running tools are kept.", h + "/.cache/uv", depth: 2)
        add(.other, "Go modules", redownload, h + "/go/pkg/mod", configure: whole)

        add(.other, "Dart and Flutter packages", "Projects need pub get before they run again.", h + "/.pub-cache/hosted", .review, configure: whole)
        add(.other, "NuGet packages", "Projects need dotnet restore before they build again.", h + "/.nuget/packages", .review, configure: whole)
        add(.other, "Composer cache", redownload, h + "/.composer/cache", configure: whole)
        add(.other, "Hex packages", redownload, h + "/.hex/packages", configure: whole)
        add(.other, "Cabal packages", redownload, h + "/.cabal/packages", configure: whole)
        add(.other, "Ivy cache", redownload, h + "/.ivy2/cache", .review, configure: whole)
        add(.other, "Maven packages", redownload + " Packages you installed from your own projects must be built again.", h + "/.m2/repository", .review, configure: whole)
        add(.other, "Terraform plugins", "Projects need terraform init before they run again.", h + "/.terraform.d/plugin-cache", .review, configure: whole)
        for conda in ["miniconda3", "anaconda3", "miniforge3", "mambaforge"] {
            add(.python, "Conda packages", redownload + " Your environments are kept.", h + "/\(conda)/pkgs", .review, configure: whole)
        }

        // Xcode
        let xcode = h + "/Library/Developer/Xcode"
        add(.xcode, "Derived data", "Rebuilt the next time you build. Saved test results go too.", xcode + "/DerivedData")
        add(.xcode, "SwiftUI previews", rebuild, xcode + "/UserData/Previews", configure: whole)
        for os in ["iOS", "watchOS", "tvOS", "visionOS"] {
            add(.xcode, "\(os) device support", "Copied again when you connect a device. Versions no device of yours runs can’t be replaced.", "\(xcode)/\(os) DeviceSupport", .review)
        }
        add(.xcode, "CocoaPods specs", "Private spec repositories must be added again.", h + "/.cocoapods/repos", .review, configure: whole)
        for archive in children(xcode + "/Archives").flatMap(children) where archive.hasSuffix(".xcarchive") && isRealFolder(archive) {
            items.append(Item(.xcode, "Archive: " + ((archive as NSString).lastPathComponent as NSString).deletingPathExtension,
                              "A build you archived. Without it you can’t read that version’s crash reports.", .review, root: xcode + "/Archives", candidates: [archive]))
        }
        // Only visible with Full Disk Access.
        let backups = h + "/Library/Application Support/MobileSync/Backup"
        for backup in children(backups) where isRealFolder(backup) {
            let info = FileManager.default.contents(atPath: backup + "/Info.plist").flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
            items.append(Item(.backups, info?["Device Name"] as? String ?? (backup as NSString).lastPathComponent,
                              "A backup of an iPhone or iPad. You can’t get it back.", .review, root: backups, candidates: [backup]))
        }
        items += versions(home: h, projects: projects)
        add(.simulators, "Simulator caches", rebuild, h + "/Library/Developer/CoreSimulator/Caches")

        // Android. A running Gradle daemon shares these, so it is all or nothing.
        add(.android, "Gradle caches", rebuild, h + "/.gradle/caches", configure: whole)
        add(.android, "Gradle versions", redownload, h + "/.gradle/wrapper/dists")
        add(.android, "Gradle daemon logs", "Old logs.", h + "/.gradle/daemon") { $0.idle = day }

        // ~/Library/Caches and ~/.cache: only names it knows.
        let known: [String: (Tool, String)] = [
            "Homebrew": (.other, "Homebrew downloads"), "pip": (.python, "pip cache"),
            "node-gyp": (.node, "node-gyp headers"), "Yarn": (.node, "Yarn cache"), "pnpm": (.node, "pnpm cache"),
            "typescript": (.node, "TypeScript cache"), "electron": (.node, "Electron downloads"),
            "electron-builder": (.node, "electron-builder cache"), "CocoaPods": (.xcode, "CocoaPods cache"),
            "org.swift.swiftpm": (.xcode, "Swift packages cache"), "go-build": (.other, "Go build cache"), "zig": (.other, "Zig cache"),
            "puppeteer": (.browsers, "Puppeteer browsers"),
            "Cypress": (.browsers, "Cypress"), "Mozilla": (.browsers, "Firefox cache"),
            "BraveSoftware": (.browsers, "Brave cache"), "Microsoft Edge": (.browsers, "Edge cache"),
            "org.carthage.CarthageKit": (.xcode, "Carthage cache"), "composer": (.other, "Composer cache"),
            "golangci-lint": (.other, "golangci-lint cache"), "bazelisk": (.other, "Bazelisk downloads"), "ccache": (.other, "ccache"),
            "Mozilla.sccache": (.rust, "sccache"), "sccache": (.rust, "sccache"),
            "Arc": (.browsers, "Arc cache"), "mesa_shader_cache": (.other, "Shader cache"),
            "node": (.node, "Node.js compile cache"), "prisma": (.node, "Prisma engines"),
        ]
        let models = ["huggingface": "Hugging Face models", "whisper": "Whisper models", "torch": "PyTorch models", "hyperframes": "HyperFrames models and tools"]
        for base in [h + "/Library/Caches", h + "/.cache"] {
            for dir in children(base) where isRealFolder(dir) {
                let name = (dir as NSString).lastPathComponent
                if name.hasPrefix("com.apple.") || (dir == h + "/.cache/uv") { continue }
                if name == "deno" {
                    // Scripts' own databases are kept in location_data.
                    add(.node, "Deno cache", redownload, dir, only: { $0 != "location_data" })
                } else if name == "Coursier" {
                    add(.other, "Coursier packages", redownload, dir + "/v1", .review, configure: whole) // the Java it installs lives beside this
                } else if name == "pre-commit" {
                    // A run that was cut short leaves the only copy of someone's edits here as a patch.
                    guard !children(dir).contains(where: { ($0 as NSString).lastPathComponent.hasPrefix("patch") }) else { continue }
                    add(.python, "pre-commit hooks", "Installed again at the next commit.", dir, .review, configure: whole)
                } else if name == "JetBrains" {
                    add(.other, "JetBrains caches", "Includes Local History, the editor’s own backups of your code.", dir, .review)
                } else if name == "Google" {
                    add(.browsers, "Chrome cache", redownload, dir, only: { $0.hasPrefix("Chrome") })
                    add(.android, "Android Studio caches", "Includes Local History, the editor’s own backups of your code.", dir, .review, id: dir + "#studio", only: { $0.hasPrefix("AndroidStudio") })
                } else if name == "pypoetry" {
                    add(.python, "Poetry cache", redownload, dir, only: { $0 != "virtualenvs" })
                    add(.python, "Poetry environments", "Projects need poetry install before they run again.", dir + "/virtualenvs", .review)
                } else if name == "lm-studio" {
                    // Chats and presets live beside the models.
                    add(.models, "LM Studio models", "Download them again in LM Studio. Models you made or imported yourself would be lost.", dir + "/models", .review)
                } else if name == "ms-playwright" {
                    // Its MCP server keeps signed-in browser profiles here too, so take only the browsers.
                    add(.browsers, "Playwright browsers", "Get them back with npx playwright install.", dir,
                        only: { file in ["chromium", "firefox", "webkit", "ffmpeg"].contains { file.hasPrefix($0) } })
                } else if let model = models[name] {
                    add(.models, model, "Downloaded again on next use. Models you trained or saved here would be lost.", dir, .review, only: { !$0.contains("token") })
                } else if let (tool, title) = known[name] {
                    add(tool, title, redownload, dir)
                }
            }
        }
        add(.models, "LM Studio models", "Download them again in LM Studio. Models you made or imported yourself would be lost.", h + "/.lmstudio/models", .review)
        add(.models, "Ollama models", "Run ollama pull to get them back. Models you made yourself would be lost.", h + "/.ollama/models", .review, configure: whole)

        // Chromium-based desktop apps keep web caches beside their data. These files identify one.
        for app in children(h + "/Library/Application Support") where isRealFolder(app) {
            guard exists(app + "/Local State") || (exists(app + "/Preferences") && exists(app + "/Local Storage")) else { continue }
            let folders = ["Cache", "Code Cache", "GPUCache", "CachedData", "CachedExtensionVSIXs", "DawnGraphiteCache", "DawnWebGPUCache"]
                .map { app + "/" + $0 }.filter(isRealFolder)
            guard !folders.isEmpty else { continue }
            var item = Item(id: app + "#cache", .apps, (app as NSString).lastPathComponent, "Web cache. The app rebuilds it.", .safe, root: app, candidates: folders)
            item.allOrNothing = true
            items.append(item)
        }

        add(.logs, "App logs", "Logs untouched for a day.", h + "/Library/Logs",
            only: { !$0.hasPrefix("com.apple.") && !["DiagnosticReports", "CrashReporter"].contains($0) }) { $0.idle = day }

        // Claude Code: old versions, never the current one or the newest two.
        let versions = h + "/.local/share/claude/versions"
        let current = canonical(h + "/.local/bin/claude")
        let old = children(versions).filter {
            ($0 as NSString).lastPathComponent.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil
        }.sorted { $0.compare($1, options: .numeric) == .orderedAscending }.dropLast(2).filter { $0 != current }
        if !old.isEmpty {
            items.append(Item(id: versions, .claude, "Old Claude Code versions", "Keeps the newest two and any in use.", .safe, root: versions, candidates: Array(old)))
        }
        for job in children(h + "/.claude/jobs") {
            guard let state = finishedJob(job + "/state.json") else { continue }
            let title = (state["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Job \((job as NSString).lastPathComponent)"
            add(.claude, title, "Scratch files from a finished job. The conversation is kept.", job + "/tmp", .review) {
                $0.jobState = job + "/state.json"
                $0.skipCheckouts = true
            }
        }

        items += emulators(home: h)
        add(.other, "Trash", "Gone for good.", h + "/.Trash", .review) { $0.idle = 0 }
        return items
    }

    /// Languages installed more than once. The newest, the default and any a project asks for are left out.
    private static func versions(home h: String, projects: [String]) -> [Item] {
        func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
        func plain(_ version: String) -> String {
            for start in ["ruby-", "python-", "node-", "v"] where version.hasPrefix(start) { return String(version.dropFirst(start.count)) }
            return version
        }
        func words(_ text: String) -> [String] {
            text.components(separatedBy: CharacterSet(charactersIn: " \t\r\n\"'=[],#")).filter { !$0.isEmpty }.map(plain)
        }
        func inside(_ dirs: [String]) -> [String] {
            dirs.flatMap(children).filter { dir in
                let name = (dir as NSString).lastPathComponent
                return isRealFolder(dir) && builds[name] == nil && (!name.hasPrefix(".") || name == ".claude")
            }
        }
        let one = inside(projects), two = inside(one), three = inside(two)
        let worktrees = (one + two + three).flatMap { children($0 + "/.claude/worktrees") }.filter(isRealFolder)
        let dirs = [h] + projects + one + two + three + worktrees
        let nodeFiles = dirs.flatMap { [$0 + "/.nvmrc", $0 + "/.node-version"] }.compactMap(text) + [h + "/.nvm/alias/default"].compactMap(text)
        let files = [".ruby-version", ".python-version", ".tool-versions", "mise.toml", ".mise.toml", "rust-toolchain", "rust-toolchain.toml", ".venv/pyvenv.cfg", "venv/pyvenv.cfg"]
        let environments = [h + "/.virtualenvs", h + "/.local/pipx/venvs", h + "/.local/share/pipx/venvs", h + "/Library/Caches/pypoetry/virtualenvs", h + "/.local/share/virtualenvs"]
        let asked = dirs.flatMap { dir in files.map { dir + "/" + $0 } } + environments.flatMap(children).map { $0 + "/pyvenv.cfg" }
            + [h + "/.rbenv/version", h + "/.pyenv/version", h + "/.rustup/settings.toml"]
        let wanted = Set((asked.compactMap(text) + nodeFiles).flatMap(words))
        // "lts/*" or a name of the user's own could mean any of them, so then no Node is offered.
        let nodeIsClear = nodeFiles.flatMap { words($0).prefix(1) }.allSatisfy { $0.first?.isNumber == true }
        let fnm = h + "/.local/share/fnm", fnmDefault = canonical(fnm + "/aliases/default")

        let places: [(tool: Tool, name: String, folder: String)] = [
            (.node, "Node.js", h + "/.nvm/versions/node"), (.node, "Node.js", fnm + "/node-versions"), (.other, "Ruby", h + "/.rbenv/versions"),
            (.python, "Python", h + "/.pyenv/versions"), (.rust, "Rust", h + "/.rustup/toolchains"),
        ]
        return places.flatMap { place -> [Item] in
            if place.tool == .node, !nodeIsClear { return [] }
            // Names such as jruby-9 or miniconda3 are somebody's special choice.
            let found = children(place.folder).filter { isRealFolder($0) && (place.tool == .rust || plain(($0 as NSString).lastPathComponent).first?.isNumber == true) }
                .sorted { $0.compare($1, options: .numeric) == .orderedAscending }
            return found.dropLast().compactMap { folder in
                let name = plain((folder as NSString).lastPathComponent)
                // "22" or "stable" asks for 22.4.1 or stable-aarch64-apple-darwin. virtualenv writes 3.11.4 as 3.11.4.final.0.
                if wanted.contains(where: { name == $0 || name.hasPrefix($0 + ".") || name.hasPrefix($0 + "-") || $0.hasPrefix(name + ".") }) { return nil }
                if fnmDefault?.hasPrefix(folder + "/") == true || !children(folder + "/envs").isEmpty { return nil }
                return Item(place.tool, "\(place.name) \(name)", "No project Headroom checked asks for it. Everything installed into it goes too.", .review, root: place.folder, candidates: [folder])
            }
        }
    }

    /// The state of a finished Claude job with nothing still running, or nil.
    static func finishedJob(_ file: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: file),
              let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let tasks = (state["inFlight"] as? [String: Any])?["tasks"] as? Int
        return state["state"] as? String == "done" && tasks == 0 ? state : nil
    }

    static func temporary() -> [Item] {
        [(NSTemporaryDirectory(), "App temporary files"), ("/tmp", "Shared temporary files")].compactMap { dir, title in
            guard let root = canonical(dir) else { return nil }
            let mine = children(root).filter { path in
                var st = stat()
                let name = (path as NSString).lastPathComponent
                return lstat(path, &st) == 0 && st.st_uid == getuid() && !name.hasPrefix("com.apple.")
                    && [S_IFREG, S_IFDIR].contains(st.st_mode & S_IFMT)
            }
            guard !mine.isEmpty else { return nil }
            var item = Item(id: root, .temp, title, "Untouched for three days.", .safe, root: root, candidates: mine)
            item.idle = 3 * day
            item.skipCheckouts = true
            item.isTemporary = true
            return item
        }
    }

    private static func emulators(home h: String) -> [Item] {
        let avds = h + "/.android/avd"
        guard canonical(avds) == avds else { return [] }
        var items: [Item] = [], usedImages = Set<String>(), knowsImages = true
        for ini in children(avds) where ini.hasSuffix(".ini") {
            // The .ini names its folder, which can differ after a rename.
            let named = (try? String(contentsOfFile: ini, encoding: .utf8))?.split(separator: "\n").first { $0.hasPrefix("path=") }.map { String($0.dropFirst(5)) }
            let folder = named ?? String(ini.dropLast(4)) + ".avd"
            let config = (try? String(contentsOfFile: folder + "/config.ini", encoding: .utf8)) ?? ""
            if !config.contains("image.sysdir.1") { knowsImages = false }
            for line in config.split(separator: "\n") where line.hasPrefix("image.sysdir.1") {
                if let value = line.split(separator: "=").last { usedImages.insert(value.trimmingCharacters(in: CharacterSet(charactersIn: " /"))) }
            }
            guard isRealFolder(folder) else { continue }
            var item = Item(id: folder, .android, ((folder as NSString).lastPathComponent as NSString).deletingPathExtension,
                            "Android emulator. Apps and data on it are lost.", .review, root: avds, candidates: [folder, ini])
            item.allOrNothing = true
            items.append(item)
        }
        guard knowsImages else { return items }
        let sdk = h + "/Library/Android/sdk"
        for version in children(sdk + "/system-images") where isRealFolder(version) {
            for flavor in children(version) where isRealFolder(flavor) {
                for image in children(flavor) where isRealFolder(image) && !usedImages.contains(String(image.dropFirst(sdk.count + 1))) {
                    let name = image.dropFirst((sdk + "/system-images/").count).replacingOccurrences(of: "/", with: ", ")
                    items.append(Item(.android, "Image: \(name)", "No emulator uses this system image. Android Studio can download it again.", .review, root: sdk + "/system-images", candidates: [image]))
                }
            }
        }
        return items
    }

    // MARK: Projects

    struct Build {
        var tool: Tool, tier: Tier, detail: String
        /// Evidence that the folder is what its name suggests.
        var proof: (_ folder: String, _ parent: String) -> Bool
    }

    private static func beside(_ names: String...) -> (String, String) -> Bool {
        { _, parent in names.contains { exists(parent + "/" + $0) } }
    }

    static let builds: [String: Build] = [
        "target": Build(tool: .rust, tier: .safe, detail: "Rust build output. Rebuilt by cargo build.") { folder, _ in exists(folder + "/CACHEDIR.TAG") },
        ".next": Build(tool: .node, tier: .safe, detail: "Next.js build output.", proof: beside("package.json")),
        ".turbo": Build(tool: .node, tier: .safe, detail: "Turborepo cache.", proof: beside("package.json")),
        ".parcel-cache": Build(tool: .node, tier: .safe, detail: "Parcel cache.", proof: beside("package.json")),
        ".build": Build(tool: .xcode, tier: .safe, detail: "Swift package build output.", proof: beside("Package.swift")),
        ".gradle": Build(tool: .android, tier: .safe, detail: "Gradle project cache.", proof: beside("build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts")),
        ".godot": Build(tool: .other, tier: .safe, detail: "Godot import cache.") { folder, parent in
            // Android signing passwords live beside the cache.
            exists(parent + "/project.godot") && !exists(folder + "/export_credentials.cfg")
        },
        "build": Build(tool: .android, tier: .review, detail: "Android build output, including any APKs and mapping files.", proof: beside("build.gradle", "build.gradle.kts")),
        ".svelte-kit": Build(tool: .node, tier: .safe, detail: "SvelteKit build output.", proof: beside("package.json")),
        ".nuxt": Build(tool: .node, tier: .safe, detail: "Nuxt build output.", proof: beside("package.json")),
        ".angular": Build(tool: .node, tier: .safe, detail: "Angular cache.", proof: beside("angular.json")),
        ".dart_tool": Build(tool: .other, tier: .review, detail: "Dart build cache. The project needs pub get before it runs again.") { folder, parent in
            // Test databases and a signed-in browser can live in here.
            exists(parent + "/pubspec.yaml") && !exists(folder + "/sqflite_common_ffi") && !exists(folder + "/chrome-device")
        },
        ".zig-cache": Build(tool: .other, tier: .safe, detail: "Zig build cache.", proof: beside("build.zig")),
        "_build": Build(tool: .other, tier: .safe, detail: "Elixir build output.", proof: beside("mix.exs")),
        ".mypy_cache": Build(tool: .python, tier: .safe, detail: "mypy cache.") { folder, _ in exists(folder + "/CACHEDIR.TAG") },
        ".pytest_cache": Build(tool: .python, tier: .safe, detail: "pytest cache.") { folder, _ in exists(folder + "/CACHEDIR.TAG") },
        ".ruff_cache": Build(tool: .python, tier: .safe, detail: "Ruff cache.") { folder, _ in exists(folder + "/CACHEDIR.TAG") },
        ".tox": Build(tool: .python, tier: .review, detail: "Test environments. tox builds them again.", proof: beside("tox.ini")),
        "Carthage": Build(tool: .xcode, tier: .review, detail: "Get it back with carthage bootstrap.", proof: beside("Cartfile.resolved")),
        "node_modules": Build(tool: .node, tier: .review, detail: "Reinstall with your package manager. Local edits inside are lost.") { _, parent in
            exists(parent + "/package.json") && ["package-lock.json", "yarn.lock", "pnpm-lock.yaml", "bun.lock", "bun.lockb"].contains { exists(parent + "/" + $0) }
        },
        "Pods": Build(tool: .xcode, tier: .review, detail: "Reinstall with pod install.", proof: beside("Podfile.lock")),
        ".venv": Build(tool: .python, tier: .review, detail: "Python environment. You’ll need to reinstall its packages.") { folder, _ in exists(folder + "/pyvenv.cfg") },
        "venv": Build(tool: .python, tier: .review, detail: "Python environment. You’ll need to reinstall its packages.") { folder, _ in exists(folder + "/pyvenv.cfg") },
    ]

    static let commonProjectFolders = ["Developer", "Projects", "Code", "dev", "src", "Sites", "workspace", "repos", "GitHub", "git"]

    static func project(_ project: String, in folder: String) -> [Item] {
        var items: [Item] = [], logs: [String] = []
        walk(project) { e in
            let info = Int32(e.pointee.fts_info), level = e.pointee.fts_level
            if level == 0 { return entryName(e) != "node_modules" }
            let name = entryName(e)
            if info == FTS_F {
                let path = String(cString: e.pointee.fts_path)
                if name == ".git", let gitDir = linkedGitDir(path) {
                    let tree = (path as NSString).deletingLastPathComponent
                    items.append(Item(id: tree + "#worktree", .worktrees, (tree as NSString).lastPathComponent,
                                      "Extra checkout of \(repoName(gitDir)). Its branch is kept.", .review, root: folder, candidates: [tree]))
                    items[items.count - 1].action = .worktree(gitDir: gitDir)
                } else if name.hasSuffix(".log"), (e.pointee.fts_statp?.pointee.st_size ?? 0) > 1_000_000,
                          ["log", "logs"].contains(((path as NSString).deletingLastPathComponent as NSString).lastPathComponent) {
                    logs.append(path)
                }
                return true
            }
            guard info == FTS_D else { return true }
            if name == ".git" || level > 12 { return false }
            guard let build = builds[name] else { return true }
            let path = String(cString: e.pointee.fts_path), parent = (path as NSString).deletingLastPathComponent
            if build.proof(path, parent) {
                var item = Item(build.tool, String(parent.dropFirst(folder.count + 1)) + "/" + name, build.detail, build.tier, root: folder, candidates: [path])
                item.fresh = day
                item.isBuildFolder = true
                items.append(item)
                return false
            }
            return name != "node_modules"
        }
        if !logs.isEmpty {
            var item = Item(id: project + "#logs", .logs, "\((project as NSString).lastPathComponent) logs", "Log files over 1 MB, untouched for a day.", .safe, root: folder, candidates: logs)
            item.idle = day
            item.isProjectLog = true
            items.append(item)
        }
        return items
    }

    private static func repoName(_ gitDir: String) -> String {
        (((gitDir as NSString).deletingLastPathComponent) as NSString).lastPathComponent
    }

    /// The main repository's .git folder when `file` belongs to a linked worktree.
    static func linkedGitDir(_ file: String) -> String? {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8), text.hasPrefix("gitdir: "),
              let range = text.range(of: "/worktrees/", options: .backwards) else { return nil }
        let dir = String(text[text.index(text.startIndex, offsetBy: 8)..<range.lowerBound])
        return dir.hasPrefix("/") && exists(dir + "/HEAD") ? dir : nil
    }
}

func isRealFolder(_ path: String) -> Bool {
    var st = stat()
    return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
}
