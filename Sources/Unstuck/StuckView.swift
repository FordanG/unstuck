import SwiftUI
import UnstuckCore

struct StuckView: View {
    @ObservedObject var model: Model
    @State private var confirmAll = false

    private var title: String {
        let n = model.attention.count
        if n > 0 { return n == 1 ? "1 thing looks stuck" : "\(n) things look stuck" }
        return model.ready ? "Nothing looks stuck" : "Checking your Mac"
    }
    private var note: String {
        if let n = model.notice { return n }
        if !model.ready && model.attention.isEmpty { return "This takes about 15 seconds." }
        let held = model.attention.reduce(0) { $0 + $1.memory }
        if held > 0 { return "Using \(Words.bytes(held)) of memory" }
        return model.fine.isEmpty ? "Unstuck keeps checking while it is open." : "\(Words.count(model.fine.count, "job")) working normally"
    }

    var body: some View {
        Headline(title: title, note: note, mark: !model.attention.isEmpty) {
            if model.leftovers.count > 1 {
                if confirmAll {
                    Button("Cancel") { confirmAll = false }
                    Button("Stop \(model.leftovers.count)") { confirmAll = false; model.stopLeftovers() }.buttonStyle(.borderedProminent).tint(.red)
                } else { Button("Stop all leftovers") { confirmAll = true }.help("Stops the jobs that were left behind, and nothing else") }
            }
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !model.attention.isEmpty { Card { Rows(items: model.attention) { StuckRow(model: model, f: $0) } } }
                if model.health.memory.bad || model.health.diskLow || !model.unused.isEmpty { advice }
                if model.attention.isEmpty && model.fine.isEmpty && model.ready { explain }
                if !model.fine.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle(text: "Working normally")
                        Card { Rows(items: model.fine) { WorkingRow(model: model, f: $0) } }
                    }
                }
                if !model.slowed.isEmpty {
                    Fold(title: "Slowed down", count: model.slowed.count, open: true) {
                        Rows(items: model.slowed.keys.sorted().map(Named.init)) { k in line(k.id) { Button("Back to normal speed") { model.setSlow(false, k.id, []) }.controlSize(.small) } }
                    }
                }
                if !model.kept.isEmpty {
                    Fold(title: "Kept", count: model.kept.count) { Rows(items: model.kept) { k in line(k.title) { Button("Watch again") { model.unkeep(k) }.controlSize(.small) } } }
                }
                if !model.stopped.isEmpty {
                    Fold(title: "Recently stopped", count: model.stopped.count) {
                        Rows(items: model.stopped) { s in
                            line([s.title, s.place].compactMap { $0 }.joined(separator: " · ")) { Text(s.date, format: .dateTime.day().month().hour().minute()).foregroundStyle(.secondary).monospacedDigit() }
                        }
                    }
                }
            }.padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 16)
        }
    }

    private struct Named: Identifiable { let id: String }
    private func line<T: View>(_ text: String, @ViewBuilder _ end: () -> T) -> some View {
        HStack { Text(text).lineLimit(1).truncationMode(.middle); Spacer(); end() }.font(.callout)
    }

    /// What to do when the Mac is short of something.
    private var advice: some View {
        Card {
            let idle = model.unused.count, held = "\(Words.count(idle, "app")) \(idle == 1 ? "isn't" : "aren't") being used"
            if model.health.memory.bad {
                tip(model.health.memoryPressure >= 4 ? "Memory is almost full" : "Memory is tight", idle > 0 ? "\(held), holding \(Words.bytes(model.unusedMemory))." : model.apps.max { $0.memory < $1.memory }.map { "Most is in \($0.name), \(Words.bytes($0.memory))." } ?? "Closing an app you are not using helps most.", "Show apps") { model.tab = .apps }
            } else if idle > 0 {
                tip(held, "Closing \(idle == 1 ? "it" : "them") frees \(Words.bytes(model.unusedMemory)) of memory.", "Show apps", symbol: "moon.zzz") { model.tab = .apps }
            }
            if (model.health.memory.bad || idle > 0) && model.health.diskLow { Divider().padding(.leading, 12) }
            if model.health.diskLow { tip("Disk is almost full", "\(model.health.diskFree / 1_000_000_000) GB free. Old caches are safe to clear.", "Free up space") { model.tab = .storage } }
        }
    }
    private func tip(_ title: String, _ text: String, _ button: String, symbol: String? = nil, _ go: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol ?? "exclamationmark.triangle.fill").foregroundStyle(symbol == nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) { Text(title).fontWeight(.medium); Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: 8)
            Button(button, action: go)
        }.padding(.horizontal, 12).padding(.vertical, 10)
    }

    private var explain: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "What Unstuck looks for")
            Card {
                Rows(items: ["Jobs left behind when an app closes", "Renders that stop making progress", "Apps that stop responding", "Simulators left on"].map(Named.init)) { n in HStack { Text(n.id); Spacer() }.font(.callout).foregroundStyle(.secondary) }
            }
        }
    }
}

/// Something stuck, with the button that fixes it.
struct StuckRow: View {
    @ObservedObject var model: Model
    let f: Finding
    @State private var details = false
    @State private var confirm = false

    private var state: Model.RowState? { model.rows[f.id] }
    /// Idle leftovers and simulators stop straight away. Anything that could lose work asks first.
    private var asksFirst: Bool { f.kind != .leftover && f.kind != .simulator }
    private var verb: String { f.kind == .notResponding ? "Close" : f.kind == .simulator ? "Shut down" : "Stop" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol).foregroundStyle(.orange).frame(width: 20).padding(.top, 1).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    NameLine(f: f)
                    Text(f.reason).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Text(meta).font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if state == .stopping { ProgressView().controlSize(.small).accessibilityLabel("Stopping") }
                else if !confirm && state != .needsForce {
                    Button(verb) { if asksFirst { confirm = true } else { model.stop(f) } }.accessibilityLabel("\(verb) \(f.title)")
                    MoreMenu(name: f.title) {
                        Button(details ? "Hide Details" : "Show Details") { details.toggle() }
                        if let d = f.folder { Button("Show Folder in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: d)) } }
                        Divider()
                        Button("Keep, and Stop Listing It") { model.keep(f) }
                    }
                }
            }
            Group {
                if confirm && state == nil { Ask(question: f.kind == .notResponding ? "Unsaved work in \(f.title) will be lost." : "Stop \(f.title)?", yes: verb, cancel: { confirm = false }) { confirm = false; model.stop(f) } }
                if state == .needsForce { Ask(question: "It did not stop when asked.", yes: "Force stop", cancel: { model.rows[f.id] = nil }) { model.stop(f, force: true) } }
                if case .failed(let why)? = state { Text(why).font(.callout).foregroundStyle(.red) }
                if details { Details(f: f) }
            }.padding(.leading, 30)
        }
    }

    private var meta: String {
        var m = ["Running \(Words.span(Date().timeIntervalSince(f.started)))", Words.bytes(f.memory)]
        if f.targets.count > 1 { m.append(Words.count(f.targets.count, "process")) }
        if !f.ports.isEmpty { m.append("port \(f.ports.map(String.init).joined(separator: ", "))") }
        return m.joined(separator: " · ")
    }

    private var symbol: String {
        switch f.kind {
        case .notResponding: "exclamationmark.octagon"
        case .stalledRender: "film"
        case .staleNode: "server.rack"
        case .paused: "pause.circle"
        case .simulator: "iphone"
        default: "shippingbox"
        }
    }
}

/// A healthy job. One quiet line, with its actions in the menu so that it is not stopped by accident.
struct WorkingRow: View {
    @ObservedObject var model: Model
    let f: Finding
    @State private var details = false
    @State private var confirm = false
    private var key: String { [f.title, f.place].compactMap { $0 }.joined(separator: " · ") }

    var body: some View {
        let slow = model.slowed[key] != nil, state = model.rows[f.id]
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    NameLine(f: f)
                    Text([f.reason, Date().timeIntervalSince(f.started) < 60 ? "just started" : "\(Words.span(Date().timeIntervalSince(f.started))) so far", slow ? "slowed down" : ""].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(Words.bytes(f.memory))
                    if f.cpu >= 0.1 { Text(String(format: "%.1f cores", f.cpu)).font(.caption).foregroundStyle(.secondary) }
                }.monospacedDigit()
                if state == .stopping { ProgressView().controlSize(.small).frame(width: 24).accessibilityLabel("Stopping") }
                else {
                    MoreMenu(name: f.title) {
                        if f.kind == .working { Button(slow ? "Back to Normal Speed" : "Slow Down, So Other Work Goes First") { model.setSlow(!slow, key, f.targets.map(\.id)) } }
                        Button(details ? "Hide Details" : "Show Details") { details.toggle() }
                        if let d = f.folder { Button("Show Folder in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: d)) } }
                        Divider()
                        Button("Stop…") { confirm = true }
                    }
                }
            }
            if confirm && state == nil { Ask(question: "This job is working. Stop it anyway?", yes: "Stop", cancel: { confirm = false }) { confirm = false; model.stop(f) } }
            if state == .needsForce { Ask(question: "It did not stop when asked.", yes: "Force stop", cancel: { model.rows[f.id] = nil }) { model.stop(f, force: true) } }
            if case .failed(let why)? = state { Text(why).font(.callout).foregroundStyle(.red) }
            if details { Details(f: f) }
        }
    }
}

struct NameLine: View {
    let f: Finding
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(f.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            if let p = f.place { Text(p).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
        }
    }
}

struct Details: View {
    let f: Finding
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Process ID \(String(f.rootPID))" + (f.targets.count > 1 ? " and \(f.targets.count - 1) below it" : ""))
            if let d = f.folder { Text(d) }
            Text(f.command).monospaced().lineLimit(6)
        }.font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
    }
}

struct MoreMenu<Content: View>: View {
    let name: String
    @ViewBuilder var content: Content
    var body: some View {
        Menu { content } label: { Image(systemName: "ellipsis").frame(width: 24, height: 22).contentShape(Rectangle()) }
            .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).frame(width: 26).help("More").accessibilityLabel("More for \(name)")
    }
}
