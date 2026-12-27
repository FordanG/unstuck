import SwiftUI
import UnstuckCore

struct ContentView: View {
    @ObservedObject var model: Model
    var openWindow: (() -> Void)?
    @State private var confirmAll = false
    @State private var showFine = true
    @State private var showSlowed = true
    @State private var showKept = false
    @State private var showStopped = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $model.tab) { ForEach(Model.Tab.allCases, id: \.self) { Text($0.rawValue) } }
                .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 16).padding(.top, 14)
            switch model.tab {
            case .stuck: stuck
            case .apps: AppsView(model: model)
            case .storage: StorageView(model: model.storage)
            }
            Divider()
            footer
        }
    }

    @ViewBuilder private var stuck: some View {
        header
        HealthStrip(health: model.health)
        Divider()
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if model.attention.isEmpty { empty } else {
                    VStack(spacing: 8) { ForEach(model.attention) { Row(model: model, f: $0) } }
                }
                if !model.fine.isEmpty {
                    Fold(title: "Leave these running", count: model.fine.count, open: $showFine) { ForEach(model.fine) { Row(model: model, f: $0) } }
                }
                if !model.slowed.isEmpty {
                    Fold(title: "Slowed down", count: model.slowed.count, open: $showSlowed) {
                        ForEach(model.slowed.keys.sorted(), id: \.self) { k in
                            HStack { Text(k).lineLimit(1); Spacer(); Button("Back to normal speed") { model.setSlow(false, k, []) }.controlSize(.small) }.padding(.horizontal, 12)
                        }
                    }
                }
                if !model.kept.isEmpty {
                    Fold(title: "Kept", count: model.kept.count, open: $showKept) {
                        ForEach(model.kept) { k in
                            HStack { Text(k.title).lineLimit(1); Spacer(); Button("Watch again") { model.unkeep(k) }.controlSize(.small) }.padding(.horizontal, 12)
                        }
                    }
                }
                if !model.stopped.isEmpty {
                    Fold(title: "Recently stopped", count: model.stopped.count, open: $showStopped) {
                        ForEach(model.stopped) { s in
                            HStack {
                                Text([s.title, s.place].compactMap { $0 }.joined(separator: " · ")).lineLimit(1)
                                Spacer()
                                Text(s.date, format: .dateTime.day().month().hour().minute()).foregroundStyle(.secondary).monospacedDigit()
                            }.font(.callout).padding(.horizontal, 12)
                        }
                    }
                }
            }.padding(14)
        }
    }

    private var headline: String {
        let n = model.attention.count
        if n > 0 { return n == 1 ? "1 thing looks stuck" : "\(n) things look stuck" }
        return model.ready ? "Nothing looks stuck" : "Checking your Mac"
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(headline).font(.title2.weight(.semibold)).contentTransition(.numericText())
            Spacer()
            if model.leftovers.count > 1 {
                if confirmAll {
                    Button("Cancel") { confirmAll = false }
                    Button("Stop \(model.leftovers.count)") { confirmAll = false; model.stopLeftovers() }.buttonStyle(.borderedProminent).tint(.red)
                } else { Button("Stop all leftovers") { confirmAll = true } }
            }
        }.padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 10)
    }

    private var empty: some View {
        Text(model.ready ? "Leftover jobs, stalled renders, frozen apps and idle simulators will show up here." : "This takes about 15 seconds.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 2)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle("Open at login", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) })).toggleStyle(.checkbox)
                Spacer()
                if let openWindow { Button("Open window", action: openWindow) }
                Button("Quit") { NSApp.terminate(nil) }
            }
            if let e = model.loginError { Text(e).font(.caption).foregroundStyle(.red) }
        }.controlSize(.small).padding(.horizontal, 16).padding(.vertical, 10)
    }
}

struct Fold<Content: View>: View {
    let title: String, count: Int
    @Binding var open: Bool
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.caption2.weight(.bold)).rotationEffect(.degrees(open ? 90 : 0))
                    Text(title).font(.subheadline.weight(.medium))
                    Text("\(count)").font(.subheadline).monospacedDigit()
                    Spacer()
                }.foregroundStyle(.secondary).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(open ? "Open" : "Closed")
            if open { content }
        }
    }
}

struct HealthStrip: View {
    let health: Health
    private var ratio: Double { health.load / Double(max(health.cores, 1)) }
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            cell("Processor", ratio < 0.8 ? "Normal" : ratio < 2 ? "Busy" : "Overloaded", "load \(Int(health.load.rounded())) on \(health.cores) cores", ratio >= 2)
            cell("Memory", health.memoryPressure >= 4 ? "Very low" : health.memoryPressure >= 2 ? "Tight" : "Normal", "\(Words.bytes(health.swapUsed)) swapped to disk", health.memoryPressure >= 2)
            cell("Disk", "\(Int(Double(health.diskFree) / 1e9)) GB free", health.diskFree < 25_000_000_000 ? "getting full" : "enough space", health.diskFree < 25_000_000_000)
        }.padding(.horizontal, 16).padding(.bottom, 12)
    }
    private func cell(_ label: String, _ value: String, _ note: String, _ warn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                if warn { Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange).accessibilityLabel("Warning") }
                Text(value).font(.body.weight(.medium))
            }
            Text(note).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}


struct Row: View {
    @ObservedObject var model: Model
    let f: Finding
    @State private var details = false
    @State private var confirm = false

    private var slowKey: String { [f.title, f.place].compactMap { $0 }.joined(separator: " · ") }
    private var state: Model.RowState? { model.rows[f.id] }
    /// Idle leftovers and simulators stop straight away. Anything that could lose work asks first.
    private var asksFirst: Bool { f.kind != .leftover && f.kind != .simulator }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol).font(.body).foregroundStyle(f.needsAttention ? Color.orange : .secondary).frame(width: 20).padding(.top, 1).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(f.title).font(.body.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                        if let p = f.place { Text(p).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    }
                    Text(f.reason).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Text(meta).font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if !confirm && state == nil { actions }
                if state == .stopping { ProgressView().controlSize(.small).accessibilityLabel("Stopping") }
            }
            if confirm && state == nil { ask(f.kind == .notResponding ? "Close \(f.title)? Unsaved work will be lost." : f.needsAttention ? "Stop this job?" : "This job is not stuck. Stop it anyway?", "Stop") { model.stop(f) } }
            if state == .needsForce { ask("It did not stop when asked.", "Force stop", cancel: { model.rows[f.id] = nil }) { model.stop(f, force: true) } }
            if case .failed(let why)? = state { Text(why).font(.callout).foregroundStyle(.red).padding(.leading, 30) }
            if details { detail }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(f.needsAttention ? Color.orange.opacity(0.10) : Color.primary.opacity(0.04)))
    }

    private var actions: some View {
        HStack(spacing: 4) {
            Button("Stop") { if asksFirst { confirm = true } else { model.stop(f) } }.accessibilityLabel("Stop \(f.title)")
            Menu {
                Button(details ? "Hide details" : "Show details") { details.toggle() }
                if let d = f.folder { Button("Show folder in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: d)) } }
                if f.kind == .working {
                    let slow = model.slowed[slowKey] != nil
                    Button(slow ? "Back to normal speed" : "Slow down, so other work goes first") { model.setSlow(!slow, slowKey, f.targets.map(\.id)) }
                }
                if f.needsAttention { Divider(); Button("Keep, and stop listing it") { model.keep(f) } }
            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24).accessibilityLabel("More for \(f.title)")
        }
    }

    private func ask(_ q: String, _ yes: String, cancel: (() -> Void)? = nil, _ go: @escaping () -> Void) -> some View {
        HStack {
            Text(q).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Cancel") { confirm = false; cancel?() }
            Button(yes) { confirm = false; go() }.buttonStyle(.borderedProminent).tint(.red)
        }.padding(.leading, 30)
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Process ID \(String(f.rootPID))" + (f.targets.count > 1 ? " and \(f.targets.count - 1) below it" : ""))
            if let d = f.folder { Text(d) }
            Text(f.command).font(.caption.monospaced()).lineLimit(6)
        }.font(.caption).foregroundStyle(.secondary).textSelection(.enabled).padding(.leading, 30)
    }

    private var meta: String {
        var m = ["Started \(Words.span(Date().timeIntervalSince(f.started))) ago", Words.bytes(f.memory)]
        if f.targets.count > 1 { m.append("\(f.targets.count) processes") }
        if model.slowed[slowKey] != nil { m.append("slowed down") }
        if f.kind == .working { m.append(String(format: "using %.1f cores", f.cpu)) }
        if !f.ports.isEmpty { m.append("serving port \(f.ports.map(String.init).joined(separator: ", "))") }
        return m.joined(separator: " · ")
    }

    private var symbol: String {
        switch f.kind {
        case .leftover: "shippingbox"
        case .stalledRender: "film"
        case .staleNode: "server.rack"
        case .paused: "pause.circle"
        case .simulator: "iphone"
        case .notResponding: "exclamationmark.octagon"
        case .working: "gearshape.2"
        case .waiting: "clock"
        }
    }
}
