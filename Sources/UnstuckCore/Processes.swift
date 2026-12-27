import Darwin
import Foundation

/// A process is identified by its PID and its start time, because macOS reuses PIDs.
public struct ProcID: Hashable, Codable, Sendable {
    public let pid: Int32
    public let start: Double
    public init(pid: Int32, start: Double) { self.pid = pid; self.start = start }
}

public struct Proc: Sendable {
    public let id: ProcID
    public let ppid: Int32
    public let uid: UInt32
    public let paused: Bool
    public let path: String
    public var args: [String] = []
    /// Total CPU seconds since the process started.
    public var cpuSeconds: Double = 0
    /// Memory footprint in bytes, including compressed and swapped memory.
    public var memory: UInt64 = 0

    public var pid: Int32 { id.pid }
    public var name: String { (path as NSString).lastPathComponent }

    public init(id: ProcID, ppid: Int32, uid: UInt32, paused: Bool = false, path: String,
                args: [String] = [], cpuSeconds: Double = 0, memory: UInt64 = 0) {
        self.id = id; self.ppid = ppid; self.uid = uid; self.paused = paused; self.path = path
        self.args = args; self.cpuSeconds = cpuSeconds; self.memory = memory
    }
}

public struct Snapshot: Sendable {
    public let date: Date
    public let procs: [Int32: Proc]
    public let children: [Int32: [Int32]]

    public init(date: Date, procs: [Proc]) {
        self.date = date
        self.procs = Dictionary(procs.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        self.children = Dictionary(grouping: procs.filter { $0.pid != $0.ppid }, by: \.ppid).mapValues { $0.map(\.pid).sorted() }
    }

    /// The process and everything below it, parent first.
    public func tree(_ root: Int32) -> [Proc] {
        var out: [Proc] = [], queue = [root], seen = Set<Int32>()
        while !queue.isEmpty {
            let pid = queue.removeFirst()
            guard seen.insert(pid).inserted, let p = procs[pid] else { continue }
            out.append(p)
            queue += children[pid] ?? []
        }
        return out
    }

    public func ancestors(of pid: Int32) -> [Proc] {
        var out: [Proc] = [], cur = procs[pid]?.ppid ?? 0, seen = Set<Int32>()
        while cur > 1, seen.insert(cur).inserted, let p = procs[cur] { out.append(p); cur = p.ppid }
        return out
    }
}

public enum ProcessReader {
    private static let tick: Double = {
        var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
        return Double(tb.numer) / Double(tb.denom) / 1e9
    }()

    public static func snapshot() -> Snapshot {
        let me = getuid()
        let procs = kinfo().map { k -> Proc in
            let pid = k.kp_proc.p_pid
            let uid = k.kp_eproc.e_ucred.cr_uid
            var p = Proc(id: ProcID(pid: pid, start: startTime(k)), ppid: k.kp_eproc.e_ppid, uid: uid,
                         paused: Int32(k.kp_proc.p_stat) == SSTOP, path: path(pid) ?? comm(k))
            if uid == me {
                let u = usage(pid)
                p.cpuSeconds = u.cpu; p.memory = u.memory
                if Rules.wantsArguments(p) { p.args = arguments(pid) }
            }
            return p
        }
        return Snapshot(date: Date(), procs: procs)
    }

    /// Current identity of a PID, or nil when it no longer exists or has already exited.
    public static func identity(_ pid: Int32) -> ProcID? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var k = kinfo_proc(); var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &k, &size, nil, 0) == 0, size > 0, k.kp_proc.p_pid == pid,
              Int32(k.kp_proc.p_stat) != SZOMB else { return nil }
        return ProcID(pid: pid, start: startTime(k))
    }

    public static func workingFolder(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let s = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        return s.isEmpty ? nil : s
    }

    private static func kinfo() -> [kinfo_proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        for _ in 0..<4 {
            var size = 0
            guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { return [] }
            size += 64 * MemoryLayout<kinfo_proc>.stride
            var list = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
            if sysctl(&mib, 3, &list, &size, nil, 0) == 0 {
                return Array(list.prefix(size / MemoryLayout<kinfo_proc>.stride)).filter { Int32($0.kp_proc.p_stat) != SZOMB && $0.kp_proc.p_pid > 0 }
            }
        }
        return []
    }

    private static func startTime(_ k: kinfo_proc) -> Double {
        let t = k.kp_proc.p_un.__p_starttime
        return Double(t.tv_sec) + Double(t.tv_usec) / 1e6
    }

    private static func comm(_ k: kinfo_proc) -> String {
        var c = k.kp_proc.p_comm
        return withUnsafeBytes(of: &c) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }

    private static func path(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buf, 4096) > 0 ? String(cString: buf) : nil
    }

    private static func usage(_ pid: Int32) -> (cpu: Double, memory: UInt64) {
        var r = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &r) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard ok == 0 else { return (0, 0) }
        return (Double(r.ri_user_time + r.ri_system_time) * tick, r.ri_phys_footprint)
    }

    static func arguments(_ pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = buf.withUnsafeBytes { Int($0.load(as: Int32.self)) }
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }        // executable path
        while i < size, buf[i] == 0 { i += 1 }        // padding
        var out: [String] = []
        while out.count < argc, i < size {
            let from = i
            while i < size, buf[i] != 0 { i += 1 }
            out.append(String(decoding: buf[from..<i], as: UTF8.self))
            i += 1
        }
        return out
    }
}

public enum Shell {
    /// Runs a tool and returns its output. Gives up after `timeout` seconds.
    public static func run(_ tool: String, _ args: [String], timeout: Double = 8) -> (status: Int32, out: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit(); killer.cancel()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
