import Darwin
import Foundation

/// One app with all of its helper processes.
public struct AppUse: Identifiable, Sendable {
    public let id: Int32
    public let name: String
    public let path: String
    public let memory: UInt64
    public let cpu: Double
    public let procs: [ProcID]
    public enum Hold: Sendable { case system, protected }
    /// Why the app offers no actions for it, if it does not.
    public let hold: Hold?
    public var canChange: Bool { hold == nil }
    /// The app itself, for its icon.
    public var bundle: String? { path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" } }

    public init(id: Int32, name: String, path: String, memory: UInt64, cpu: Double, procs: [ProcID], hold: Hold? = nil) {
        self.id = id; self.name = name; self.path = path; self.memory = memory; self.cpu = cpu; self.procs = procs; self.hold = hold
    }

    /// The heaviest apps, by memory and processor use together.
    public static func top(_ now: Snapshot, since old: Snapshot?, limit: Int = 12, me: UInt32 = getuid(), owner: (Int32) -> Int32 = Owner.of) -> [AppUse] {
        let gap = old.map { max(now.date.timeIntervalSince($0.date), 0.1) }
        var groups: [Int32: [Proc]] = [:]
        for p in now.procs.values where p.uid == me && !Rules.isSimulator(p) { groups[owner(p.pid), default: []].append(p) }
        let all = groups.compactMap { id, list -> AppUse? in
            guard let root = now.procs[id] ?? list.min(by: { $0.id.start < $1.id.start }) else { return nil }
            var cpu = 0.0
            if let gap, let old { for p in list { if let o = old.procs[p.pid], o.id == p.id { cpu += max(0, p.cpuSeconds - o.cpuSeconds) / gap } } }
            let app = root.path.contains(".app/Contents/MacOS/"), claude = root.name.lowercased() == "claude"
            let hold: Hold? = claude ? .protected : !app || Rules.isProtected(root, me: me) ? .system : nil
            return AppUse(id: root.pid, name: displayName(root), path: root.path, memory: list.reduce(0) { $0 + $1.memory }, cpu: cpu, procs: list.map(\.id), hold: hold)
        }
        // Several sessions of one tool, or many small services, read better as one line.
        let merged = Dictionary(grouping: all, by: \.name).values.map { same -> AppUse in
            let first = same.max { $0.memory < $1.memory }!
            return AppUse(id: first.id, name: first.name, path: first.path, memory: same.reduce(0) { $0 + $1.memory }, cpu: same.reduce(0) { $0 + $1.cpu }, procs: same.flatMap(\.procs), hold: first.hold)
        }
        // A full core counts about as much as 2 GB of memory.
        return Array(merged.filter { $0.memory > 100 << 20 || $0.cpu > 0.2 }.sorted { weight($0) > weight($1) }.prefix(limit))
    }

    private static func weight(_ a: AppUse) -> Double { Double(a.memory) / Double(2 << 30) + a.cpu }

    static func displayName(_ p: Proc) -> String {
        if p.name == "claude" { return "Claude Code and its jobs" }
        // Finder is the only app people know by name in the system's own folder.
        if p.name != "Finder", ["/System/Library/", "/usr/libexec/", "/usr/sbin/"].contains(where: { p.path.hasPrefix($0) }) { return "macOS services" }
        return appName(p)
    }

    static func appName(_ p: Proc) -> String {
        guard let r = p.path.range(of: ".app/Contents/") else { return p.name }
        return (String(p.path[..<r.lowerBound]) as NSString).lastPathComponent
    }
}

/// Finds which app a helper process belongs to, the way Activity Monitor groups them.
public enum Owner {
    private typealias Call = @convention(c) (Int32) -> Int32
    private static let call: Call? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid").map { unsafeBitCast($0, to: Call.self) }
    public static func of(_ pid: Int32) -> Int32 { let r = call?(pid) ?? pid; return r > 0 ? r : pid }
}

/// Lets macOS run a process only when nothing more important needs the processor. This can be undone at any time.
public enum Pace {
    private static let process: Int32 = 4, background: Int32 = 0x1000  // PRIO_DARWIN_PROCESS and PRIO_DARWIN_BG

    @discardableResult public static func set(slow: Bool, _ ids: [ProcID]) -> Int {
        // Processes started since then inherited the slow pace, so they go back to normal as well.
        var ids = ids
        if !slow { let now = ProcessReader.snapshot(); ids = Array(Set(ids.filter { now.procs[$0.pid]?.id == $0 }.flatMap { now.tree($0.pid).map(\.id) })) }
        return ids.filter { id in
            guard id.pid > 1, id.pid != getpid(), ProcessReader.identity(id.pid) == id else { return false }
            return setpriority(process, id_t(id.pid), slow ? background : 0) == 0
        }.count
    }
}
