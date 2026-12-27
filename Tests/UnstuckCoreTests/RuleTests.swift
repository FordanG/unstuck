import XCTest
@testable import UnstuckCore

final class RuleTests: XCTestCase {
    let me: UInt32 = 501, t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func proc(_ pid: Int32, _ ppid: Int32, _ path: String, _ args: [String] = [], age: Double = 90_000, cpu: Double = 1, uid: UInt32 = 501, paused: Bool = false) -> Proc {
        Proc(id: ProcID(pid: pid, start: t0.timeIntervalSince1970 - age), ppid: ppid, uid: uid, paused: paused, path: path, args: args, cpuSeconds: cpu)
    }

    /// Feeds the same processes for `seconds`, with `rate` CPU per second for chosen PIDs.
    func run(_ procs: [Proc], seconds: Double, rate: [Int32: Double] = [:], managed: Set<Int32> = [], hung: [Int32: String] = [:]) -> [Finding] {
        let d = Detector(); var out: [Finding] = []
        for step in stride(from: 0.0, through: seconds, by: 5) {
            let ps = procs.map { p -> Proc in var q = p; q.cpuSeconds += (rate[p.pid] ?? 0) * step; return q }
            out = d.update(Snapshot(date: t0.addingTimeInterval(step), procs: ps), managed: managed, hung: hung, folder: { _ in "/tmp/x" }, me: me)
        }
        return out
    }

    func testOldIdleOrphanIsLeftover() {
        let f = run([proc(10, 1, "/opt/homebrew/bin/node", ["node", "--require", "/a/loopback.cjs", "--import", "tsx", "src/server.ts"]), proc(11, 10, "/x/esbuild")], seconds: 20)
        XCTAssertEqual(f.map(\.kind), [.leftover]); XCTAssertEqual(f[0].title, "server.ts"); XCTAssertEqual(f[0].targets.map(\.pid), [10, 11])
    }
    func testNewIdleOrphanNeedsFiveMinutes() {
        let p = proc(10, 1, "/usr/bin/python3", ["python3", "a.py"], age: 60)
        XCTAssertTrue(run([p], seconds: 200).isEmpty); XCTAssertEqual(run([p], seconds: 320).first?.kind, .leftover)
    }
    func testLaunchdServiceIsIgnored() { XCTAssertTrue(run([proc(10, 1, "/usr/bin/python3", ["python3", "dash.py"])], seconds: 600, managed: [10]).isEmpty) }
    func testJobWithLivingParentIsIgnored() { XCTAssertTrue(run([proc(9, 1, "/Applications/T.app/Contents/MacOS/T"), proc(10, 9, "/usr/bin/python3", ["python3", "mcp.py"])], seconds: 600).isEmpty) }
    func testQueueWithActiveRenderIsWorking() {
        let f = run([proc(10, 1, "/bin/sh", ["sh", "runner.sh"]), proc(11, 10, "/usr/bin/python3", ["python3", "render.py"]), proc(12, 11, "/Applications/Blender.app/Contents/MacOS/Blender", ["Blender", "-b", "-P", "pen.py"])], seconds: 400, rate: [12: 1.5])
        XCTAssertEqual(f.map(\.kind), [.working]); XCTAssertEqual(f[0].title, "runner.sh"); XCTAssertEqual(f[0].reason, "Working now, with 1 render running.")
    }
    func testQueueWaitingIsNotStuck() { XCTAssertEqual(run([proc(10, 1, "/bin/sh", ["sh", "runner.sh"]), proc(11, 10, "/bin/sleep")], seconds: 600).map(\.kind), [.waiting]) }
    func testStalledRenderIsFoundButNotItsQueue() {
        let f = run([proc(9, 1, "/Applications/T.app/Contents/MacOS/T"), proc(10, 9, "/usr/bin/python3", ["python3", "pool.py"]), proc(12, 10, "/Applications/Blender.app/Contents/MacOS/Blender", ["Blender", "-b", "-P", "pen.py"], age: 400)], seconds: 200)
        XCTAssertEqual(f.map(\.kind), [.stalledRender]); XCTAssertEqual(f[0].targets.map(\.pid), [12])
    }
    func testBlenderWindowIsNotAStalledRender() { XCTAssertTrue(run([proc(12, 1, "/Applications/Blender.app/Contents/MacOS/Blender", ["Blender"])], seconds: 600).isEmpty) }
    func testPausedJob() { XCTAssertEqual(run([proc(9, 1, "/Applications/T.app/Contents/MacOS/T"), proc(10, 9, "/usr/bin/python3", ["python3", "a.py"], paused: true)], seconds: 310).map(\.kind), [.paused]) }
    func testClaudeOtherUsersAndSystemAreNeverListed() {
        XCTAssertTrue(run([proc(10, 1, "/x/claude.app/Contents/MacOS/claude"), proc(11, 1, "/usr/bin/python3", ["python3", "r.py"], uid: 0)], seconds: 600).isEmpty)
        XCTAssertTrue(run([proc(10, 1, "/bin/zsh", ["zsh", "x.sh"]), proc(11, 10, "/x/claude")], seconds: 600).isEmpty)
        XCTAssertTrue(Rules.isProtected(proc(20, 1, "/System/Library/a"), me: me)); XCTAssertTrue(Rules.isProtected(proc(1, 0, "/sbin/launchd"), me: me))
    }
    func testHungApp() { XCTAssertEqual(run([proc(30, 1, "/Applications/Foo.app/Contents/MacOS/Foo")], seconds: 5, hung: [30: "Foo"]).map(\.title), ["Foo"]) }
    func testSlowTransferIsNotLeftover() { XCTAssertEqual(run([proc(10, 1, "/opt/homebrew/bin/rclone", ["rclone", "copy", "a", "b"])], seconds: 600).map(\.kind), [.waiting]) }
    func testSleepOfTheMacDoesNotCount() {
        let d = Detector(), p = proc(10, 1, "/usr/bin/python3", ["python3", "a.py"], age: 60)
        for s in [0.0, 5, 10, 30_000, 30_005] {
            XCTAssertTrue(d.update(Snapshot(date: t0.addingTimeInterval(s), procs: [p]), managed: [], folder: { _ in nil }, me: me).isEmpty, "at \(s)")
        }
    }
    func testText() { XCTAssertEqual(Words.span(61), "1 minute"); XCTAssertEqual(Words.span(7200), "2 hours"); XCTAssertEqual(Words.span(300_000), "3 days") }
    func testForgottenDevServerIsListedButToolServersAreNot() {
        let term = proc(9, 1, "/Applications/Terminal.app/Contents/MacOS/Terminal"), node = "/opt/homebrew/bin/node"
        let f = run([term, proc(8, 9, "/bin/zsh", ["-zsh"]), proc(10, 8, node, ["node", "/x/npm", "run", "dev"]), proc(11, 10, node, ["node", "/x/vite.js"])], seconds: 320)
        XCTAssertEqual(f.map(\.kind), [.staleNode]); XCTAssertEqual(f[0].title, "vite.js"); XCTAssertEqual(f[0].targets.map(\.pid), [10, 11]); XCTAssertTrue(f[0].reason.contains("Terminal"))
        XCTAssertTrue(run([term, proc(10, 9, node, ["node", "vite.js"], age: 3600)], seconds: 320).isEmpty)
        XCTAssertTrue(run([term, proc(10, 9, node, ["node", "vite.js"])], seconds: 320, rate: [10: 0.05]).isEmpty)
        XCTAssertTrue(run([term, proc(10, 9, node, ["npm", "exec", "some-mcp@latest"]), proc(11, 10, node, ["node", "x"])], seconds: 320).isEmpty)
    }
    func testSecretsAreHidden() {
        XCTAssertEqual(Rules.hideSecrets(["node", "--header", "Authorization: Bearer abc", "--token", "s3", "--api-key=k", "PASSWORD=p", "a.ts"]), ["node", "--header", "Authorization: Bearer •••", "--token", "•••", "--api-key=•••", "PASSWORD=•••", "a.ts"])
        XCTAssertEqual(Rules.hideSecrets(["x", "Authorization:", "Bearer", "abc", "y"]), ["x", "Authorization:", "•••", "•••", "y"])
    }
}
