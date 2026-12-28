import AppKit
import IOKit.pwr_mgt
import UnstuckCore
import UserNotifications

/// Tells you once when apps are open but unused. Nothing is closed without a click.
@MainActor
final class Alerts: NSObject, UNUserNotificationCenterDelegate {
    /// Only exists inside the built app, since macOS ties notifications to it.
    private let center: UNUserNotificationCenter? = Bundle.main.bundlePath.hasSuffix(".app") ? .current() : nil
    var quit: ((String) -> Void)?, keep: ((String) -> Void)?, show: (() -> Void)?

    func start() {
        guard let center else { return }
        center.delegate = self
        let quit = UNNotificationAction(identifier: "quit", title: "Quit"), keep = UNNotificationAction(identifier: "keep", title: "Don't Suggest Again")
        center.setNotificationCategories([UNNotificationCategory(identifier: "app", actions: [quit, keep], intentIdentifiers: [])])
    }

    /// Asks macOS for permission. Calls back with false when it was turned down.
    func ask(_ done: @escaping @MainActor (Bool) -> Void) {
        guard let center else { return done(true) }
        center.requestAuthorization(options: [.alert]) { ok, _ in Task { @MainActor in done(ok) } }
    }

    func send(_ apps: [(name: String, memory: UInt64, quiet: Double, canQuit: Bool)]) {
        guard let center, let first = apps.first else { return }
        let c = UNMutableNotificationContent()
        (c.title, c.body) = Self.words(apps.map { ($0.name, $0.memory, $0.quiet) })
        if apps.count == 1, first.canQuit { c.categoryIdentifier = "app"; c.userInfo = ["app": first.name] }
        center.add(UNNotificationRequest(identifier: "unused", content: c, trigger: nil))
    }

    static func words(_ apps: [(name: String, memory: UInt64, quiet: Double)]) -> (String, String) {
        let total = Words.bytes(apps.reduce(0) { $0 + $1.memory })
        if apps.count == 1 { return ("\(apps[0].name) isn't being used", "It has been open and unused for \(Words.span(apps[0].quiet)), and holds \(total) of memory.") }
        let names = apps.prefix(3).map(\.name) + (apps.count > 3 ? ["\(apps.count - 3) more"] : [])
        return ("\(apps.count) apps aren't being used", "\(names.dropLast().joined(separator: ", ")) and \(names.last!) hold \(total) of memory.")
    }

    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        let name = r.notification.request.content.userInfo["app"] as? String, action = r.actionIdentifier
        await MainActor.run {
            switch (action, name) {
            case ("quit", let n?): quit?(n)
            case ("keep", let n?): keep?(n)
            case (UNNotificationDefaultActionIdentifier, _): show?()
            default: break
            }
        }
    }
}

/// Processes that ask macOS to stay awake, for example while playing music, on a call or exporting.
enum Awake {
    static func pids() -> Set<Int32> {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess, let all = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        var out = Set<Int32>()
        for (pid, list) in all {
            for a in list where (a["AssertType"] as? String)?.contains("Sleep") == true {
                out.insert((a["AssertionOnBehalfOfPID"] as? NSNumber)?.int32Value ?? pid.int32Value)
            }
        }
        return out
    }
    /// Nobody has touched the keyboard, mouse or trackpad for five minutes.
    static var nobodyHere: Bool {
        #if DEBUG
        if CommandLine.arguments.contains("--app-test") { return false }
        #endif
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) > 300
    }
}
