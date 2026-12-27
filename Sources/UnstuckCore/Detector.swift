import Foundation

public struct Limits: Sendable {
    /// CPU share of one core below which a process tree counts as idle.
    public var idleShare = 0.01
    /// How long a leftover must be seen idle before it is listed.
    public var leftoverIdle: Double = 300
    /// Old leftovers that have barely run since they started are listed after this much watching.
    public var quickLook: Double = 14
    public var quickAge: Double = 3600
    /// Node sessions that still have a parent are only listed after this long.
    public var nodeAge: Double = 6 * 3600
    public var renderStall: Double = 180
    public var pausedFor: Double = 300
    public var simulatorIdle: Double = 600
    public var busyShare = 0.15
    public init() {}
}

public struct Finding: Identifiable, Sendable {
    public enum Kind: String, Sendable { case leftover, staleNode, stalledRender, paused, simulator, notResponding, working, waiting }
    public let id: String
    public let kind: Kind
    public let title: String
    public let place: String?
    public let folder: String?
    public let reason: String
    public let command: String
    /// Everything that Stop would end, parent first.
    public let targets: [Proc]
    public let started: Date
    public let memory: UInt64
    /// CPU use now, where 1.0 is one full core.
    public let cpu: Double
    public var ports: [Int] = []
    public var simulator: String? = nil
    /// Stays the same when the same command is started again, so Keep survives restarts.
    public let signature: String

    public init(id: String, kind: Kind, title: String, place: String?, folder: String?, reason: String, command: String, targets: [Proc],
                started: Date, memory: UInt64, cpu: Double, ports: [Int] = [], simulator: String? = nil, signature: String) {
        self.id = id; self.kind = kind; self.title = title; self.place = place; self.folder = folder; self.reason = reason; self.command = command
        self.targets = targets; self.started = started; self.memory = memory; self.cpu = cpu; self.ports = ports; self.simulator = simulator; self.signature = signature
    }

    public var needsAttention: Bool { kind != .working && kind != .waiting }
    public var rootPID: Int32 { targets.first?.pid ?? 0 }
}

/// Compares snapshots over time and decides what looks stuck.
/// Not safe for concurrent use: call `update` from one queue at a time.
public final class Detector: @unchecked Sendable {
    public var limits: Limits
    private struct Memory { var firstSeen: Date; var lastActive: Date; var lastChange: Date; var pausedSince: Date?; var cpu: Double; var tree: Set<ProcID>; var slept: Double = 0 }
    private var seen: [ProcID: Memory] = [:]
    private var previous: Snapshot?

    public init(limits: Limits = Limits()) { self.limits = limits }

    /// `managed` holds PIDs that launchd looks after, `hung` the apps macOS reports as not responding.
    public func update(_ s: Snapshot, managed: Set<Int32>, hung: [Int32: String] = [:],
                       folder: (Int32) -> String? = ProcessReader.workingFolder, me: UInt32 = getuid()) -> [Finding] {
        let mine = s.procs.values.filter { $0.uid == me }
        let gap = previous.map { max(s.date.timeIntervalSince($0.date), 0.1) }
        // After the Mac has slept, the time away must not count as time spent stuck.
        if let gap, gap > 120 {
            seen = seen.mapValues { m in
                var m = m
                m.firstSeen += gap; m.lastActive += gap; m.lastChange += gap; m.slept += gap; m.pausedSince = m.pausedSince.map { $0 + gap }
                return m
            }
        }
        var share: [Int32: Double] = [:]
        if let gap, let previous {
            for p in mine {
                if let old = previous.procs[p.pid], old.id == p.id { share[p.pid] = max(0, p.cpuSeconds - old.cpuSeconds) / gap }
                else { share[p.pid] = min(p.cpuSeconds / gap, 16) }
            }
        }
        func treeShare(_ t: [Proc]) -> Double { t.reduce(0) { $0 + (share[$1.pid] ?? 0) } }

        var next: [ProcID: Memory] = [:]
        for p in mine where Rules.isJob(p) || p.name == "launchd_sim" {
            let t = s.tree(p.pid), ids = Set(t.map(\.id)), cpu = treeShare(t)
            var m = seen[p.id] ?? Memory(firstSeen: s.date, lastActive: s.date, lastChange: s.date, pausedSince: nil, cpu: 0, tree: ids)
            // The first reading of a process has no CPU rate yet, so it says nothing about activity.
            if seen[p.id] != nil, cpu >= limits.idleShare || ids != m.tree { m.lastActive = s.date }
            if ids != m.tree { m.lastChange = s.date }
            m.cpu = cpu; m.tree = ids
            m.pausedSince = p.paused ? (m.pausedSince ?? s.date) : nil
            next[p.id] = m
        }
        seen = next
        previous = s

        var out: [Finding] = [], used = Set<Int32>()
        func add(_ kind: Finding.Kind, _ targets: [Proc], named: Proc, reason: String, title: String? = nil, simulator: String? = nil) {
            guard let root = targets.first else { return }
            let safe = targets.filter { !Rules.isProtected($0, me: me) }
            guard kind == .simulator || safe.first?.pid == root.pid else { return }
            let dir = kind == .simulator || kind == .notResponding ? nil : folder(named.pid)
            let name = title ?? Rules.title(named)
            let command = named.args.isEmpty ? named.path : Rules.hideSecrets(named.args).joined(separator: " ")
            out.append(Finding(id: "\(kind.rawValue)-\(root.pid)-\(root.id.start)", kind: kind, title: name, place: Rules.place(dir), folder: dir,
                               reason: reason, command: command, targets: kind == .simulator ? targets : safe,
                               started: Date(timeIntervalSince1970: root.id.start), memory: targets.reduce(0) { $0 + $1.memory },
                               cpu: treeShare(targets), simulator: simulator,
                               signature: simulator.map { "simulator|" + $0 } ?? "\(name)|\(dir ?? "")|\(named.args.joined(separator: " "))"))
            used.formUnion(targets.map(\.pid))
        }

        // 1. Apps that stopped answering.
        for (pid, name) in hung.sorted(by: { $0.key < $1.key }) {
            guard let p = s.procs[pid] else { continue }
            add(.notResponding, [p], named: p, reason: "This app has stopped responding. Unsaved work in it will be lost.", title: name)
        }

        // 2. Simulators left on with no app of yours open in them.
        for p in mine where p.name == "launchd_sim" {
            guard let udid = Self.simulatorID(p), let m = seen[p.id] else { continue }
            let t = s.tree(p.pid)
            used.formUnion(t.map(\.pid))
            let appOpen = t.contains { $0.path.contains("/data/Containers/Bundle/Application/") }
            let testing = mine.contains { $0.name == "xcodebuild" }
            if !appOpen, !testing, s.date.timeIntervalSince1970 - p.id.start >= limits.simulatorIdle, s.date.timeIntervalSince(m.firstSeen) >= min(limits.quickLook, limits.simulatorIdle) {
                add(.simulator, t, named: p, reason: "This simulator is on, but none of your apps are open in it.", title: Self.simulatorName(udid), simulator: udid)
            }
        }

        // 3. Renders that stopped making progress.
        for p in mine where Rules.isRenderer(p) && !used.contains(p.pid) && !p.paused {
            guard let m = seen[p.id] else { continue }
            let idle = s.date.timeIntervalSince(m.lastActive)
            if idle >= limits.renderStall {
                add(.stalledRender, s.tree(p.pid), named: p, reason: "This render has done no work for \(Words.span(idle)). Only this render is stopped, not the queue that started it.")
            }
        }

        // 4. Paused jobs.
        for p in mine where p.paused && Rules.isJob(p) && !used.contains(p.pid) {
            guard let since = seen[p.id]?.pausedSince, s.date.timeIntervalSince(since) >= limits.pausedFor else { continue }
            add(.paused, s.tree(p.pid), named: p, reason: "This job is paused and will not finish on its own.")
        }

        // 5. Jobs whose parent is gone.
        for p in mine.sorted(by: { $0.id.start < $1.id.start }) where p.ppid == 1 && Rules.isJob(p) && !Rules.isSimulator(p) && !used.contains(p.pid) && !managed.contains(p.pid) {
            guard let m = seen[p.id] else { continue }
            let t = s.tree(p.pid)
            if t.contains(where: { used.contains($0.pid) || Rules.isProtected($0, me: me) }) { continue }
            let named = Self.speaker(p, in: s)
            if t.contains(where: { $0.name == "sleep" }) {
                add(.waiting, t, named: named, reason: "Waiting in a loop, for example for its next job.")
                continue
            }
            if t.contains(where: { Rules.transfers.contains($0.name.lowercased()) }) {
                add(.waiting, t, named: named, reason: "Copying or downloading files. This uses little CPU even when it is working.")
                continue
            }
            let age = s.date.timeIntervalSince1970 - p.id.start - m.slept, idle = s.date.timeIntervalSince(m.lastActive)
            let lifetime = t.reduce(0) { $0 + $1.cpuSeconds } / max(age, 1)
            let quick = age >= limits.quickAge && lifetime < limits.idleShare && m.cpu < limits.busyShare
                && s.date.timeIntervalSince(m.lastChange) >= limits.quickLook
            if quick || idle >= limits.leftoverIdle {
                add(.leftover, t, named: named, reason: "Whatever started this has closed, and it is doing almost nothing.")
            }
        }

        // 6. Old Node sessions that are still attached to something, such as a forgotten development server.
        for p in mine where p.ppid != 1 && Rules.isNode(p) && !used.contains(p.pid) && !managed.contains(p.pid) {
            guard let m = seen[p.id], let parent = s.procs[p.ppid], !Rules.isNode(parent) else { continue }
            let t = s.tree(p.pid), age = s.date.timeIntervalSince1970 - p.id.start - m.slept
            // Tool servers belong to the app that talks to them and are meant to wait.
            if t.contains(where: { Rules.isToolServer($0) || Rules.isProtected($0, me: me) || used.contains($0.pid) }) { continue }
            let lifetime = t.reduce(0) { $0 + $1.cpuSeconds } / max(age, 1)
            if age >= limits.nodeAge, lifetime < limits.idleShare, s.date.timeIntervalSince(m.lastActive) >= limits.leftoverIdle {
                let app = s.ancestors(of: p.pid).first { !Rules.isJob($0) && !["login", "npm", "disclaimer"].contains($0.name) }
                add(.staleNode, t, named: t.last { Rules.isNode($0) } ?? p, reason: "Open for a long time and hardly used\(app.map { ". It was started from \(AppUse.appName($0))" } ?? "").")
            }
        }

        // 7. Jobs that are doing real work, so it is clear what to leave alone.
        var roots: [Int32: Bool] = [:]
        for p in mine where (share[p.pid] ?? 0) >= limits.busyShare && Rules.isJob(p) && !Rules.isSimulator(p) && !used.contains(p.pid) {
            var root = p
            for a in s.ancestors(of: p.pid) { guard Rules.isJob(a), a.uid == me, !Rules.isProtected(a, me: me) else { break }; root = a }
            if !managed.contains(root.pid) { roots[root.pid] = true }
        }
        for pid in roots.keys.sorted() {
            guard let p = s.procs[pid], !used.contains(pid) else { continue }
            let t = s.tree(pid)
            let renders = t.filter(Rules.isRenderer).count
            add(.working, t, named: Self.speaker(p, in: s), reason: renders > 0 ? "Working now, with \(Words.count(renders, "render")) running." : "Working now.")
        }
        return out
    }

    /// The most recognisable process in a tree: skips shells that only wrap another command.
    static func speaker(_ p: Proc, in s: Snapshot) -> Proc {
        var cur = p, hops = 0
        while hops < 6, Rules.title(cur) == "Shell command", let kid = (s.children[cur.pid] ?? []).compactMap({ s.procs[$0] }).first(where: { Rules.isJob($0) }) {
            cur = kid; hops += 1
        }
        return cur
    }

    static func simulatorID(_ p: Proc) -> String? {
        for a in p.args { if let r = a.range(of: "/Devices/") { return String(a[r.upperBound...].prefix(36)) } }
        return nil
    }

    static func simulatorName(_ udid: String) -> String {
        let plist = NSHomeDirectory() + "/Library/Developer/CoreSimulator/Devices/\(udid)/device.plist"
        return (NSDictionary(contentsOfFile: plist)?["name"] as? String ?? "Simulator") + " simulator"
    }
}

public enum Words {
    public static func count(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : word.hasSuffix("s") ? "es" : "s")" }

    public static func span(_ seconds: Double) -> String {
        let m = Int(seconds / 60)
        if m < 1 { return "less than a minute" }
        if m < 60 { return count(m, "minute") }
        if m < 48 * 60 { return count(m / 60, "hour") }
        return count(m / 1440, "day")
    }

    public static func bytes(_ b: UInt64) -> String {
        let mb = Double(b) / 1_048_576
        return mb >= 1000 ? String(format: "%.1f GB", mb / 1024) : "\(Int(mb.rounded())) MB"
    }
}
