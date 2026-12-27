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
    func cleaner(open: [(program: String, path: String)]? = [("x", "/dev/null")]) -> Cleaner { Cleaner(home: home, minimum: 1, openFiles: { open }, installed: { $0 == "com.example.app" }) }

    func testClearsPickedCacheAndNothingElse() throws {
        try file("Library/Caches/com.example.app/a/b"); try file("Library/Caches/Other/c"); try file("Documents/d")
        let c = cleaner(), items = c.scan(), app = try XCTUnwrap(items.first { $0.name == "com.example.app" })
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
        XCTAssertEqual(top.count, 1); XCTAssertEqual(top[0].name, "Chat"); XCTAssertEqual(top[0].memory, 400 << 20); XCTAssertEqual(top[0].cpu, 1, accuracy: 0.01); XCTAssertTrue(top[0].canChange)
    }
}
