import Darwin
import Foundation

public enum StopResult: Equatable, Sendable {
    case stopped
    /// Still running after a normal request. These can be forced.
    case stillRunning([ProcID])
    case failed(String)
}

public enum Stopper {
    /// Asks every process in the finding to quit, parent first so that queues do not start replacements.
    public static func stop(_ f: Finding, force: Bool = false, wait: Double = 6) -> StopResult {
        if let udid = f.simulator {
            let r = Shell.run("/usr/bin/xcrun", ["simctl", "shutdown", udid], timeout: 60)
            return r.status == 0 || ProcessReader.identity(f.rootPID) != f.targets.first?.id ? .stopped : .failed("The simulator did not shut down.")
        }
        return stop(f.targets.map(\.id), force: force, wait: wait)
    }

    /// Asks these processes and everything below them to quit. `claude` allows Claude sessions, which are otherwise always left alone.
    public static func stop(_ ids: [ProcID], force: Bool = false, claude: Bool = false, wait: Double = 6) -> StopResult {
        // Take in children that started since the list was drawn, but only under processes that are still the same ones.
        let now = ProcessReader.snapshot()
        var targets: [Proc] = [], taken = Set<ProcID>()
        for t in ids where now.procs[t.pid]?.id == t {
            for p in now.tree(t.pid) where !Rules.isProtected(p, claude: claude) && taken.insert(p.id).inserted { targets.append(p) }
        }
        if targets.isEmpty { return .stopped }
        for t in targets { send(force ? SIGKILL : SIGTERM, to: t.id) }
        // A paused process only receives the request once it is allowed to run again.
        for t in targets where t.paused && !force { send(SIGCONT, to: t.id) }
        let end = Date().addingTimeInterval(wait)
        var left = targets.map(\.id)
        while true {
            left = left.filter { ProcessReader.identity($0.pid) == $0 }
            if left.isEmpty { return .stopped }
            if Date() >= end { return .stillRunning(left) }
            usleep(150_000)
        }
    }

    /// Checks the identity again right before the signal, so a reused PID is never hit.
    private static func send(_ sig: Int32, to id: ProcID) {
        guard id.pid > 1, id.pid != getpid(), ProcessReader.identity(id.pid) == id else { return }
        kill(id.pid, sig)
    }
}

public struct Health: Sendable {
    public var load: Double = 0
    public var cores: Int = 1
    public var swapUsed: UInt64 = 0
    public var memoryPressure: Int32 = 1
    public var diskFree: UInt64 = 0

    public static func read() -> Health {
        var h = Health()
        var l = [0.0, 0, 0]; getloadavg(&l, 3); h.load = l[0]
        h.cores = ProcessInfo.processInfo.activeProcessorCount
        var sw = xsw_usage(); var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &sw, &size, nil, 0) == 0 { h.swapUsed = sw.xsu_used }
        size = 4; sysctlbyname("kern.memorystatus_vm_pressure_level", &h.memoryPressure, &size, nil, 0)
        let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        h.diskFree = UInt64(max(0, v?.volumeAvailableCapacityForImportantUsage ?? 0))
        return h
    }
}

public enum System {
    /// PIDs that launchd started as services. macOS or their installer looks after these.
    public static func managedPIDs() -> Set<Int32> {
        Set(Shell.run("/bin/launchctl", ["list"]).out.split(separator: "\n").compactMap { Int32($0.split(separator: "\t").first ?? "") })
    }

    /// Ports that the given processes listen on.
    public static func listeningPorts(_ pids: [Int32]) -> [Int32: [Int]] {
        guard !pids.isEmpty else { return [:] }
        let list = pids.map(String.init).joined(separator: ",")
        var out: [Int32: Set<Int>] = [:], cur: Int32 = 0
        for line in Shell.run("/usr/sbin/lsof", ["-nP", "-a", "-p", list, "-iTCP", "-sTCP:LISTEN", "-Fpn"]).out.split(separator: "\n") {
            if line.first == "p" { cur = Int32(line.dropFirst()) ?? 0 }
            else if line.first == "n", let port = Int(line.split(separator: ":").last ?? "") { out[cur, default: []].insert(port) }
        }
        return out.mapValues { $0.sorted() }
    }
}
