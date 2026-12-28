#if DEBUG
import AppKit
import SwiftUI
import UnstuckCore

/// Development only: draws the interface with sample data. `Unstuck --snapshot <folder>`
@MainActor
enum Preview {
    static func sample(_ kind: Finding.Kind, _ title: String, _ place: String?, _ reason: String, n: Int = 1, hours: Double, mb: UInt64, cpu: Double = 0, ports: [Int] = []) -> Finding {
        let start = Date().addingTimeInterval(-hours * 3600)
        let t = (0..<n).map { Proc(id: ProcID(pid: Int32(3507 + $0), start: start.timeIntervalSince1970), ppid: 1, uid: 501, path: "/x/\(title)") }
        return Finding(id: title, kind: kind, title: title, place: place, folder: "/Users/me/Projects/site", reason: reason, command: "node --import tsx src/server.ts", targets: t, started: start, memory: mb << 20, cpu: cpu, ports: ports, signature: title)
    }
    static func shoot(_ model: Model, _ name: String, dark: Bool, _ size: NSSize, to folder: String, settle: Double = 0.6) {
        let v = NSHostingView(rootView: ContentView(model: model, openWindow: size.width < 500 ? {} : nil).frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); w.contentView = v
        v.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(settle))
        let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + "/\(name).png"))
    }
    /// The same screens with this Mac's own data. Reads only.
    static func live(to folder: String) {
        let m = Model(); m.watching = true; m.storage.scan()
        let end = Date().addingTimeInterval(40)
        while Date() < end, m.storage.busy || !m.ready { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        m.storage.open = [.apps]
        for t in Model.Tab.allCases { m.tab = t; RunLoop.main.run(until: Date().addingTimeInterval(0.3)); shoot(m, "live-\(t.rawValue.lowercased())", dark: false, NSSize(width: 520, height: 900), to: folder) }
    }
    static func sampleApps() -> [AppUse] {
        func part(_ n: Int, _ title: String, _ place: String?, _ gb: Double, _ cpu: Double, _ count: Int, hours: Double, quiet: Double = 0) -> AppPart {
            let start = Date().timeIntervalSince1970 - hours * 3600
            return AppPart(id: ProcID(pid: Int32(9000 + n), start: start), title: title, place: place, memory: UInt64(gb * 1_073_741_824), cpu: cpu, procs: (0..<count).map { ProcID(pid: Int32(9000 + n + $0), start: start) }, quiet: quiet)
        }
        func app(_ n: Int, _ name: String, _ gb: Double, _ cpu: Double, _ count: Int, quiet: Double = 0) -> AppUse { AppUse(name: name, kind: .app, bundle: name == "Preview" ? "/System/Applications/Preview.app" : "/Applications/\(name).app", regular: true, parts: [part(n, name, nil, gb, cpu, count, hours: 30, quiet: quiet)]) }
        return [app(100, "Google Chrome", 6.1, 0.8, 42),
                AppUse(name: "Claude Code", kind: .claude, parts: [part(200, "claude", "shop-site", 1.9, 0.6, 12, hours: 3), part(220, "claude", "my-film", 0.8, 0, 7, hours: 75, quiet: 19 * 3600)]),
                AppUse(name: "macOS services", kind: .system, parts: [part(300, "macOS services", nil, 2.2, 0.1, 160, hours: 90)]),
                app(400, "Slack", 1.2, 0.1, 9), app(500, "Preview", 0.9, 0, 3, quiet: 5 * 3600),
                AppUse(name: "Finder", kind: .finder, bundle: "/System/Library/CoreServices/Finder.app", regular: true, parts: [part(600, "Finder", nil, 0.7, 0, 1, hours: 90)]),
                AppUse(name: "mysqld", kind: .tool, parts: [part(700, "mysqld", nil, 0.44, 0, 1, hours: 90, quiet: 60 * 3600)])]
    }
    static func render(to folder: String) {
        let idle = "What started it has closed, and it is doing almost nothing."
        let full = Model(sample: [
            sample(.notResponding, "Preview", nil, "Not responding. Closing it loses any unsaved work.", hours: 5, mb: 340),
            sample(.stalledRender, "Blender · pen.py", "my-film", "No progress for 6 minutes. Stopping it leaves its queue running.", hours: 0.2, mb: 980),
            sample(.leftover, "server.ts", "shop-site (temporary copy)", idle, n: 2, hours: 85, mb: 77, ports: [3000]),
            sample(.leftover, "Python worker", "my-film", idle, n: 1, hours: 26, mb: 412),
            sample(.simulator, "iPhone 18 Pro Max simulator", nil, "Switched on, but none of your apps are open in it.", n: 170, hours: 70, mb: 2300),
            sample(.working, "runner.sh", "my-film", "2 renders running", n: 9, hours: 1, mb: 2100, cpu: 3.4),
        ])
        full.rows["Blender · pen.py"] = .needsForce
        let quiet = Model(sample: [sample(.working, "runner.sh", "my-film", "2 renders running", n: 9, hours: 1, mb: 2100, cpu: 3.4)])
        let apps = Model(sample: []); apps.tab = .apps
        apps.apps = sampleApps()
        apps.unused = ["Preview": apps.apps.first { $0.name == "Preview" }!.parts, "mysqld": apps.apps.first { $0.name == "mysqld" }!.parts]
        let stuckApp = Model(sample: []); stuckApp.tab = .apps; stuckApp.apps = apps.apps; stuckApp.ending["Slack"] = .needsForce; stuckApp.opened = ["Claude Code"]
        apps.slowed["Slack"] = []; apps.health.memoryPressure = 1; apps.health.diskFree = 48_000_000_000; apps.health.load = 3
        let calm = Model(sample: []); calm.apps = apps.apps; calm.unused = apps.unused; calm.health.memoryPressure = 1; calm.health.diskFree = 90_000_000_000
        let store = Model(sample: []); store.tab = .storage; store.storage = .sample()
        let going = Model(sample: []); going.tab = .storage; going.storage = .sample(); going.storage.open = [.developer]
        going.storage.progress = .init(name: "Xcode build data", freed: 4_400_000_000, total: going.storage.chosenSize)
        let many = Model(sample: (0..<10).map { sample(.leftover, "Python worker \($0)", "my-film", idle, hours: 20, mb: 49) })
        for (name, model, dark, size) in [("many-light", many, false, NSSize(width: 420, height: 540)), ("clearing-light", going, false, NSSize(width: 420, height: 560)), ("clearing-dark", going, true, NSSize(width: 520, height: 700)), ("apps-light", apps, false, NSSize(width: 420, height: 580)), ("apps-dark", apps, true, NSSize(width: 420, height: 580)), ("parts-light", stuckApp, false, NSSize(width: 420, height: 720)), ("idle-light", calm, false, NSSize(width: 420, height: 540)), ("storage-light", store, false, NSSize(width: 520, height: 960)), ("storage-dark", store, true, NSSize(width: 420, height: 560)), ("full-light", full, false, NSSize(width: 520, height: 900)), ("full-dark", full, true, NSSize(width: 420, height: 900)), ("quiet-light", quiet, false, NSSize(width: 420, height: 540))] {
            shoot(model, name, dark: dark, size, to: folder)
        }
    }
}
/// Development only: starts a harmless leftover, finds it, and clicks its Stop button in a real window.
@MainActor
enum ClickTest {
    static func run() {
        let pid = Int32(Shell.run("/bin/sh", ["-c", "(exec /usr/bin/perl -e 'sleep 120') >/dev/null 2>&1 & echo $!"]).out.trimmingCharacters(in: .whitespacesAndNewlines))!
        var l = Limits(); l.leftoverIdle = 6
        let m = Model(limits: l); m.only = pid; NSApplication.shared.setActivationPolicy(.accessory)
        let w = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 540), styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = NSHostingView(rootView: ContentView(model: m).frame(width: 420, height: 540)); w.orderFront(nil)
        func spin(_ s: Double, until ok: () -> Bool) { let e = Date().addingTimeInterval(s); while Date() < e, !ok() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) } }
        m.start(); spin(25) { m.attention.first?.rootPID == pid }
        print("listed: \(m.attention.map(\.rootPID) == [pid])"); spin(1) { false }
        guard m.attention.map(\.rootPID) == [pid] else { kill(pid, SIGKILL); return print("not clicked, since the test job is not listed") }
        click(339, 124, in: w)
        spin(8) { m.stopped.first != nil && ProcessReader.identity(pid) == nil }
        print("stopped by click: \(ProcessReader.identity(pid) == nil), in Recently stopped: \(m.stopped.first?.title ?? "none")")
        kill(pid, SIGKILL); m.stopped = []
    }

    /// Sends a real click to a point measured from the top left.
    static func click(_ x: Double, _ y: Double, in w: NSWindow) {
        let at = NSPoint(x: x, y: w.contentView!.bounds.height - y)
        func event(_ t: NSEvent.EventType) -> NSEvent { NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
        NSApp.postEvent(event(.leftMouseUp), atStart: false); w.sendEvent(event(.leftMouseDown))
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: Date().addingTimeInterval(0.2), inMode: .default, dequeue: true) { w.sendEvent(up) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    }

    /// Builds a small app that refuses its first request to quit, then quits it, and force quits it, through the buttons.
    static func apps() {
        let fm = FileManager.default, dir = fm.temporaryDirectory.path + "/unstuck-app-\(getpid())", app = dir + "/Unstuck Test.app", bin = app + "/Contents/MacOS"
        try! fm.createDirectory(atPath: bin, withIntermediateDirectories: true); defer { try? fm.removeItem(atPath: dir) }
        let code = "import AppKit\nclass D: NSObject, NSApplicationDelegate { func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply { CommandLine.arguments.contains(\"stay\") ? .terminateCancel : .terminateNow } }\nlet big = [UInt8](repeating: 1, count: 150 << 20)\nlet d = D(), a = NSApplication.shared; a.delegate = d; a.setActivationPolicy(.regular); withExtendedLifetime(big) { a.run() }"
        try! code.write(toFile: dir + "/main.swift", atomically: true, encoding: .utf8)
        try! (["CFBundleIdentifier": "io.github.fordang.unstuck.test", "CFBundleExecutable": "t", "CFBundleName": "Unstuck Test", "CFBundlePackageType": "APPL"] as NSDictionary).write(to: URL(fileURLWithPath: app + "/Contents/Info.plist"))
        guard Shell.run("/usr/bin/swiftc", ["-o", bin + "/t", dir + "/main.swift"], timeout: 90).status == 0 else { return print("test app did not build") }
        func spin(_ s: Double, until ok: () -> Bool) { let e = Date().addingTimeInterval(s); while Date() < e, !ok() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) } }
        for stay in [false, true] {
            let c = NSWorkspace.OpenConfiguration(); c.activates = false; c.arguments = stay ? ["stay"] : []; c.createsNewApplicationInstance = true
            var pid: Int32 = 0
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app), configuration: c) { a, _ in let p = a?.processIdentifier ?? -1; DispatchQueue.main.async { pid = p } }
            spin(15) { pid != 0 }
            guard pid > 0 else { return print("test app did not open") }
            defer { kill(pid, SIGKILL) }
            let w0 = IdleWatch(); w0.after = 3; w0.minimum = 50 << 20
            let m = Model(watch: w0); m.only = pid; m.alertsOn = false; m.tab = .apps; m.watching = true
            let w = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 540), styleMask: [.titled], backing: .buffered, defer: false)
            w.contentView = NSHostingView(rootView: ContentView(model: m).frame(width: 420, height: 540)); w.orderFront(nil)
            spin(25) { !m.unused.isEmpty }
            guard m.apps.count == 1, m.apps[0].parts.map(\.id.pid) == [pid] else { return print("not clicked, since the test app is not the only one listed: \(m.apps.map(\.name))") }
            print("\(m.apps[0].name): \(m.apps[0].kind), listed as unused: \(m.unused[m.apps[0].name] != nil)"); spin(0.6) { false }
            click(340, 151, in: w); spin(0.4) { false }; print("still running before confirming: \(ProcessReader.identity(pid) != nil)")
            click(370, 188, in: w); spin(12) { ProcessReader.identity(pid) == nil || m.ending.values.contains(.needsForce) }
            print(stay ? "refused to quit, offers force: \(m.ending.values.contains(.needsForce))" : "quit by click: \(ProcessReader.identity(pid) == nil)")
            if stay { spin(0.5) { false }; click(355, 195, in: w); spin(10) { ProcessReader.identity(pid) == nil }; print("force quit by click: \(ProcessReader.identity(pid) == nil)") }
            if let i = CommandLine.arguments.firstIndex(of: "--app-test"), i + 1 < CommandLine.arguments.count { Preview.shoot(m, "app-test-\(stay)", dark: false, NSSize(width: 420, height: 540), to: CommandLine.arguments[i + 1]) }
            spin(1) { false }; m.stopped = []; w.close()
            if !stay { reopen(app, m, spin); tool(m, spin) }
        }
    }

    /// The way Finder is reopened, tried on the test app instead.
    private static func reopen(_ app: String, _ m: Model, _ spin: (Double, () -> Bool) -> Void) {
        func open() -> NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.fordang.unstuck.test").first { !$0.isTerminated } }
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app), configuration: .init()); spin(10) { open() != nil }
        guard let first = open()?.processIdentifier, let id = ProcessReader.identity(first) else { return print("test app did not open again") }
        m.end(AppUse(name: "Unstuck Test", kind: .finder, bundle: app, parts: [AppPart(id: id, title: "Unstuck Test", memory: 1, cpu: 0, procs: [id])]))
        spin(12) { open().map { $0.processIdentifier != first } ?? false }
        let second = open()?.processIdentifier ?? -1
        print("closed and reopened: \(second > 0 && second != first && ProcessReader.identity(first) == nil), \(m.notice ?? "no notice")")
        if second > 0 { kill(second, SIGKILL) }
    }
    /// A tool that ends when asked, and one that is started again by something else.
    private static func tool(_ m: Model, _ spin: (Double, () -> Bool) -> Void) {
        func start() -> ProcID { let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/perl"); p.arguments = ["-e", "sleep 40"]; try! p.run(); usleep(300_000); return ProcessReader.identity(p.processIdentifier)! }
        let id = start(), path = ProcessReader.snapshot().procs[id.pid]!.path
        m.end(AppUse(name: "test tool", kind: .tool, parts: [AppPart(id: id, title: "test tool", path: path, memory: 1, cpu: 0, procs: [id])]))
        spin(8) { m.stopped.first?.title == "test tool" }; print("tool stopped: \(ProcessReader.identity(id.pid) == nil)")
        let again = start(); spin(9) { m.notice?.contains("again") ?? false }; print(m.notice ?? "no notice"); kill(again.pid, SIGKILL)
    }

    /// Clears a cache in a throwaway home folder by clicking Clear, then Delete.
    static func clear() {
        let fm = FileManager.default, home = fm.temporaryDirectory.path + "/unstuck-clear-\(getpid())"
        for (d, f) in [("/Library/Caches/pip", "a"), ("/Library/Caches/Unknown", "b"), ("/Documents", "c")] {
            try! fm.createDirectory(atPath: home + d, withIntermediateDirectories: true); try! Data(count: 100_000).write(to: URL(fileURLWithPath: home + d + "/" + f))
        }
        let m = StorageModel(cleaner: Cleaner(home: home, minimum: 1))
        let all = Model(); all.storage = m; all.tab = .storage
        let w = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 540), styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = NSHostingView(rootView: ContentView(model: all).frame(width: 420, height: 540)); w.orderFront(nil)
        func wait() { let e = Date().addingTimeInterval(20); while m.busy, Date() < e { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) } }
        m.scanIfNeeded(); wait(); RunLoop.main.run(until: Date().addingTimeInterval(0.6)); let picked = m.chosen.map(\.name)
        click(365, 71, in: w); print("nothing deleted before confirming: \(fm.fileExists(atPath: home + "/Library/Caches/pip/a"))")
        click(375, 134, in: w); wait()
        print("picked: \(picked), pip gone: \(!fm.fileExists(atPath: home + "/Library/Caches/pip/a")), others kept: \(fm.fileExists(atPath: home + "/Library/Caches/Unknown/b") && fm.fileExists(atPath: home + "/Documents/c")), \(m.result ?? "no result")")
        try? fm.removeItem(atPath: home)
    }
}
extension StorageModel {
    static func sample() -> StorageModel {
        let m = StorageModel(cleaner: Cleaner(home: "/nonexistent"))
        func i(_ n: String, _ g: CacheItem.Group, _ gb: Double, _ note: String, _ on: Bool, _ by: String? = nil) -> CacheItem { CacheItem(path: "/x/" + n, name: n, group: g, note: note, suggested: on, size: UInt64(gb * 1_073_741_824), usedBy: by) }
        let r = "Rebuilt when you use the app.", d = "Downloaded again when needed."
        m.items = [i("Slack", .apps, 0.9, r, true, "Slack"), i("Google Chrome", .apps, 1.4, r, true), i("Acme Notes", .apps, 0.3, "Not recognised. Clear it only if you know it.", false),
                   i("Xcode build data", .developer, 6.2, "The next build of each project takes longer.", true), i("npm downloads", .developer, 1.5, d, true),
                   i("Logs older than two weeks", .logs, 0.2, "Only useful for looking into old problems.", true), i("checkout-redesign", .worktrees, 1.3, "From shop-site, last used 45 days ago. Everything in it is pushed.", false),
                   i("iPhone 18 Pro, iOS 27.2", .simulators, 6.5, "Test apps and their data in it go too, last used 12 days ago.", false)]
        var held = i("price-test", .worktrees, 0.4, "", false); held.blocked = "From shop-site, last used 63 days ago. Has 5 uncommitted changes."; m.items.append(held)
        m.picked = Set(m.items.filter { $0.suggested && $0.usedBy == nil }.map(\.id)); m.open = [.apps, .worktrees]; m.checked = Date(); m.free = 35_000_000_000; m.total = 494_000_000_000
        return m
    }
}
extension Model { convenience init(sample: [Finding]) { self.init(); findings = sample; ready = true } }
#endif
