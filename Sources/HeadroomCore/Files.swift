import Foundation

/// The real path, with symlinks and letter case resolved, or nil if it does not exist.
func canonical(_ path: String) -> String? {
    let fd = open(path, O_EVTONLY)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    return fcntl(fd, F_GETPATH, &buffer) == 0 ? String(cString: buffer) : nil
}

/// /tmp, /var and /etc are links into /private. Programs report either form, so compare the short one.
func shortened(_ text: String) -> String {
    ["tmp", "var", "etc"].reduce(text) { $0.replacingOccurrences(of: "/private/\($1)/", with: "/\($1)/") }
}

/// Ready for comparing by prefix: links into /private resolved, and a slash at the end so /a/b is not inside /a/bc.
func comparable(_ path: String) -> String {
    let path = path.hasSuffix("/") ? path : path + "/"
    return ["/tmp/", "/var/", "/etc/"].contains(where: path.hasPrefix) ? "/private" + path : path
}

func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

func children(_ dir: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted().map { dir + "/" + $0 }
}

/// Visits a tree without following symlinks. Return false from `visit` to skip a folder's contents.
func walk(_ path: String, _ visit: (UnsafeMutablePointer<FTSENT>) -> Bool) {
    guard let c = strdup(path) else { return }
    defer { free(c) }
    var argv: [UnsafeMutablePointer<CChar>?] = [c, nil]
    guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return }
    defer { fts_close(fts) }
    while let entry = fts_read(fts) {
        if entry.pointee.fts_info == UInt16(FTS_DP) { continue }
        if !visit(entry) { fts_set(fts, entry, FTS_SKIP) }
    }
}

func entryName(_ e: UnsafeMutablePointer<FTSENT>) -> String {
    // fts_name is a C flexible array at the end of the struct.
    let offset = MemoryLayout<FTSENT>.offset(of: \.fts_name)!
    return String(cString: UnsafeRawPointer(e).advanced(by: offset).assumingMemoryBound(to: CChar.self))
}

struct Measurement {
    var size: Int64 = 0
    var newest = Date.distantPast
    var crossesMount = false
    /// A .git at the top of the tree, and any further down.
    var hasCheckout = false, nestedCheckout = false
    var hasSocket = false
    /// Godot keeps Android signing passwords in this file.
    var hasCredentials = false
    var unreadable = false
}

/// With `arrival`, the time the top entry was created, moved or renamed counts as a change too.
func measureTree(_ path: String, now: Date, arrival: Bool = false) -> Measurement {
    var m = Measurement(), linked: [UInt64: Int] = [:], device: dev_t?
    walk(path) { e in
        guard let st = e.pointee.fts_statp?.pointee,
              ![FTS_NS, FTS_DNR, FTS_ERR].contains(Int32(e.pointee.fts_info)) else { m.unreadable = true; return true }
        if device == nil { device = st.st_dev }
        if st.st_dev != device { m.crossesMount = true; return false }
        if st.st_nlink == 1 || e.pointee.fts_info == UInt16(FTS_D) {
            m.size += Int64(st.st_blocks) * 512
        } else {
            // A hard-linked file only frees space once every link to it is gone.
            linked[st.st_ino, default: 0] += 1
            if linked[st.st_ino] == Int(st.st_nlink) { m.size += Int64(st.st_blocks) * 512 }
        }
        var seconds = st.st_mtimespec.tv_sec
        if arrival, e.pointee.fts_level == 0 { seconds = max(seconds, st.st_ctimespec.tv_sec, st.st_birthtimespec.tv_sec) }
        let changed = Date(timeIntervalSince1970: TimeInterval(seconds))
        if st.st_mode & S_IFMT == S_IFSOCK { m.hasSocket = true }
        m.newest = max(m.newest, min(changed, now)) // a date in the future counts as now, never as old
        if e.pointee.fts_namelen == 4, entryName(e) == ".git" {
            if e.pointee.fts_level <= 1 { m.hasCheckout = true } else { m.nestedCheckout = true }
        }
        if e.pointee.fts_namelen == 22, entryName(e) == "export_credentials.cfg" { m.hasCredentials = true }
        return true
    }
    return m
}

struct Output { var status: Int32; var text: String; var error: String }

/// Runs a tool with the PATH a terminal would have. Status -1 means it could not run or timed out.
func run(_ tool: String, _ arguments: [String], timeout: TimeInterval = 60, extra: [String: String] = [:]) -> Output {
    let process = Process(), out = Pipe(), err = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [tool] + arguments
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    env["LC_ALL"] = "en_US.UTF-8"
    env["GIT_OPTIONAL_LOCKS"] = "0"
    for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "DOCKER_HOST", "DOCKER_CONTEXT", "BUILDX_BUILDER"] { env[key] = nil }
    env.merge(extra) { $1 }
    if tool == "xcrun", let xcode = xcodeDeveloperDir { env["DEVELOPER_DIR"] = xcode }
    process.environment = env
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = out
    process.standardError = err
    do { try process.run() } catch { return Output(status: -1, text: "", error: error.localizedDescription) }
    let timer = DispatchWorkItem { process.terminate() }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
    var errorData = Data()
    let group = DispatchGroup()
    DispatchQueue.global().async(group: group) { errorData = err.fileHandleForReading.readDataToEndOfFile() }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    group.wait(); process.waitUntilExit(); timer.cancel()
    let status = process.terminationReason == .exit ? process.terminationStatus : -1
    return Output(status: status, text: String(decoding: data, as: UTF8.self), error: String(decoding: errorData, as: UTF8.self))
}

/// Xcode's tools folder even when xcode-select points at the Command Line Tools.
let xcodeDeveloperDir: String? = children("/Applications")
    .filter { ($0 as NSString).lastPathComponent.hasPrefix("Xcode") && $0.hasSuffix(".app") }
    .map { $0 + "/Contents/Developer" }.first(where: exists)
