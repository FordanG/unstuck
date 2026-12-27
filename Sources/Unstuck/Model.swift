import AppKit
import CryptoKit
import ServiceManagement
import SwiftUI
import UnstuckCore

struct KeptItem: Codable, Identifiable, Hashable { var id: String; var title: String }
struct StoppedItem: Codable, Identifiable, Hashable { var id = UUID(); var title: String; var place: String?; var date: Date; var forced: Bool }

@MainActor
final class Model: ObservableObject {
    enum Tab: String, CaseIterable { case stuck = "Stuck", apps = "Apps", storage = "Storage" }
    enum RowState: Equatable { case stopping, needsForce, failed(String) }

    @Published var findings: [Finding] = []
    @Published var health = Health.read()
    @Published var ready = false
    @Published var rows: [String: RowState] = [:]
    @Published var kept: [KeptItem] = load("kept") { didSet { save(kept, "kept"); changed?() } }
    @Published var stopped: [StoppedItem] = load("stopped") { didSet { save(stopped, "stopped") } }
    @Published var tab = Tab.stuck { didSet { if tab == .storage { storage.scanIfNeeded() } } }
    @Published var apps: [AppUse] = []
    /// Processes that were slowed down, by app or job name. Saved so they can be put back even after a crash.
    @Published var slowed: [String: [ProcID]] = [:] { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(slowed), forKey: "slowed") } }
    lazy var storage = StorageModel()
    /// What just happened, shown briefly under the headline.
    @Published var notice: String?
    @Published var opensAtLogin = SMAppService.mainApp.status == .enabled
    @Published var loginError: String?

    /// Called whenever the number in the menu bar may have changed.
    var changed: (() -> Void)?
    /// Checks more often while someone is looking.
    var watching = false { didSet { if watching, !oldValue { schedule(after: 0) } } }

    private let worker: Worker
    init(limits: Limits = Limits()) { worker = Worker(limits: limits) }
    private let queue = DispatchQueue(label: "unstuck.scan", qos: .utility)
    private var timer: Timer?
    private var scanning = false
    private var hungSince: [Int32: Date] = [:]
    private let started = Date()

    private func isKept(_ f: Finding) -> Bool { kept.contains { $0.id == Self.key(f) } }
    var attention: [Finding] { findings.filter { $0.needsAttention && !isKept($0) } }
    var fine: [Finding] { findings.filter { !$0.needsAttention && !isKept($0) } }
    /// Only idle leftovers can be stopped together. Everything else deserves its own decision.
    var leftovers: [Finding] { attention.filter { $0.kind == .leftover && rows[$0.id] == nil } }

    func start() {
        // Anything still slowed from last time goes back to normal speed.
        if let d = UserDefaults.standard.data(forKey: "slowed"), let old = try? JSONDecoder().decode([String: [ProcID]].self, from: d) { old.values.forEach { Pace.set(slow: false, $0) } }
        slowed = [:]
        schedule(after: 0)
    }
    func finish() { slowed.values.forEach { Pace.set(slow: false, $0) }; slowed = [:] }

    func setSlow(_ on: Bool, _ key: String, _ ids: [ProcID]) {
        if on { Pace.set(slow: true, ids); slowed[key] = ids } else { Pace.set(slow: false, slowed[key] ?? ids); slowed[key] = nil }
    }

    /// Asks an app to quit the normal way, so it can offer to save.
    func quit(_ a: AppUse) {
        NSRunningApplication(processIdentifier: a.id)?.terminate()
        say("Asked \(a.name) to quit.")
        schedule(after: 2)
    }

    private func schedule(after delay: Double) {
        timer?.invalidate()
        let t = Timer(timeInterval: max(delay, 0.01), repeats: false) { [weak self] _ in Task { @MainActor in self?.scan() } }
        t.tolerance = delay * 0.2  // Lets macOS group this with other work, which saves power.
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func scan() {
        guard !scanning else { return }
        scanning = true
        let hung = hungApps(), worker = worker, wantsApps = watching
        queue.async {
            let r = worker.check(hung: hung, wantsApps: wantsApps)
            Task { @MainActor in
                if let apps = r.apps { self.apps = apps }
                self.show(r.findings, r.health)
                self.scanning = false
                // The first minute is quick so that old leftovers show up soon after opening.
                self.schedule(after: self.watching || Date().timeIntervalSince(self.started) < 60 ? 5 : 30)
            }
        }
    }

    #if DEBUG
    /// Tests only ever see, and so can only ever stop, the job they started themselves.
    var only: Int32?
    #endif

    private func show(_ all: [Finding], _ h: Health) {
        var new = all
        #if DEBUG
        if let only { new = all.filter { $0.rootPID == only } }
        #endif
        let order: [Finding.Kind] = [.notResponding, .stalledRender, .leftover, .staleNode, .paused, .simulator, .working, .waiting]
        findings = new.sorted { (order.firstIndex(of: $0.kind)!, $0.started) < (order.firstIndex(of: $1.kind)!, $1.started) }
        rows = rows.filter { id, state in state == .stopping || new.contains { $0.id == id } }
        health = h
        if tab == .storage { storage.free = Int64(h.diskFree) }  // Both places show the same number.
        if !slowed.isEmpty {
            let alive = slowed.filter { $0.value.contains { ProcessReader.identity($0.pid) == $0 } }
            if alive.count != slowed.count { slowed = alive }
        }
        if Date().timeIntervalSince(started) > 16 { ready = true }
        changed?()
    }

    /// Apps must be unresponsive for ten seconds before they are listed, since short pauses are normal.
    private func hungApps() -> [Int32: String] {
        var out: [Int32: String] = [:], now: [Int32: Date] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != getpid() {
            guard Responsiveness.isHung(app.processIdentifier) else { continue }
            let since = hungSince[app.processIdentifier] ?? Date()
            now[app.processIdentifier] = since
            if Date().timeIntervalSince(since) >= 10 { out[app.processIdentifier] = app.localizedName ?? "App" }
        }
        hungSince = now
        return out
    }

    func stop(_ f: Finding, force: Bool = false) {
        guard rows[f.id] != .stopping else { return }
        rows[f.id] = .stopping
        Task.detached {
            let result = Stopper.stop(f, force: force)
            await MainActor.run {
                switch result {
                case .stopped:
                    self.rows[f.id] = nil
                    self.findings.removeAll { $0.id == f.id }
                    self.say("Stopped \(f.title), which was using \(Words.bytes(f.memory)).")
                    self.stopped = Array(([StoppedItem(title: f.title, place: f.place, date: Date(), forced: force)] + self.stopped).prefix(12))
                case .stillRunning: self.rows[f.id] = force ? .failed("macOS could not end this. Restarting the Mac will clear it.") : .needsForce
                case .failed(let why): self.rows[f.id] = .failed(why)
                }
                self.changed?()
                self.schedule(after: 1)
            }
        }
    }

    private func say(_ text: String) {
        notice = text
        Task { try? await Task.sleep(for: .seconds(8)); if notice == text { notice = nil } }
    }

    func stopLeftovers() { leftovers.forEach { stop($0) } }
    func keep(_ f: Finding) { kept.append(KeptItem(id: Self.key(f), title: [f.title, f.place].compactMap { $0 }.joined(separator: " · "))) }
    func unkeep(_ k: KeptItem) { kept.removeAll { $0 == k } }

    func setOpensAtLogin(_ on: Bool) {
        loginError = nil
        do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() } catch { loginError = "macOS did not allow this. Try System Settings, General, Login Items." }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// Commands can contain passwords, so only a fingerprint of them is saved.
    private static func key(_ f: Finding) -> String { SHA256.hash(data: Data(f.signature.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() }
    private static func load<T: Decodable>(_ key: String) -> [T] { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([T].self, from: $0) } ?? [] }
    private func save<T: Encodable>(_ v: [T], _ key: String) { UserDefaults.standard.set(try? JSONEncoder().encode(v), forKey: key) }
}

/// Does the reading away from the main thread. Only used from the scan queue.
private final class Worker: @unchecked Sendable {
    private let detector: Detector
    private var managed: Set<Int32> = [], checked = Set<ProcID>(), ports: [ProcID: [Int]] = [:]
    private var previous: Snapshot?
    init(limits: Limits) { detector = Detector(limits: limits) }

    func check(hung: [Int32: String], wantsApps: Bool) -> (findings: [Finding], apps: [AppUse]?, health: Health) {
        let now = ProcessReader.snapshot()
        var found = detector.update(now, managed: managed, hung: hung)
        // Helper tools are only started when there is something new to ask about.
        let roots = Set(found.compactMap { $0.targets.first?.id })
        if !roots.isSubset(of: checked) {
            managed = System.managedPIDs()
            found.removeAll { $0.kind != .notResponding && managed.contains($0.rootPID) }
        }
        checked = roots
        let idle = found.filter { $0.kind == .leftover }.flatMap(\.targets), new = idle.filter { ports[$0.id] == nil }
        ports = ports.filter { k, _ in idle.contains { $0.id == k } }
        if !new.isEmpty {
            let seen = System.listeningPorts(new.map(\.pid))
            for p in new { ports[p.id] = seen[p.pid] ?? [] }
        }
        for i in found.indices { found[i].ports = found[i].targets.flatMap { ports[$0.id] ?? [] } }
        let apps = wantsApps ? AppUse.top(now, since: previous) : nil
        previous = now
        return (found, apps, Health.read())
    }
}

/// Lets the window stop work that runs elsewhere.
final class Flag: @unchecked Sendable {
    private let lock = NSLock(); private var on = false
    var isSet: Bool { lock.withLock { on } }
    func set() { lock.withLock { on = true } }
}

@MainActor
final class StorageModel: ObservableObject {
    @Published var items: [CacheItem] = []
    @Published var picked = Set<String>()
    @Published var measuring = false
    /// Worktrees and simulators take longer, so they arrive after the caches.
    @Published var checkingProjects = false
    struct Progress: Equatable { var name: String, freed: UInt64, total: UInt64, stopping = false }
    /// Set while clearing.
    @Published var progress: Progress?
    @Published var result: String?
    @Published var free: Int64 = 0
    @Published var total: Int64 = 0
    @Published var open = Set<CacheItem.Group>()
    @Published var checked: Date?
    private let cleaner: Cleaner

    init(cleaner: Cleaner = Cleaner(installed: StorageModel.find)) { self.cleaner = cleaner; readDisk() }

    /// Finds an app by bundle identifier, or by name in the usual folders.
    @Sendable nonisolated static func find(_ id: String) -> String? {
        if id.contains("."), let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return u.path }
        return ["/Applications", NSHomeDirectory() + "/Applications"].map { "\($0)/\(id).app" }.first { FileManager.default.fileExists(atPath: $0) }
            .map { (try? URL(fileURLWithPath: $0).resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath ?? $0 }  // The name as it is really written.
    }

    var clearing: Bool { progress != nil }
    private var stop = Flag()
    var busy: Bool { measuring || checkingProjects || clearing }
    var chosen: [CacheItem] { items.filter { picked.contains($0.id) && $0.available } }
    var chosenSize: UInt64 { chosen.reduce(0) { $0 + $1.size } }

    func readDisk() {
        let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        free = v?.volumeAvailableCapacityForImportantUsage ?? 0; total = Int64(v?.volumeTotalCapacity ?? 0)
    }

    /// Results stay for ten minutes, so moving between sections does not start again.
    func scanIfNeeded() { if checked.map({ Date().timeIntervalSince($0) > 600 }) ?? true { scan() } }

    func scan() {
        guard !busy else { return }
        result = nil; load()
    }

    private func load() {
        let c = cleaner
        measuring = true; checkingProjects = true; readDisk()
        Task.detached(priority: .utility) {
            let caches = c.scanCaches()
            await MainActor.run {
                self.items = caches + self.items.filter { $0.group == .worktrees || $0.group == .simulators }
                self.picked = Set(caches.filter { $0.suggested && $0.available }.map(\.id))
                self.measuring = false; self.checked = Date(); self.readDisk()
            }
            let projects = c.scanProjects()
            await MainActor.run {
                self.items = self.items.filter { $0.group != .worktrees && $0.group != .simulators } + projects
                self.picked.formIntersection(self.items.map(\.id))
                self.checkingProjects = false
            }
        }
    }

    /// Items leave the list as they go, so there is no need to measure everything again afterwards.
    func clear() {
        let list = chosen, c = cleaner, total = chosenSize, stop = Flag()
        guard !measuring, !clearing, let first = list.first else { return }
        self.stop = stop; result = nil
        progress = Progress(name: first.name, freed: 0, total: total)
        Task.detached(priority: .userInitiated) {
            var freed: UInt64 = 0, skipped: [String] = [], shown = Date()
            for i in list where !stop.isSet {
                let before = freed
                await MainActor.run { self.show(i.name, before) }
                let n = c.clear(i) { now in
                    if Date().timeIntervalSince(shown) > 0.25 { shown = Date(); Task { @MainActor in self.show(i.name, before + now) } }
                    return !stop.isSet
                }
                if let n { freed += n; await MainActor.run { self.cleared(i, n) } } else { skipped.append(i.name) }
            }
            let text = (stop.isSet ? "Stopped. " : "") + "Cleared \(Words.bytes(freed))." + (skipped.isEmpty ? "" : " Skipped \(skipped.joined(separator: ", ")), now in use or changed.")
            await MainActor.run { self.result = text; self.progress = nil; self.readDisk() }
        }
    }
    func stopClearing() { stop.set(); progress?.stopping = true }

    private func show(_ name: String, _ freed: UInt64) {
        guard progress != nil else { return }
        progress?.name = name; progress?.freed = max(freed, progress?.freed ?? 0)
    }
    private func cleared(_ i: CacheItem, _ freed: UInt64) {
        guard let at = items.firstIndex(where: { $0.id == i.id }) else { return }
        let left = i.size - min(freed, i.size)
        if left < 20 << 20 { items.remove(at: at); picked.remove(i.id) } else { items[at].size = left }
    }

    // MARK: Ticking a whole group

    /// Ticking a group only covers what is safe to rebuild. Anything else is picked one by one.
    func suggested(in g: CacheItem.Group) -> [String] { items.filter { $0.group == g && $0.suggested && $0.available }.map(\.id) }
    func set(_ on: Bool, group g: CacheItem.Group) { if on { picked.formUnion(suggested(in: g)) } else { picked.subtract(items.filter { $0.group == g }.map(\.id)) } }
}

/// Asks the window server whether an app is answering, the same signal behind the spinning cursor.
/// macOS has no public call for this, so it is looked up at run time and skipped if it is missing.
enum Responsiveness {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias IsUnresponsive = @convention(c) (Int32, UnsafeRawPointer) -> Bool
    private typealias PSNForPID = @convention(c) (Int32, UnsafeMutableRawPointer) -> Int32
    private static func find<T>(_ name: String, _ lib: String, _: T.Type) -> T? {
        guard let h = dlopen(lib, RTLD_LAZY), let s = dlsym(h, name) else { return nil }
        return unsafeBitCast(s, to: T.self)
    }
    private static let sky = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    private static let main = find("CGSMainConnectionID", sky, MainConnection.self)
    private static let hung = find("CGSEventIsAppUnresponsive", sky, IsUnresponsive.self)
    private static let psn = find("GetProcessForPID", "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", PSNForPID.self)
    static var available: Bool { main != nil && hung != nil && psn != nil }

    static func isHung(_ pid: Int32) -> Bool {
        guard let main, let hung, let psn else { return false }
        var serial: (UInt32, UInt32) = (0, 0)
        guard psn(pid, &serial) == 0 else { return false }
        return hung(main(), &serial)
    }
}
