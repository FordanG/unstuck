import Darwin
import Foundation

public struct CacheItem: Identifiable, Sendable {
    public enum Group: String, CaseIterable, Sendable { case apps = "App caches", developer = "Developer caches", logs = "Old logs", worktrees = "Git worktrees", simulators = "Simulators", look = "Worth a look" }
    public var id: String { path }
    public let path: String
    /// Other folders of the same app that are cleared together with it.
    public var more: [String] = []
    /// The app it belongs to, for its icon.
    public var app: String?
    public let name: String
    public let group: Group
    public let note: String
    /// Ticked by default: known to be rebuilt without losing anything.
    public let suggested: Bool
    public var size: UInt64 = 0
    /// Name of a program that is using it now. Such items cannot be cleared.
    public var usedBy: String?
    /// Why it cannot be removed, for example because it holds unsaved work.
    public var blocked: String?
    public var available: Bool { removable && usedBy == nil && blocked == nil }
    public init(path: String, name: String, group: Group, note: String, suggested: Bool, size: UInt64 = 0, usedBy: String? = nil, blocked: String? = nil) {
        self.path = path; self.name = name; self.group = group; self.note = note; self.suggested = suggested; self.size = size; self.usedBy = usedBy; self.blocked = blocked
    }
    /// Items that are only pointed out are never deleted by this app.
    public var removable: Bool { group != .look }
}

/// Finds caches and clears the ones the person picked. Works only inside a fixed set of folders in the home folder.
public struct Cleaner: Sendable {
    let home: String
    let minimum: UInt64
    let openFiles: @Sendable () -> [(program: String, path: String)]?
    let installed: @Sendable (String) -> String?
    let simctl: @Sendable ([String]) -> Bool

    /// `installed` gives the location of the app with a bundle identifier or name, if it is on this Mac.
    public init(home: String = NSHomeDirectory(), minimum: UInt64 = 20 << 20,
                openFiles: @escaping @Sendable () -> [(program: String, path: String)]? = Cleaner.filesInUse,
                installed: @escaping @Sendable (String) -> String? = { _ in nil },
                simctl: @escaping @Sendable ([String]) -> Bool = { Shell.run("/usr/bin/xcrun", ["simctl"] + $0, timeout: 60).status == 0 }) {
        self.home = Self.real(home) ?? home; self.minimum = minimum; self.openFiles = openFiles; self.installed = installed; self.simctl = simctl
    }

    // Folders in ~/Library/Caches that hold more than a cache, or that macOS looks after.
    static let never: [String] = ["JetBrains", "AndroidStudio", "pypoetry", "CloudKit", "GeoServices", "PassKit", "FamilyCircle", "com.apple."]
    static let knownCaches: [String: String] = [
        "pip": "Python downloads", "Homebrew": "Homebrew downloads", "CocoaPods": "CocoaPods downloads", "go-build": "Go build cache", "node-gyp": "Node build headers",
        "Yarn": "Yarn downloads", "deno": "Deno downloads", "composer": "PHP downloads", "electron": "Electron downloads", "org.swift.swiftpm": "Swift package downloads", "typescript": "TypeScript downloads",
    ]
    static let electronFolders = ["Cache", "Code Cache", "GPUCache", "CachedData", "CachedExtensionVSIXs"]

    private struct Place { let path: String, name: String, group: CacheItem.Group, note: String, suggested: Bool; var app: String? = nil }

    private var developer: [Place] {
        func p(_ s: String, _ n: String, _ note: String) -> Place { Place(path: home + "/" + s, name: n, group: .developer, note: note, suggested: true) }
        return [
            p("Library/Developer/Xcode/DerivedData", "Xcode build data", "The next build of each project takes longer. Saved test reports go too."),
            p(".npm/_cacache", "npm downloads", "Downloaded again when needed."),
            p(".bun/install/cache", "Bun downloads", "Downloaded again when needed."),
            p(".gradle/caches", "Gradle caches", "The next Android or Java build takes longer."),
            p(".cargo/registry/cache", "Rust downloads", "Downloaded again when needed."),
            p(".cache/uv", "uv downloads", "Downloaded again when needed."),
            p(".cache/pip", "Python downloads", "Downloaded again when needed."),
            p(".cache/node", "Node downloads", "Downloaded again when needed."),
            p(".cache/puppeteer", "Puppeteer browsers", "Downloaded again when needed."),
        ]
    }

    // Trash, Downloads and app containers are left out because reading them makes macOS ask for permission.
    private var look: [Place] {
        [("Library/Developer/Xcode/Archives", "Xcode archives", "Needed to read crash reports from released apps."),
         (".ollama/models", "Ollama models", "Remove models with “ollama rm”."), (".cache/huggingface", "Hugging Face models", "Large downloads that your scripts may rely on."),]
            .map { Place(path: home + "/" + $0.0, name: $0.1, group: .look, note: $0.2, suggested: false) }
    }

    private var appCaches: [Place] {
        var out: [Place] = []
        let caches = home + "/Library/Caches"
        for n in folders(in: caches) where !Self.isNever(n) {
            if n == "Google" {  // Chrome shares this folder with Android Studio, which keeps edit history in it.
                for g in folders(in: caches + "/Google") where !Self.isNever(g) { out.append(Place(path: "\(caches)/Google/\(g)", name: "Google \(g)", group: .apps, note: "Rebuilt when you use the app.", suggested: g == "Chrome", app: installed("com.google.\(g)"))) }
            } else if let label = Self.knownCaches[n] {
                out.append(Place(path: "\(caches)/\(n)", name: label, group: .developer, note: "Downloaded again when needed.", suggested: true))
            } else if n.hasSuffix(".ShipIt") || n.hasSuffix("-updater") {
                let id = n.replacingOccurrences(of: ".ShipIt", with: "").replacingOccurrences(of: "-updater", with: "").replacingOccurrences(of: "@", with: "")
                let app = installed(id) ?? (id.hasSuffix("desktop") ? installed(String(id.dropLast(7))) : nil)
                out.append(Place(path: "\(caches)/\(n)", name: (app.map(Self.title) ?? id) + " update", group: .apps, note: "Downloaded again if the app still needs it.", suggested: false, app: app))
            } else {
                let app = installed(n), sure = app != nil && n.contains(".")
                out.append(Place(path: "\(caches)/\(n)", name: app.map(Self.title) ?? n, group: .apps, note: sure ? "Rebuilt when you use the app." : app != nil ? "Shares its name with this app. Usually safe to clear." : "Not recognised. Clear it only if you know it.", suggested: sure, app: app))
            }
        }
        let support = home + "/Library/Application Support"
        for app in folders(in: support) { for c in Self.electronFolders where isFolder("\(support)/\(app)/\(c)") {
            out.append(Place(path: "\(support)/\(app)/\(c)", name: app == "Code" ? "Visual Studio Code" : app, group: .apps, note: "Rebuilt when you use the app.", suggested: true, app: installed(app == "Code" ? "Visual Studio Code" : app)))
        } }
        return out
    }

    public func scan() -> [CacheItem] { scanProjects() + scanCaches() }

    /// Worktrees and simulators. Slower, because git has to look through each worktree.
    public func scanProjects() -> [CacheItem] {
        (worktrees(openFiles()) + simulators()).sorted { $0.size > $1.size }
    }

    public func scanCaches() -> [CacheItem] {
        let open = openFiles()
        let logs = Place(path: home + "/Library/Logs", name: "Logs older than two weeks", group: .logs, note: "Only useful for looking into old problems.", suggested: true)
        let found = Parallel.map(appCaches + developer + [logs] + look) { p -> CacheItem? in
            guard p.group == .look ? isFolder(p.path) : isAllowed(p.path) else { return nil }
            let size = p.group == .logs ? oldLogs().reduce(0) { $0 + $1.size } : Self.size(p.path)
            guard size >= max(minimum, p.group == .look ? 1 << 30 : 0) else { return nil }
            var item = CacheItem(path: p.path, name: p.name, group: p.group, note: p.note, suggested: p.suggested, size: size)
            item.app = p.app
            if item.removable, p.group != .logs { item.usedBy = user(of: p.path, open) }
            return item
        }.compactMap { $0 }
        // One line per app, even when it keeps several caches. It is ticked only if every part of it is.
        return Dictionary(grouping: found) { "\($0.group.rawValue)|\($0.name)|\($0.suggested)" }.values.map { same in
            let parts = same.sorted { $0.size > $1.size }
            var item = parts[0]
            item.more = parts.dropFirst().map(\.path); item.size = parts.reduce(0) { $0 + $1.size }
            item.usedBy = parts.compactMap(\.usedBy).first; item.app = parts.compactMap(\.app).first
            return item
        }.sorted { $0.size > $1.size }
    }

    private static func title(_ app: String) -> String { ((app as NSString).lastPathComponent as NSString).deletingPathExtension }

    private func worktrees(_ open: [(program: String, path: String)]?) -> [CacheItem] {
        Parallel.map(Worktrees(home: home).all().filter { $0.path.hasPrefix(home + "/") }) { t in
            let note = "From \((t.repo as NSString).lastPathComponent)\(Self.ago(t.lastUsed)). Everything in it is pushed."
            var item = CacheItem(path: t.path, name: (t.path as NSString).lastPathComponent, group: .worktrees, note: note, suggested: false, size: Self.size(t.path))
            item.blocked = t.blocked.map { "From \((t.repo as NSString).lastPathComponent)\(Self.ago(t.lastUsed)). \($0)" }
            item.usedBy = user(of: t.path, open)
            return item
        }
    }

    private func simulators() -> [CacheItem] {
        Parallel.map(Simulators.all(home: home)) { d in
            CacheItem(path: d.path, name: d.name, group: .simulators, note: "Test apps and their data in it go too\(Self.ago(d.lastUsed)).", suggested: false, size: Self.size(d.path), blocked: d.off ? nil : "This simulator is on. Shut it down first.")
        }.filter { $0.size >= minimum }
    }

    private static func ago(_ d: Date?) -> String { d.map { ", last used \(Words.span(Date().timeIntervalSince($0))) ago" } ?? "" }

    /// Deletes what is inside the item and keeps its folder. Returns the bytes removed, or nil when it was refused.
    /// `step` hears how much is gone so far, after every file, and stops the work by returning false.
    public func clear(_ item: CacheItem, step: (UInt64) -> Bool = { _ in true }) -> UInt64? {
        if item.group == .worktrees {
            guard item.path.hasPrefix(home + "/"), user(of: item.path, openFiles()) == nil else { return nil }
            let size = Self.size(item.path)
            return Worktrees(home: home).remove(item.path) ? size : nil
        }
        if item.group == .simulators {
            guard let d = Simulators.all(home: home).first(where: { $0.path == item.path }), d.off else { return nil }
            let size = Self.size(d.path)
            return simctl(["delete", d.id]) ? size : nil
        }
        guard item.removable else { return nil }
        var freed: UInt64 = 0, going = true, refused = true
        if item.group == .logs {
            guard isAllowed(item.path) else { return nil }
            for l in oldLogs() where going && unlink(l.path) == 0 { freed += l.size; going = step(freed) }
            return freed
        }
        // Checked again here, since an app may have opened after the list was made.
        let open = openFiles()
        for path in [item.path] + item.more where going && isAllowed(path) && user(of: path, open) == nil {
            refused = false
            going = Self.empty(path) { freed += $0; return step(freed) }
        }
        return refused ? nil : freed
    }

    /// Deletes everything below `path` in one pass, without following links or leaving the disk. False when it was stopped.
    private static func empty(_ path: String, _ gone: (UInt64) -> Bool) -> Bool {
        guard let c = strdup(path) else { return true }
        defer { free(c) }
        var argv: [UnsafeMutablePointer<CChar>?] = [c, nil]
        guard let f = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return true }
        defer { fts_close(f) }
        while let e = fts_read(f) {
            guard e.pointee.fts_level > 0, let p = e.pointee.fts_path else { continue }
            switch Int32(e.pointee.fts_info) {
            case FTS_D, FTS_DNR, FTS_ERR, FTS_DC: continue
            case FTS_DP: rmdir(p)
            default:
                // A file with several names only gives its space back with the last one, so those are looked at again.
                var st = e.pointee.fts_statp.pointee
                if st.st_nlink > 1 { lstat(p, &st) }
                let size = st.st_nlink < 2 ? UInt64(st.st_blocks) * 512 : 0
                if unlink(p) == 0, !gone(size) { return false }
            }
        }
        return true
    }

    /// True only for the exact folders this app may empty, reached without following a link.
    func isAllowed(_ path: String) -> Bool {
        guard isFolder(path), Self.real(path) == path, path.hasPrefix(home + "/") else { return false }
        let rel = String(path.dropFirst(home.count + 1)), parts = rel.split(separator: "/").map(String.init)
        if rel == "Library/Logs" || developer.contains(where: { $0.path == path }) { return true }
        guard parts.count >= 3, parts[0] == "Library" else { return false }
        if parts[1] == "Caches" { return (parts.count == 3 && parts[2] != "Google" || parts.count == 4 && parts[2] == "Google") && !Self.isNever(parts.last!) }
        return parts[1] == "Application Support" && parts.count == 4 && Self.electronFolders.contains(parts[3])
    }

    private static func isNever(_ n: String) -> Bool { never.contains { n.hasPrefix($0) } }

    /// Who has files open in the item. If that cannot be checked, everything counts as in use.
    private func user(of path: String, _ open: [(program: String, path: String)]?) -> String? {
        guard let open else { return "another program" }
        // An app that has anything open next to its cache is running.
        let scope = path.contains("/Application Support/") ? (path as NSString).deletingLastPathComponent : path
        return open.first { $0.path == scope || $0.path.hasPrefix(scope + "/") }?.program
    }

    private func oldLogs() -> [(path: String, size: UInt64)] {
        var out: [(String, UInt64)] = []
        let limit = time(nil) - 14 * 86_400
        Self.walk(home + "/Library/Logs") { p, st in if st.st_mtimespec.tv_sec < limit { out.append((p, UInt64(st.st_blocks) * 512)) } }
        return out
    }

    private func folders(in path: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).filter { !$0.hasPrefix(".") && isFolder(path + "/" + $0) }.sorted() }
    private func isFolder(_ path: String) -> Bool { var st = stat(); return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR }
    private static func real(_ path: String) -> String? { guard let r = realpath(path, nil) else { return nil }; defer { free(r) }; return String(cString: r) }

    /// Space used on disk. Files with several names are counted once.
    static func size(_ path: String) -> UInt64 {
        var total: UInt64 = 0, linked = Set<UInt64>()
        walk(path) { _, st in if st.st_nlink < 2 || linked.insert(st.st_ino).inserted { total += UInt64(st.st_blocks) * 512 } }
        return total
    }

    /// Visits regular files below `path` without following links or leaving the disk.
    private static func walk(_ path: String, _ visit: (String, stat) -> Void) {
        guard let c = strdup(path) else { return }
        defer { free(c) }
        var argv: [UnsafeMutablePointer<CChar>?] = [c, nil]
        guard let f = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return }
        defer { fts_close(f) }
        while let e = fts_read(f) { if Int32(e.pointee.fts_info) == FTS_F, let st = e.pointee.fts_statp { visit(String(cString: e.pointee.fts_path), st.pointee) } }
    }

    /// Files this user's programs have open now, or nil when they could not be listed.
    @Sendable public static func filesInUse() -> [(program: String, path: String)]? {
        var out: [(String, String)] = [], program = ""
        for l in Shell.run("/usr/sbin/lsof", ["-nP", "-w", "-u", "\(getuid())", "-Fcn"], timeout: 20).out.split(separator: "\n") {
            if l.first == "c" { program = String(l.dropFirst()).replacingOccurrences(of: "\\x20", with: " ").components(separatedBy: " Helper")[0] } else if l.hasPrefix("n/") { out.append((program, String(l.dropFirst()))) }
        }
        return out.isEmpty ? nil : out
    }
}
