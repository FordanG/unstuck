import XCTest
@testable import UnstuckCore

/// These start small real processes, and only ever stop those.
final class LiveTests: XCTestCase {
    /// Starts a command whose parent then exits, and returns its PID.
    func orphan(_ command: String) throws -> Int32 {
        let r = Shell.run("/bin/sh", ["-c", "(\(command)) >/dev/null 2>&1 & echo $!"])
        let pid = try XCTUnwrap(Int32(r.out.trimmingCharacters(in: .whitespacesAndNewlines)))
        addTeardownBlock { if ProcessReader.identity(pid) != nil { kill(pid, SIGKILL) } }
        for _ in 0..<40 { if ProcessReader.snapshot().procs[pid]?.ppid == 1 { break }; usleep(50_000) }
        usleep(400_000)
        return pid
    }
    func find(_ pid: Int32) -> Finding? {
        var l = Limits(); l.leftoverIdle = 1.5; l.pausedFor = 1
        let d = Detector(limits: l); var f: Finding?
        for _ in 0..<5 { f = d.update(ProcessReader.snapshot(), managed: []).first { $0.targets.contains { $0.pid == pid } }; usleep(600_000) }
        return f
    }
    let nap = "exec /usr/bin/perl -e 'sleep 300'"

    func testFindsAndStopsALeftoverWithItsChild() throws {
        let pid = try orphan("exec /usr/bin/perl -e 'fork(); sleep 300'")
        let f = try XCTUnwrap(find(pid)); let kids = f.targets.map(\.id)
        XCTAssertEqual(f.kind, .leftover); XCTAssertEqual(kids.count, 2)
        XCTAssertEqual(Stopper.stop(f), .stopped)
        for k in kids { XCTAssertNotEqual(ProcessReader.identity(k.pid), k) }
    }
    func testStubbornProcessNeedsForce() throws {
        let pid = try orphan("exec /usr/bin/perl -e '$SIG{TERM}=\"IGNORE\"; sleep 300 while 1'")
        let f = try XCTUnwrap(find(pid))
        XCTAssertEqual(Stopper.stop(f, wait: 1), .stillRunning([f.targets[0].id]))
        XCTAssertEqual(Stopper.stop(f, force: true, wait: 3), .stopped)
    }
    func testPausedProcessStops() throws {
        let pid = try orphan(nap); kill(pid, SIGSTOP)
        let f = try XCTUnwrap(find(pid)); XCTAssertEqual(f.kind, .paused)
        XCTAssertEqual(Stopper.stop(f, wait: 3), .stopped)
    }
    func testReusedPIDIsNotTouched() throws {
        let pid = try orphan(nap); let real = try XCTUnwrap(ProcessReader.snapshot().procs[pid])
        let old = Proc(id: ProcID(pid: pid, start: real.id.start - 100), ppid: 1, uid: real.uid, path: real.path)
        let f = Finding(id: "x", kind: .leftover, title: "", place: nil, folder: nil, reason: "", command: "", targets: [old], started: Date(), memory: 0, cpu: 0, signature: "")
        XCTAssertEqual(Stopper.stop(f, wait: 1), .stopped)
        XCTAssertNotNil(ProcessReader.identity(pid), "a different process with the same PID must survive")
    }
    func testBusyOrphanIsWorking() throws { XCTAssertEqual(find(try orphan("exec /usr/bin/perl -e '1 while 1'"))?.kind, .working) }
    func testReadingsMatchPS() throws {
        let pid = getpid(), p = try XCTUnwrap(ProcessReader.snapshot().procs[pid])
        let t = Shell.run("/bin/ps", ["-o", "time=", "-p", "\(pid)"]).out.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        XCTAssertEqual(p.cpuSeconds, Double(t[0])! * 60 + Double(t[1])!, accuracy: 0.6); XCTAssertGreaterThan(p.memory, 1_000_000)
    }
    func testSlowingDownCanBeUndone() throws {
        let pid = try orphan(nap), id = try XCTUnwrap(ProcessReader.identity(pid))
        func priority() -> Int { Int(Shell.run("/bin/ps", ["-o", "pri=", "-p", "\(pid)"]).out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1 }
        let normal = priority()
        XCTAssertEqual(Pace.set(slow: true, [id]), 1); XCTAssertLessThan(priority(), normal)
        XCTAssertEqual(Pace.set(slow: false, [id]), 1); XCTAssertEqual(priority(), normal)
        XCTAssertEqual(Pace.set(slow: true, [ProcID(pid: pid, start: id.start - 5)]), 0)
    }
    func testNormalSpeedReachesChildrenStartedMeanwhile() throws {
        let pid = try orphan("/bin/sleep 1; /bin/sleep 8; true"), id = try XCTUnwrap(ProcessReader.identity(pid))
        func child() -> Int32? { ProcessReader.snapshot().children[pid]?.first }
        func priority(_ p: Int32) -> Int { Int(Shell.run("/bin/ps", ["-o", "pri=", "-p", "\(p)"]).out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1 }
        let first = child(); Pace.set(slow: true, [id])
        for _ in 0..<60 { if let c = child(), c != first { break }; usleep(100_000) }  // The second child starts after the slowdown and lives long enough to check.
        let kid = try XCTUnwrap(child()); XCTAssertNotEqual(kid, first); XCTAssertLessThan(priority(kid), 10)
        XCTAssertEqual(Pace.set(slow: false, [id]), 2); XCTAssertGreaterThan(priority(kid), 10)
    }
}
