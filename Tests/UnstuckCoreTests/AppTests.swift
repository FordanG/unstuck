import XCTest
@testable import UnstuckCore

final class AppTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func proc(_ pid: Int32, _ path: String, _ args: [String] = [], ppid: Int32 = 1, mb: UInt64 = 400) -> Proc {
        Proc(id: ProcID(pid: pid, start: t0.timeIntervalSince1970 - 90_000), ppid: ppid, uid: 501, path: path, args: args, cpuSeconds: 1, memory: mb << 20)
    }
    func top(_ p: [Proc], _ apps: [Int32: AppInfo] = [:], owner: @escaping (Int32) -> Int32 = { $0 }) -> [AppUse] {
        AppUse.top(Snapshot(date: t0, procs: p), since: nil, apps: apps, me: 501, owner: owner, folder: { "/work/f\($0)" })
    }

    /// Chromium browsers can run from a temporary copy of themselves, whose path does not look like an app.
    func testAppRunningFromACopyIsStillAnApp() {
        let a = top([proc(10, "/private/var/folders/x/code_sign_clone.a/ego lite.app.bundle/Contents/MacOS/ego lite"), proc(11, "/Applications/ego lite.app/Contents/Frameworks/H.app/Contents/MacOS/H", ppid: 10)],
                    [10: AppInfo(name: "ego lite", bundle: "/Applications/ego lite.app", regular: true)], owner: { _ in 10 })
        XCTAssertEqual(a.map(\.name), ["ego lite"]); XCTAssertEqual(a[0].kind, .app); XCTAssertEqual(a[0].bundle, "/Applications/ego lite.app"); XCTAssertEqual(a[0].procs.count, 2)
    }
    func testWhatCanBeEnded() {
        let a = top([proc(1000, "/opt/homebrew/bin/mysqld"), proc(1001, "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"), proc(1002, "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"),
                     proc(1003, "/usr/libexec/secd"), proc(1004, "/System/Applications/Mail.app/Contents/MacOS/Mail"), proc(1005, "/x/claude.app/Contents/MacOS/claude"), proc(1006, "/x/claude.app/Contents/MacOS/claude"),
                     proc(1007, "/Applications/Claude.app/Contents/MacOS/Claude"), proc(1008, "/Library/Apple/System/x")],
                    [1002: AppInfo(name: "Dock", bundle: nil, regular: false), 1004: AppInfo(name: "Mail", bundle: "/System/Applications/Mail.app", regular: true), 1007: AppInfo(name: "Claude", bundle: "/Applications/Claude.app", regular: true)])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: a.map { ($0.name, $0.kind) }), ["mysqld": .tool, "Finder": .finder, "macOS services": .system, "Mail": .app, "Claude Code": .claude, "Claude": .app])
        XCTAssertEqual(a.first { $0.kind == .claude }?.parts.count, 2)
        XCTAssertEqual(a.first { $0.kind == .system }?.parts.count, 3)
    }

    /// Runs the watch for some hours and returns what it would suggest closing.
    func idle(_ kind: AppUse.Kind = .app, _ name: String = "Notes", regular: Bool = true, hours: Double = 2.1, mb: UInt64 = 400, cpu: Double = 0, waits: Bool = false, step: Double = 30,
              front: (Double) -> Bool = { _ in false }, awake: Bool = false, away: Bool = false, burstEvery: Int? = nil) -> [AppPart] {
        let w = IdleWatch(), id = ProcID(pid: 50, start: 1); var last = [AppUse](), seen: [Int32: Date] = [:], n = 0
        for s in stride(from: 0.0, through: hours * 3600, by: step) {
            let now = t0.addingTimeInterval(s); if front(s) { seen[50] = now }
            n += 1; let c = burstEvery.map { n % $0 == 0 ? 1.0 : 0 } ?? cpu
            last = [AppUse(name: name, kind: kind, regular: regular, parts: [AppPart(id: id, title: name, memory: mb << 20, cpu: c, procs: [id], waits: waits)])]
            w.update(&last, at: now, front: seen, awake: awake ? [50] : [], away: away)
        }
        return w.unused(last[0])
    }
    func testUnusedAppIsSuggestedAfterTwoHours() {
        XCTAssertTrue(idle(hours: 1.9).isEmpty); XCTAssertEqual(idle().count, 1)
        XCTAssertEqual(idle(.tool, "mysqld", regular: false).count, 1)
        XCTAssertEqual(idle(burstEvery: 40).count, 1, "a short burst every 20 minutes is not use")
    }
    func testUsedAppsAreNotSuggested() {
        XCTAssertTrue(idle(front: { $0 > 3600 && $0 < 3700 }).isEmpty, "in front an hour ago")
        XCTAssertTrue(idle(cpu: 0.5).isEmpty, "working in the background")
        XCTAssertTrue(idle(.tool, regular: false, cpu: 0.05).isEmpty, "a tool doing some work")
        XCTAssertTrue(idle(awake: true).isEmpty, "playing music or on a call")
        XCTAssertTrue(idle(away: true).isEmpty, "nobody is at the Mac")
        XCTAssertTrue(idle(step: 600).isEmpty, "the Mac was asleep")
    }
    func testSomeThingsAreNeverSuggested() {
        XCTAssertTrue(idle(mb: 100).isEmpty, "too small to matter"); XCTAssertTrue(idle(regular: false).isEmpty, "menu bar apps")
        XCTAssertTrue(idle(.tool, waits: true).isEmpty, "queues, copies and tool servers")
        for (k, n) in [(AppUse.Kind.claude, "Claude Code"), (.app, "Claude"), (.finder, "Finder"), (.system, "macOS services")] { XCTAssertTrue(idle(k, n).isEmpty, n) }
    }

    /// Claude sessions are only stopped when someone picked that session.
    func testClaudeIsOnlyStoppedOnRequest() throws {
        let dir = FileManager.default.temporaryDirectory.path + "/unstuck-\(getpid())"; try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try "#include <unistd.h>\nint main(){sleep(60);}".write(toFile: dir + "/a.c", atomically: true, encoding: .utf8)
        XCTAssertEqual(Shell.run("/usr/bin/cc", ["-o", dir + "/claude", dir + "/a.c"], timeout: 60).status, 0)
        let p = Process(); p.executableURL = URL(fileURLWithPath: dir + "/claude"); try p.run(); defer { p.terminate() }
        let id = try XCTUnwrap(ProcessReader.identity(p.processIdentifier))
        XCTAssertEqual(ProcessReader.snapshot().procs[id.pid]?.name, "claude")
        XCTAssertEqual(Stopper.stop([id], wait: 1), .stopped); XCTAssertEqual(ProcessReader.identity(id.pid), id, "still running")
        XCTAssertEqual(Stopper.stop([id], claude: true, wait: 3), .stopped); XCTAssertNil(ProcessReader.identity(id.pid))
    }
}
