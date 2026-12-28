import XCTest
@testable import UnstuckCore

/// Everything here happens inside a throwaway home folder.
final class CleanerTests: XCTestCase {
    var home = ""
    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.path + "/unstuck-test-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        home = try XCTUnwrap(realpath(home, nil).map { let s = String(cString: $0); free($0); return s })
    }
    override func tearDown() { if home.contains("/unstuck-test-") { try? FileManager.default.removeItem(atPath: home) } }

    func file(_ rel: String, days: Double = 0, kb: Int = 64) throws {
        let p = home + "/" + rel
        try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(repeating: 1, count: kb << 10).write(to: URL(fileURLWithPath: p))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86_400)], ofItemAtPath: p)
    }
    func has(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: home + "/" + rel) }
    func cleaner(open: [(program: String, path: String)]? = [("x", "/dev/null")]) -> Cleaner { Cleaner(home: home, minimum: 1, openFiles: { open }, installed: { $0 == "com.example.app" ? "/Applications/Example.app" : nil }) }

    func testClearsPickedCacheAndNothingElse() throws {
        try file("Library/Caches/com.example.app/a/b"); try file("Library/Caches/Other/c"); try file("Documents/d")
        let c = cleaner(), items = c.scan(), app = try XCTUnwrap(items.first { $0.name == "Example" })
        XCTAssertTrue(app.suggested); XCTAssertFalse(try XCTUnwrap(items.first { $0.name == "Other" }).suggested)
        XCTAssertGreaterThan(try XCTUnwrap(c.clear(app)), 60_000)
        XCTAssertTrue(has("Library/Caches/com.example.app")); XCTAssertFalse(has("Library/Caches/com.example.app/a"))
        XCTAssertTrue(has("Library/Caches/Other/c")); XCTAssertTrue(has("Documents/d"))
    }
    func testNeverOffersFoldersThatHoldMoreThanACache() throws {
        for n in ["JetBrains/IDE/LocalHistory/x", "pypoetry/virtualenvs/x", "Google/AndroidStudio2026.1/LocalHistory/x", "com.apple.Safari/x", "CloudKit/x"] { try file("Library/Caches/" + n) }
        XCTAssertEqual(cleaner().scan().map(\.path), [])
    }
    func testRefusesAnythingOutsideItsFolders() throws {
        try file("Documents/d"); try file("Library/Caches/Google/Chrome/x"); try file("Library/Application Support/App/Data/x")
        let c = cleaner()
        for p in ["", "/Documents", "/Library", "/Library/Caches", "/Library/Caches/Google", "/Library/Caches/../../Documents", "/Library/Application Support/App", "/Library/Application Support/App/Data"] {
            let i = CacheItem(path: home + p, name: "", group: .apps, note: "", suggested: true)
            XCTAssertNil(c.clear(i), p)
        }
        XCTAssertTrue(has("Documents/d")); XCTAssertTrue(has("Library/Caches/Google/Chrome/x")); XCTAssertTrue(has("Library/Application Support/App/Data/x"))
    }
    func testDoesNotFollowLinks() throws {
        try file("Documents/keep"); try file("Library/Caches/com.example.app/a")
        try FileManager.default.createSymbolicLink(atPath: home + "/Library/Caches/linked", withDestinationPath: home + "/Documents")
        try FileManager.default.createSymbolicLink(atPath: home + "/Library/Caches/com.example.app/inside", withDestinationPath: home + "/Documents")
        let c = cleaner(); XCTAssertNil(c.clear(CacheItem(path: home + "/Library/Caches/linked", name: "", group: .apps, note: "", suggested: true)))
        for i in c.scan() where i.removable { _ = c.clear(i) }
        XCTAssertTrue(has("Documents/keep"))
    }
    func testCacheInUseIsNotCleared() throws {
        try file("Library/Application Support/Chat/Cache/x"); try file("Library/Application Support/Chat/state.db")
        let busy = cleaner(open: [("Chat", home + "/Library/Application Support/Chat/state.db")]), item = try XCTUnwrap(busy.scan().first)
        XCTAssertEqual(item.usedBy, "Chat"); XCTAssertNil(busy.clear(item)); XCTAssertTrue(has("Library/Application Support/Chat/Cache/x"))
        XCTAssertNil(cleaner(open: nil).clear(item), "when open files cannot be listed, nothing is cleared")
        XCTAssertNotNil(cleaner().clear(item)); XCTAssertTrue(has("Library/Application Support/Chat/state.db"))
    }
    func testCachesOfOneAppAreOneLine() throws {
        for c in ["Cache", "Code Cache", "GPUCache"] { try file("Library/Application Support/Chat/\(c)/x") }
        try file("Library/Application Support/Chat/Data/x")
        let items = cleaner().scan(); XCTAssertEqual(items.map(\.name), ["Chat"]); XCTAssertEqual(items[0].more.count, 2)
        XCTAssertGreaterThan(try XCTUnwrap(cleaner().clear(items[0])), 190_000)
        for c in ["Cache", "Code Cache", "GPUCache"] { XCTAssertFalse(has("Library/Application Support/Chat/\(c)/x")) }
        XCTAssertTrue(has("Library/Application Support/Chat/Data/x"))
    }
    func testReportsProgressAndCanBeStopped() throws {
        for n in 0..<10 { try file("Library/Caches/com.example.app/d\(n)/x") }
        let c = cleaner(), app = try XCTUnwrap(c.scan().first)
        var seen: [UInt64] = []
        let freed = try XCTUnwrap(c.clear(app) { seen.append($0); return seen.count < 3 })
        XCTAssertEqual(seen.count, 3); XCTAssertEqual(seen, seen.sorted()); XCTAssertEqual(freed, seen.last)
        XCTAssertEqual((0..<10).filter { has("Library/Caches/com.example.app/d\($0)/x") }.count, 7)
        XCTAssertEqual(c.clear(app), app.size - freed)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home + "/Library/Caches/com.example.app"), [])
    }
    func testCountsOnlySpaceThatComesBack() throws {
        try file("Library/Caches/com.example.app/a"); try file("Documents/kept")
        try FileManager.default.linkItem(atPath: home + "/Library/Caches/com.example.app/a", toPath: home + "/Library/Caches/com.example.app/b")
        try FileManager.default.linkItem(atPath: home + "/Documents/kept", toPath: home + "/Library/Caches/com.example.app/c")
        let c = cleaner(), app = try XCTUnwrap(c.scan().first)
        XCTAssertEqual(c.clear(app), 64 << 10); XCTAssertTrue(has("Documents/kept")); XCTAssertFalse(has("Library/Caches/com.example.app/c"))
    }
    func testOnlyOldLogsGo() throws {
        try file("Library/Logs/App/old.log", days: 30); try file("Library/Logs/App/new.log", days: 1)
        let c = cleaner(); XCTAssertNotNil(c.clear(try XCTUnwrap(c.scan().first { $0.group == .logs })))
        XCTAssertFalse(has("Library/Logs/App/old.log")); XCTAssertTrue(has("Library/Logs/App/new.log"))
    }
    func testWorthALookIsNeverCleared() throws {
        try file("Downloads/x"); XCTAssertNil(cleaner().clear(CacheItem(path: home + "/Downloads", name: "", group: .look, note: "", suggested: false))); XCTAssertTrue(has("Downloads/x"))
    }
    func testAppsAreGroupedWithTheirHelpers() {
        func p(_ pid: Int32, _ path: String, _ cpu: Double) -> Proc { Proc(id: ProcID(pid: pid, start: 1), ppid: 1, uid: 501, path: path, cpuSeconds: cpu, memory: 200 << 20) }
        let t = Date(), app = "/Applications/Chat.app/Contents/MacOS/Chat"
        let old = Snapshot(date: t, procs: [p(10, app, 0), p(11, "/Applications/Chat.app/Contents/Frameworks/H.app/Contents/MacOS/H", 0)])
        let new = Snapshot(date: t.addingTimeInterval(10), procs: [p(10, app, 5), p(11, "/Applications/Chat.app/Contents/Frameworks/H.app/Contents/MacOS/H", 5)])
        let top = AppUse.top(new, since: old, me: 501, owner: { _ in 10 })
        XCTAssertEqual(top.count, 1); XCTAssertEqual(top[0].name, "Chat"); XCTAssertEqual(top[0].memory, 400 << 20); XCTAssertEqual(top[0].cpu, 1, accuracy: 0.01); XCTAssertEqual(top[0].procs.count, 2)
        let many = Snapshot(date: t, procs: [p(20, "/x/claude.app/Contents/MacOS/claude", 0), p(21, "/x/claude.app/Contents/MacOS/claude", 0), p(22, "/usr/libexec/a", 0), p(23, "/System/Library/b", 0)])
        let lines = AppUse.top(many, since: nil, me: 501, owner: { $0 })
        XCTAssertEqual(Set(lines.map(\.name)), ["Claude Code", "macOS services"]); XCTAssertTrue(lines.allSatisfy { $0.memory == 400 << 20 && [.claude, .system].contains($0.kind) })
    }

    // MARK: Worktrees

    @discardableResult func git(_ dir: String, _ args: String...) -> Int32 {
        Shell.run("/usr/bin/git", ["-C", home + "/" + dir, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + args).status
    }
    /// A repo with a remote and one clean, pushed worktree at `code/tree`.
    func makeRepo(at main: String = "code/app") throws {
        try file(main + "/readme"); try Data("node_modules\n.env\n".utf8).write(to: URL(fileURLWithPath: home + "/" + main + "/.gitignore")); try file("remote/x")
        XCTAssertEqual(git("remote", "init", "-q", "--bare", "r.git"), 0); git(main, "init", "-q", "-b", "main"); git(main, "add", "."); git(main, "commit", "-qm", "a")
        git(main, "remote", "add", "origin", home + "/remote/r.git"); git(main, "worktree", "add", "-q", "-b", "topic", home + "/code/tree")
        XCTAssertEqual(git(main, "push", "-q", "origin", "main", "topic"), 0)
    }
    func tree(_ c: Cleaner? = nil) throws -> CacheItem { try XCTUnwrap((c ?? cleaner()).scan().first { $0.group == .worktrees }) }

    func testPushedWorktreeCanGoAndItsBranchStays() throws {
        try makeRepo(); try file("code/tree/node_modules/a/b"); try file("code/app/.env"); try file("code/tree/.env")
        let t = try tree(); XCTAssertNil(t.blocked); XCTAssertFalse(t.suggested); XCTAssertTrue(t.available)
        XCTAssertNotNil(cleaner().clear(t)); XCTAssertFalse(has("code/tree")); XCTAssertTrue(has("code/app/readme"))
        XCTAssertEqual(git("code/app", "rev-parse", "-q", "--verify", "topic"), 0)
    }
    func testWorktreesWithUnsavedWorkStay() throws {
        try makeRepo(); let clean = try tree()
        func refused(_ words: String, line: UInt = #line) throws {
            let t = try tree(); XCTAssertTrue(t.blocked?.contains(words) ?? false, t.blocked ?? "not blocked", line: line)
            XCTAssertNil(cleaner().clear(t), line: line); XCTAssertNil(cleaner().clear(clean), "an old listing must be refused too", line: line); XCTAssertTrue(has("code/tree/readme"), line: line)
        }
        try file("code/tree/new.txt"); try refused("1 uncommitted change")
        git("code/tree", "add", "."); git("code/tree", "commit", "-qm", "b"); try refused("1 commit that is not pushed")
        git("code/tree", "push", "-q", "origin", "topic"); try file("code/tree/.env"); try refused("found only here, such as .env")
        try file("code/app/.env", kb: 1); try refused("found only here")
        try FileManager.default.removeItem(atPath: home + "/code/tree/.env"); git("code/app", "worktree", "lock", home + "/code/tree"); try refused("Locked")
    }
    func testWorktreeInUseStaysAndNestedReposAreFound() throws {
        try makeRepo(at: "code/outer/local/app"); try file("code/outer/z"); git("code/outer", "init", "-q")
        let busy = cleaner(open: [("node", home + "/code/tree/readme")]), t = try tree(busy)
        XCTAssertEqual(t.usedBy, "node"); XCTAssertNil(busy.clear(t)); XCTAssertTrue(has("code/tree/readme"))
    }
    func testSimulatorsAreRemovedByXcodeAndOnlyWhenOff() throws {
        let ids = [UUID().uuidString, UUID().uuidString]
        for (i, id) in ids.enumerated() {
            try file("Library/Developer/CoreSimulator/Devices/\(id)/data/x")
            (["name": "Phone \(i)", "state": i == 0 ? 1 : 3, "runtime": "com.apple.CoreSimulator.SimRuntime.iOS-27-2"] as NSDictionary).write(toFile: home + "/Library/Developer/CoreSimulator/Devices/\(id)/device.plist", atomically: true)
        }
        final class Calls: @unchecked Sendable { var all: [[String]] = [] }
        let calls = Calls(), c = Cleaner(home: home, minimum: 1, openFiles: { [("x", "/dev/null")] }, simctl: { calls.all.append($0); return true })
        let sims = c.scan().filter { $0.group == .simulators }
        XCTAssertEqual(Set(sims.map(\.name)), ["Phone 0, iOS 27.2", "Phone 1, iOS 27.2"]); XCTAssertFalse(sims.contains { $0.suggested })
        for s in sims { _ = c.clear(s) }
        XCTAssertEqual(calls.all, [["delete", ids[0]]])
    }
}
