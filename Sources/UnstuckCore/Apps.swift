import Darwin
import Foundation

/// What macOS knows about an open app. Its path alone is not enough, since some browsers run from a temporary copy of themselves.
public struct AppInfo: Sendable {
    public let name: String, bundle: String?, regular: Bool
    /// `regular` apps have windows and a Dock icon. Others live in the menu bar or background.
    public init(name: String, bundle: String?, regular: Bool) { self.name = name; self.bundle = bundle; self.regular = regular }
}

/// One running copy of an app or tool, such as a single Claude Code session.
public struct AppPart: Identifiable, Sendable {
    public let id: ProcID
    public let title: String, place: String?, path: String
    public let memory: UInt64, cpu: Double
    public let procs: [ProcID]
    /// Waiting is its job, as with a queue, a file copy or a tool server.
    public let waits: Bool
    /// Seconds since it was last used or did any real work.
    public var quiet: Double = 0

    public init(id: ProcID, title: String, place: String? = nil, path: String = "", memory: UInt64, cpu: Double, procs: [ProcID], waits: Bool = false, quiet: Double = 0) {
        self.id = id; self.title = title; self.place = place; self.path = path; self.memory = memory; self.cpu = cpu; self.procs = procs; self.waits = waits; self.quiet = quiet
    }
}

/// One app with all of its helper processes.
public struct AppUse: Identifiable, Sendable {
    /// Decides how it is ended: apps are asked to quit, tools are stopped, Finder is reopened and macOS itself is left alone.
    public enum Kind: Sendable { case app, tool, claude, finder, system }
    public var id: String { name }
    public let name: String, kind: Kind, bundle: String?, regular: Bool
    public var parts: [AppPart]
    public var memory: UInt64 { parts.reduce(0) { $0 + $1.memory } }
    public var cpu: Double { parts.reduce(0) { $0 + $1.cpu } }
    public var procs: [ProcID] { parts.flatMap(\.procs) }

    public init(name: String, kind: Kind, bundle: String? = nil, regular: Bool = false, parts: [AppPart]) { self.name = name; self.kind = kind; self.bundle = bundle; self.regular = regular; self.parts = parts }

    /// The heaviest apps, by memory and processor use together.
    public static func top(_ now: Snapshot, since old: Snapshot?, apps: [Int32: AppInfo] = [:], limit: Int = 20, me: UInt32 = getuid(),
                           owner: (Int32) -> Int32 = Owner.of, folder: (Int32) -> String? = ProcessReader.workingFolder) -> [AppUse] {
        let gap = old.map { max(now.date.timeIntervalSince($0.date), 0.1) }
        var groups: [Int32: [Proc]] = [:]
        for p in now.procs.values where p.uid == me && !Rules.isSimulator(p) { groups[owner(p.pid), default: []].append(p) }
        // Several sessions of one tool, or many small services, read better as one line.
        var merged: [String: (use: AppUse, most: UInt64, roots: [Proc])] = [:]
        for (id, list) in groups {
            guard let root = now.procs[id] ?? list.min(by: { $0.id.start < $1.id.start }) else { continue }
            var cpu = 0.0
            if let gap, let old { for p in list { if let o = old.procs[p.pid], o.id == p.id { cpu += max(0, p.cpuSeconds - o.cpuSeconds) / gap } } }
            let info = apps[root.pid], (name, kind) = identify(root, info, me: me), memory = list.reduce(0) { $0 + $1.memory }
            let waits = list.contains { $0.name == "sleep" || Rules.transfers.contains($0.name.lowercased()) || Rules.isToolServer($0) }
            let part = AppPart(id: root.id, title: kind == .tool ? Rules.title(root) : name, path: root.path, memory: memory, cpu: cpu, procs: list.map(\.id), waits: waits)
            var m = merged[name] ?? (AppUse(name: name, kind: kind, parts: []), 0, [])
            if m.roots.isEmpty || memory > m.most {
                let bundle = info?.bundle ?? root.path.range(of: ".app/").map { String(root.path[..<$0.lowerBound]) + ".app" }
                m.use = AppUse(name: name, kind: kind, bundle: kind == .system || kind == .claude ? nil : bundle, regular: info?.regular ?? false, parts: m.use.parts); m.most = memory
            }
            m.use.parts.append(part); m.roots.append(root)
            merged[name] = m
        }
        // A full core counts about as much as 2 GB of memory.
        return merged.values.map(\.use).filter { $0.memory > 100 << 20 || $0.cpu > 0.2 }.sorted { weight($0) > weight($1) }.prefix(limit).map { a in
            var a = a
            a.parts.sort { $0.memory > $1.memory }
            // Folders tell copies apart, so they are only looked up when there is more than one.
            if a.parts.count > 1, a.kind == .tool || a.kind == .claude { a.parts = a.parts.map { p in AppPart(id: p.id, title: p.title, place: Rules.place(folder(p.id.pid)), path: p.path, memory: p.memory, cpu: p.cpu, procs: p.procs, waits: p.waits) } }
            return a
        }
    }

    private static func weight(_ a: AppUse) -> Double { Double(a.memory) / Double(2 << 30) + a.cpu }

    static func identify(_ p: Proc, _ info: AppInfo?, me: UInt32) -> (name: String, kind: Kind) {
        if p.name == "claude" { return ("Claude Code", .claude) }
        if p.path.hasPrefix("/System/Library/CoreServices/Finder.app/") { return ("Finder", .finder) }
        // Mail, Safari and other Apple apps can be quit. The rest of the system folder is macOS itself.
        if p.path.hasPrefix("/System/") { if let info, info.regular, !p.path.hasPrefix("/System/Library/") { return (info.name, .app) }; return ("macOS services", .system) }
        if ["/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"].contains(where: { p.path.hasPrefix($0) }) { return ("macOS services", .system) }
        if let info { return (info.name, Rules.isProtected(p, me: me, claude: true) ? .system : .app) }
        return (appName(p), Rules.isProtected(p, me: me) ? .system : .tool)
    }

    static func appName(_ p: Proc) -> String {
        guard let r = p.path.range(of: ".app/Contents/") else { return p.name }
        return (String(p.path[..<r.lowerBound]) as NSString).lastPathComponent
    }
}

/// Notices apps and tools that hold memory without being used.
/// Not safe for concurrent use: call `update` from one queue at a time.
public final class IdleWatch {
    /// How long something must go unused, and how much memory it must hold, before it is worth mentioning.
    public var after: Double = 2 * 3600, minimum: UInt64 = 300 << 20
    /// Processor use, in cores, that counts as working. Open apps always do a little.
    public var appWork = 0.15, toolWork = 0.02
    private struct Seen { var used: Date; var cpu: Double }
    private var seen: [ProcID: Seen] = [:]
    private var last: Date?
    public init() {}

    /// `front` holds when each app was last in front. `awake` holds processes that keep the Mac awake, for example to play music.
    /// While nobody is at the Mac, open apps are not counted as unused.
    public func update(_ apps: inout [AppUse], at now: Date, front: [Int32: Date], awake: Set<Int32>, away: Bool) {
        let gap = last.map { max(now.timeIntervalSince($0), 0) } ?? 0, slept = gap > 120
        var next: [ProcID: Seen] = [:]
        for a in apps.indices {
            for i in apps[a].parts.indices {
                let p = apps[a].parts[i], app = apps[a].kind == .app
                var s = seen[p.id] ?? Seen(used: now, cpu: p.cpu)
                if slept || (app && away) { s.used += gap }
                // Averaged over about five minutes, so that a short burst does not count as work.
                s.cpu += (p.cpu - s.cpu) * (1 - exp(-min(gap, 120) / 300))
                if s.cpu >= (app ? appWork : toolWork) || p.procs.contains(where: { awake.contains($0.pid) }) { s.used = now }
                if let f = front[p.id.pid] { s.used = max(s.used, f) }
                s.used = min(s.used, now)
                next[p.id] = s
                apps[a].parts[i].quiet = now.timeIntervalSince(s.used)
            }
        }
        seen = next; last = now
    }

    /// The parts of an app that have not been used for a while, if together they hold enough memory to matter.
    public func unused(_ a: AppUse, sooner: Bool = false) -> [AppPart] {
        guard a.kind == .tool || (a.kind == .app && a.regular && a.name != "Claude") else { return [] }
        let idle = a.parts.filter { $0.quiet >= (sooner ? after / 2 : after) && !$0.waits }
        return idle.reduce(0) { $0 + $1.memory } >= minimum ? idle : []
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
