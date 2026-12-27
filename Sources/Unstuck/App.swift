import AppKit
import SwiftUI
import UnstuckCore

@main
enum Main {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--scan") { scanOnce(); return }
        if CommandLine.arguments.contains("--storage") { listStorage(); return }
        let app = NSApplication.shared, delegate = AppDelegate()
        #if DEBUG
        if CommandLine.arguments.contains("--click-test") { ClickTest.run(); ClickTest.clear(); return }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count { Preview.render(to: CommandLine.arguments[i + 1]); return }
        if let i = CommandLine.arguments.firstIndex(of: "--hung"), i + 1 < CommandLine.arguments.count { print(Responsiveness.isHung(Int32(CommandLine.arguments[i + 1])!)); return }
        #endif
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    /// Prints the caches the app would offer, without deleting anything.
    static func listStorage() {
        for i in Cleaner(installed: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }).scan() {
            print("\(i.usedBy != nil ? "in use" : i.blocked != nil ? "blocked" : i.suggested ? "ticked" : "-")\t\(Words.bytes(i.size))\t\(i.group.rawValue)\t\(i.name)\t\(i.usedBy.map { "(\($0))" } ?? i.blocked ?? (i.group == .worktrees ? i.note : ""))")
        }
    }

    /// Prints what the app would list, without stopping anything.
    static func scanOnce() {
        let d = Detector(), managed = System.managedPIDs()
        var found: [Finding] = []
        for i in 0..<4 { if i > 0 { sleep(5) }; found = d.update(ProcessReader.snapshot(), managed: managed) }
        for f in found { print("\(f.kind.rawValue)\t\(f.rootPID)\t\(f.title)\t\(f.place ?? "-")\t\(f.targets.count) processes\t\(Words.bytes(f.memory))\t\(f.reason)") }
        print("\(found.filter(\.needsAttention).count) need attention, frozen-app check \(Responsiveness.available ? "available" : "not available")")
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    private let model = Model()
    private var item: NSStatusItem!
    private let popover = NSPopover()
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ note: Notification) {
        buildMenu()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self; item.button?.action = #selector(togglePopover)
        item.button?.imagePosition = .imageLeading
        popover.behavior = .transient; popover.delegate = self
        model.changed = { [weak self] in self?.updateItem() }
        updateItem()
        model.start()
        // Opened by hand: show the window. Opened at login: stay quietly in the menu bar.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !atLogin, !CommandLine.arguments.contains("--background") { showWindow() }
    }

    private func updateItem() {
        let n = model.attention.count
        item.button?.image = Mark.menuBar
        item.button?.title = n > 0 ? " \(n)" : ""
        item.button?.setAccessibilityLabel(n > 0 ? "Unstuck, \(n) need attention" : "Unstuck, nothing stuck")
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil); return }
        guard let b = item.button else { return }
        // Views only exist while they are on screen, which keeps memory low the rest of the time.
        popover.contentViewController = NSHostingController(rootView: ContentView(model: model, openWindow: { [weak self] in self?.showWindow() }).frame(width: 420, height: 560))
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        model.watching = true
    }
    func popoverDidClose(_ n: Notification) { popover.contentViewController = nil; model.watching = window?.isVisible ?? false }

    func showWindow() {
        popover.performClose(nil)
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = "Unstuck"; w.isReleasedWhenClosed = false; w.delegate = self
            w.contentViewController = NSHostingController(rootView: ContentView(model: model).frame(minWidth: 420, idealWidth: 520, maxWidth: .infinity, minHeight: 400, idealHeight: 640, maxHeight: .infinity))
            w.setContentSize(NSSize(width: 520, height: 640)); w.center(); w.setFrameAutosaveName("main")
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        model.watching = true
    }
    func applicationWillTerminate(_ n: Notification) { model.finish() }
    func windowWillClose(_ n: Notification) { model.watching = false; window?.delegate = nil; window = nil; NSApp.setActivationPolicy(.accessory) }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { showWindow(); return false }

    private func buildMenu() {
        let main = NSMenu(), app = NSMenuItem(), win = NSMenuItem(), edit = NSMenuItem()
        app.submenu = NSMenu()
        app.submenu?.addItem(withTitle: "Hide Unstuck", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.submenu?.addItem(withTitle: "Quit Unstuck", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        edit.submenu = NSMenu(title: "Edit")
        edit.submenu?.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        win.submenu = NSMenu(title: "Window")
        win.submenu?.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        win.submenu?.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        [app, edit, win].forEach(main.addItem)
        NSApp.mainMenu = main
    }
}

/// Three bars with the middle one out of line.
enum Mark {
    static let menuBar: NSImage = {
        let i = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setFill()
            for (x, y) in [(2.0, 3.0), (6.0, 7.75), (2.0, 12.5)] { NSBezierPath(roundedRect: NSRect(x: x, y: y, width: 10, height: 2.75), xRadius: 1.375, yRadius: 1.375).fill() }
            return true
        }
        i.isTemplate = true
        return i
    }()
}
