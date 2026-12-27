import Darwin
import Foundation

/// Finds git worktrees and says which ones can go without losing anything.
struct Worktrees: Sendable {
    let home: String

    struct Tree: Sendable { let path: String, repo: String, blocked: String?, lastUsed: Date? }

    // macOS asks for permission before an app may read these, so they are not searched.
    private static let skipped: Set<String> = ["Library", "Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music", "Public", "Applications", "node_modules", "Pods", "DerivedData"]
    private static let hidden: Set<String> = [".codex", ".claude", ".cursor", ".worktrees"]
    /// Ignored files with these names are made again by the project's tools.
    private static let rebuilt: Set<String> = ["node_modules", ".next", ".nuxt", ".turbo", ".swc", ".expo", ".parcel-cache", ".svelte-kit", ".cache", ".build", "build", "dist", "DerivedData", "Pods", ".gradle", "target",
                                               "coverage", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".DS_Store", "next-env.d.ts", ".astro", "test-results", "playwright-report"]

    func all() -> [Tree] {
        Parallel.map(repos().flatMap { repo in list(repo).map { (repo, $0) } }) { check($0.1.path, repo: $0.0, locked: $0.1.locked) }
    }

    /// Repositories that have worktrees, up to six folders deep.
    func repos() -> [String] {
        // The second number is how much deeper to look. Repositories can hold others a few folders down.
        var out: [String] = [], queue = [(home, 6)]
        while let (dir, left) = queue.popLast() {
            let subs = Self.folders(dir)
            if subs.contains(".git") {
                if !Self.folders(dir + "/.git/worktrees").isEmpty { out.append(dir) }
            }
            let more = subs.contains(".git") ? min(left, 3) : left
            guard more > 0 else { continue }
            for s in subs where !(dir == home && Self.skipped.contains(s)) && !Self.rebuilt.contains(s) && (!s.hasPrefix(".") || Self.hidden.contains(s)) { queue.append((dir + "/" + s, more - 1)) }
        }
        return out.sorted()
    }

    private func list(_ repo: String) -> [(path: String, locked: Bool)] {
        let blocks = git(repo, ["worktree", "list", "--porcelain"]).out.components(separatedBy: "\n\n").dropFirst()
        return blocks.compactMap { b in
            let l = b.split(separator: "\n")
            guard let p = l.first(where: { $0.hasPrefix("worktree ") })?.dropFirst(9), !l.contains(where: { $0.hasPrefix("prunable") }) else { return nil }
            return (String(p), l.contains { $0.hasPrefix("locked") })
        }
    }

    /// Looks for anything that exists only in this worktree.
    func check(_ path: String, repo: String, locked: Bool = false) -> Tree {
        let dir = git(path, ["rev-parse", "--absolute-git-dir"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
        let used = ["HEAD", "index", "logs/HEAD"].compactMap { (try? FileManager.default.attributesOfItem(atPath: dir + "/" + $0))?[.modificationDate] as? Date }.max()
        func result(_ why: String?) -> Tree { Tree(path: path, repo: repo, blocked: why, lastUsed: used) }

        if locked { return result("Locked in git.") }
        if ["MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "BISECT_LOG"].contains(where: { FileManager.default.fileExists(atPath: dir + "/" + $0) }) { return result("In the middle of a merge or rebase.") }
        let status = git(path, ["status", "--porcelain", "-z", "--ignored", "--untracked-files=normal", "--no-renames"])
        let ahead = git(path, ["rev-list", "--count", "HEAD", "--not", "--remotes"])
        guard status.status == 0, ahead.status == 0, let commits = Int(ahead.out.trimmingCharacters(in: .whitespacesAndNewlines)) else { return result("Git could not check it.") }
        let lines = status.out.split(separator: "\0").map(String.init)
        let changed = lines.filter { !$0.hasPrefix("!! ") }.count
        if changed > 0 { return result("Has \(Words.count(changed, "uncommitted change")).") }
        if commits > 0 { return result("Has \(Words.count(commits, "commit")) that \(commits == 1 ? "is" : "are") not pushed.") }
        let own = lines.filter { $0.hasPrefix("!! ") }.map { String($0.dropFirst(3)) }.filter { !isReplaceable($0, in: path, repo: repo) }
        if let first = own.first { return result("Has \(Words.count(own.count, "ignored file")) found only here, such as \(first).") }
        return result(nil)
    }

    private func isReplaceable(_ rel: String, in path: String, repo: String) -> Bool {
        let parts = rel.split(separator: "/").map(String.init)
        if parts.contains(where: Self.rebuilt.contains) || rel.hasSuffix(".tsbuildinfo") { return true }
        // A copy of the same file in the main folder means nothing is lost. Links and folders do not count.
        guard !rel.hasSuffix("/"), let a = try? FileManager.default.attributesOfItem(atPath: path + "/" + rel), a[.type] as? FileAttributeType == .typeRegular, (a[.size] as? Int ?? .max) < 5_000_000 else { return false }
        return FileManager.default.contentsEqual(atPath: path + "/" + rel, andPath: repo + "/" + rel)
    }

    /// Lets git remove it, after checking again. Git itself refuses when there are changes. The branch stays.
    func remove(_ path: String) -> Bool {
        guard let repo = repos().first(where: { r in list(r).contains { $0.path == path && !$0.locked } }), check(path, repo: repo).blocked == nil else { return false }
        return git(repo, ["worktree", "remove", "--", path], timeout: 120).status == 0 && !FileManager.default.fileExists(atPath: path)
    }

    private func git(_ dir: String, _ args: [String], timeout: Double = 30) -> (status: Int32, out: String) {
        Shell.run("/usr/bin/git", ["-C", dir, "--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"] + args, timeout: timeout)
    }

    /// Names of real folders in `path`. Reads only the directory itself, so big folders stay quick.
    private static func folders(_ path: String) -> [String] {
        guard let d = opendir(path) else { return [] }
        defer { closedir(d) }
        var out: [String] = []
        while let e = readdir(d) {
            guard e.pointee.d_type == DT_DIR else { continue }
            let n = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } }
            if n != ".", n != ".." { out.append(n) }
        }
        return out
    }
}

/// Works on a few things at a time, so waiting for the disk or for git adds up less.
enum Parallel {
    static func map<A, B>(_ list: [A], _ f: (A) -> B) -> [B] {
        var out = [B?](repeating: nil, count: list.count)
        let lock = NSLock(), gate = DispatchSemaphore(value: 4)
        DispatchQueue.concurrentPerform(iterations: list.count) { i in
            gate.wait(); defer { gate.signal() }
            let v = f(list[i])
            lock.lock(); out[i] = v; lock.unlock()
        }
        return out.compactMap { $0 }
    }
}

/// Simulators that exist on this Mac, read from their own files so that Xcode's tools are not started.
struct Simulators {
    struct Device { let path: String, id: String, name: String, off: Bool, lastUsed: Date? }
    static func all(home: String) -> [Device] {
        let base = home + "/Library/Developer/CoreSimulator/Devices"
        return ((try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []).compactMap { id in
            let plist = "\(base)/\(id)/device.plist"
            guard UUID(uuidString: id) != nil, let d = NSDictionary(contentsOfFile: plist), let name = d["name"] as? String else { return nil }
            let runtime = (d["runtime"] as? String ?? "").components(separatedBy: "SimRuntime.").last!.replacingOccurrences(of: "-", with: " ", range: nil)
            let label = runtime.split(separator: " ").enumerated().map { $0.offset == 0 ? $0.element + " " : $0.offset == 1 ? $0.element : "." + $0.element }.joined()
            return Device(path: "\(base)/\(id)", id: id, name: "\(name), \(label)", off: d["state"] as? Int == 1,
                          lastUsed: (try? FileManager.default.attributesOfItem(atPath: plist))?[.modificationDate] as? Date)
        }
    }
}
