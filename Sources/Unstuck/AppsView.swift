import SwiftUI
import UnstuckCore

/// The heaviest apps and tools, each with a button to end it. Unused ones come first.
struct AppsView: View {
    @ObservedObject var model: Model
    @AppStorage("sortByProcessor") private var byProcessor = false

    private var note: String {
        if let n = model.notice { return n }
        if !model.unused.isEmpty { return "\(model.unused.count) not being used, holding \(Words.bytes(model.unusedMemory))" }
        return model.apps.max { $0.memory < $1.memory }.map { "Most memory is in \($0.name), \(Words.bytes($0.memory))" } ?? "Measuring. This takes a few seconds."
    }

    var body: some View {
        let list = model.apps.sorted { byProcessor ? $0.cpu > $1.cpu : $0.memory > $1.memory }
        let idle = list.filter { model.unused[$0.name] != nil }, rest = list.filter { model.unused[$0.name] == nil }
        let most = list.first.map { byProcessor ? $0.cpu : Double($0.memory) } ?? 1
        Headline(title: "Heaviest apps", note: note) {
            Picker("Sort by", selection: $byProcessor) { Text("Memory").tag(false); Text("Processor").tag(true) }.labelsHidden().fixedSize().help("Sort by")
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !idle.isEmpty { group("Not being used", idle, most) }
                if !rest.isEmpty { group(idle.isEmpty ? nil : "In use", rest, most) }
                if !model.needed.isEmpty {
                    Fold(title: "Never suggested", count: model.needed.count) {
                        Rows(items: model.needed.map(Named.init)) { n in HStack { Text(n.id).lineLimit(1); Spacer(); Button("Suggest again") { model.needed.removeAll { $0 == n.id } }.controlSize(.small) }.font(.callout) }
                    }
                }
                if model.alertsOn, model.alertsBlocked {
                    HStack { Text("macOS is blocking alerts from Unstuck.").foregroundStyle(.secondary); Spacer(); Button("Allow in Settings") { model.setAlerts(true) }.controlSize(.small) }.font(.callout).padding(.horizontal, 4)
                }
            }.padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 16)
        }
    }

    private struct Named: Identifiable { let id: String }
    private func group(_ title: String?, _ list: [AppUse], _ most: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { SectionTitle(text: title) }
            Card { Rows(items: list) { AppRow(model: model, a: $0, byProcessor: byProcessor, most: most) } }
        }
    }
}

struct AppRow: View {
    @ObservedObject var model: Model
    let a: AppUse, byProcessor: Bool, most: Double
    @State private var asking = false
    private var open: Bool { model.opened.contains(a.name) }
    private func toggle() { model.opened.formSymmetricDifference([a.name]) }

    private var idle: [AppPart]? { model.unused[a.name] }
    private var slow: Bool { model.slowed[a.name] != nil }
    private var isTool: Bool { a.kind == .tool || a.kind == .claude }
    private var hasParts: Bool { isTool && a.parts.count > 1 }
    private var verb: String { a.kind == .app ? "Quit" : a.kind == .finder ? "Reopen" : "Stop" }

    private var note: String {
        var n: [String] = []
        if let idle { n.append("\(a.kind == .app ? "Not used" : "No work") for \(Words.span(idle.map(\.quiet).min() ?? 0))") }
        if a.kind == .system { n.append("Needed by macOS") }
        if a.kind == .claude { n.append(Words.count(a.parts.count, "session")) } else if hasParts { n.append("\(a.parts.count) running") }
        if n.isEmpty || a.kind == .claude { n.append(Words.count(a.procs.count, "process")) }
        if slow { n.append("slowed down") }
        return n.joined(separator: " · ")
    }
    private var question: String {
        switch a.kind {
        case .finder: "Close and reopen Finder? Its windows close and copies in progress stop."
        case .claude: "Stop \(a.parts.count == 1 ? "this session" : "all \(a.parts.count) sessions")? Work in progress is cut off."
        case .tool: "Stop \(a.parts.count > 1 ? "all \(a.parts.count) copies of \(a.name)" : a.name)? Anything that uses it stops working."
        default: a.name == "Claude" ? "Quit Claude? Sessions running in it are cut off." : "Quit \(a.name)? It can still ask you to save."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                AppIcon(path: a.bundle, symbol: a.kind == .system ? "gearshape.2" : "terminal")
                VStack(alignment: .leading, spacing: 1) {
                    Text(a.name).fontWeight(.medium).lineLimit(1)
                    Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(byProcessor ? String(format: "%.1f cores", a.cpu) : Words.bytes(a.memory)).monospacedDigit()
                    Capsule().fill(.quaternary).frame(width: 56, height: 4).overlay(alignment: .leading) { Capsule().fill(.secondary).frame(width: max(4, 56 * (byProcessor ? a.cpu : Double(a.memory)) / max(most, 0.01))) }.accessibilityHidden(true)
                }.fixedSize()
                if a.kind == .system { Color.clear.frame(width: 98, height: 1) } else { actions }
            }
            if asking { Ask(question: question, yes: verb, risky: isTool || a.name == "Claude", cancel: { asking = false }) { asking = false; model.end(a) } }
            Outcome(model: model, key: a.name, app: a.kind == .app) { model.end(a, force: true) }
            if open, hasParts {
                VStack(spacing: 0) { ForEach(a.parts) { p in Divider(); PartRow(model: model, a: a, p: p) } }.padding(.leading, 38)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 4) {
            if model.ending[a.name] == .stopping { ProgressView().controlSize(.small).accessibilityLabel("Closing") }
            else if hasParts { Button(open ? "Hide" : "Show") { toggle() }.accessibilityLabel("\(open ? "Hide" : "Show") what is running in \(a.name)") }
            else { Button(verb) { asking = true }.disabled(asking).accessibilityLabel("\(verb) \(a.name)") }
            MoreMenu(name: a.name) {
                if hasParts { Button("Stop All \(a.parts.count)…") { asking = true } }
                if a.kind == .app || a.kind == .tool { Button(slow ? "Back to Normal Speed" : "Slow Down, So Other Work Goes First") { model.setSlow(!slow, a.name, a.procs) } }
                if idle != nil { Divider(); Button("Keep, and Never Suggest It") { model.need(a.name) } }
                if a.kind == .finder { Button("Close and Reopen Finder…") { asking = true } }
            }
        }.frame(width: 98, alignment: .trailing)
    }
}

/// One copy of a tool, or one Claude Code session.
struct PartRow: View {
    @ObservedObject var model: Model
    let a: AppUse, p: AppPart
    @State private var asking = false

    private var name: String { a.kind == .claude ? p.place ?? "Session" : p.title }
    private var note: String {
        var n = ["open for \(Words.span(Date().timeIntervalSince1970 - p.id.start))"]
        if a.kind != .claude, let place = p.place { n.insert(place, at: 0) }
        if p.quiet >= 600 { n.append("quiet for \(Words.span(p.quiet))") } else if p.cpu >= 0.1 { n.append("working") }
        return n.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).lineLimit(1).truncationMode(.middle)
                    Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(Words.bytes(p.memory)).monospacedDigit().fixedSize()
                if model.ending[Model.key(p)] == .stopping { ProgressView().controlSize(.small).accessibilityLabel("Stopping") }
                else { Button("Stop") { asking = true }.controlSize(.small).disabled(asking).accessibilityLabel("Stop \(name)") }
            }
            if asking { Ask(question: a.kind == .claude ? "Stop this session? Work in progress is cut off." : "Stop \(name)?", yes: "Stop", cancel: { asking = false }) { asking = false; model.end(a, [p]) } }
            Outcome(model: model, key: Model.key(p), app: false) { model.end(a, [p], force: true) }
        }.font(.callout).padding(.vertical, 7)
    }
}

/// What to do when something did not end.
struct Outcome: View {
    @ObservedObject var model: Model
    let key: String, app: Bool, force: () -> Void
    var body: some View {
        if model.ending[key] == .needsForce {
            Ask(question: app ? "Still open, and may be asking you to save. Force quitting loses unsaved changes." : "It did not stop when asked.", yes: app ? "Force quit" : "Force stop", cancel: { model.ending[key] = nil }, go: force)
        }
        if case .failed(let why)? = model.ending[key] { Text(why).font(.callout).foregroundStyle(.red) }
    }
}
