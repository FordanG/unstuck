import SwiftUI
import UnstuckCore

struct StorageView: View {
    @ObservedObject var model: StorageModel
    @State private var confirm = false

    private func gb(_ b: Int64) -> String { "\(b / 1_000_000_000) GB" }

    private var note: String {
        if let p = model.progress { return p.stopping ? "Stopping" : "Cleared \(Words.bytes(p.freed)) of \(Words.bytes(p.total)). Now \(p.name)." }
        if let r = model.result { return r }
        if model.measuring { return "Measuring caches" }
        return model.chosen.isEmpty ? "of \(gb(model.total))" : "of \(gb(model.total)). \(Words.bytes(model.chosenSize)) is ticked to clear."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Headline(title: "\(gb(model.free)) free", note: note) {
                if model.measuring { ProgressView().controlSize(.small) }
                else if let p = model.progress { Button("Stop") { model.stopClearing() }.disabled(p.stopping).help("What is already deleted stays deleted") }
                else {
                    Button { model.scan() } label: { Image(systemName: "arrow.clockwise") }.help("Check again").accessibilityLabel("Check again").disabled(model.busy)
                    Button("Clear \(Words.bytes(model.chosenSize))") { confirm = true }.buttonStyle(.borderedProminent).disabled(model.chosen.isEmpty || confirm)
                }
            }
            Group {
                if let p = model.progress { ProgressView(value: min(Double(p.freed), Double(p.total)), total: Double(max(p.total, 1))).accessibilityLabel("Clearing") }
                else { DiskBar(total: model.total, free: model.free, picked: Int64(model.chosenSize)) }
            }.frame(height: 8).padding(.horizontal, 16).padding(.bottom, 14)
            if confirm {
                Ask(question: "Delete \(Words.count(model.chosen.count, "item")) for good? They do not go to the Trash.", yes: "Delete", cancel: { confirm = false }) { confirm = false; model.clear() }
                    .padding(.horizontal, 16).padding(.bottom, 14)
            }
        }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(CacheItem.Group.allCases, id: \.self) { g in
                    let list = model.items.filter { $0.group == g }.sorted { (order($0), $1.size) < (order($1), $0.size) }
                    if !list.isEmpty { group(g, list) }
                }
                if model.checkingProjects && !model.measuring {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Checking worktrees and simulators").font(.callout).foregroundStyle(.secondary) }.padding(.horizontal, 4).padding(.top, 4)
                }
            }.padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 16)
        }.task { model.scanIfNeeded() }
    }

    /// What is ticked for you comes first, then what you decide on, then what cannot go.
    private func order(_ i: CacheItem) -> Int { !i.available ? 2 : i.suggested ? 0 : 1 }
    /// The reason a row needs a second look. Ordinary caches need no words.
    private func remark(_ i: CacheItem) -> String? { i.usedBy.map { "In use by \($0)" } ?? i.blocked ?? (i.group == .apps && i.suggested ? nil : i.note) }

    private func group(_ g: CacheItem.Group, _ list: [CacheItem]) -> some View {
        let shown = model.open.contains(g), safe = model.suggested(in: g)
        return Card {
            HStack(spacing: 10) {
                if !safe.isEmpty {
                    Toggle(sources: safe.map { id in Binding(get: { model.picked.contains(id) }, set: { on in if on { model.picked.insert(id) } else { model.picked.remove(id) } }) }, isOn: \.self) { Text("All of \(g.rawValue)") }
                        .toggleStyle(.checkbox).labelsHidden().disabled(model.measuring || model.clearing || confirm)
                } else { Image(systemName: symbol(g)).foregroundStyle(.secondary).frame(width: 14).accessibilityHidden(true) }
                Button { if shown { model.open.remove(g) } else { model.open.insert(g) } } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) { Text(g.rawValue).fontWeight(.medium); Text(summary(g, list)).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Text(Words.bytes(list.reduce(0) { $0 + $1.size })).monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary).rotationEffect(.degrees(shown ? 90 : 0))
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityValue(shown ? "Open" : "Closed")
            }.padding(.horizontal, 12).padding(.vertical, 10)
            if shown { Divider(); Rows(items: list) { row($0) } }
        }
    }

    private func summary(_ g: CacheItem.Group, _ list: [CacheItem]) -> String {
        let free = list.filter(\.available).count, picked = model.chosen.filter { $0.group == g }
        switch g {
        case .look: return "Too personal to clear for you"
        case .worktrees: return free == 0 ? "\(list.count) found, all in use or with unsaved work" : "\(free) of \(list.count) can be removed safely"
        case .simulators: return Words.count(list.count, "simulator") + " with your test apps"
        case .logs: return "Only useful for old problems"
        default: return picked.isEmpty ? Words.count(list.count, "item") : "\(Words.bytes(picked.reduce(0) { $0 + $1.size })) ticked, \(picked.count) of \(Words.count(list.count, "item"))"
        }
    }

    private func symbol(_ g: CacheItem.Group) -> String {
        switch g {
        case .apps: "square.grid.2x2"
        case .developer: "hammer"
        case .logs: "doc.text"
        case .worktrees: "arrow.triangle.branch"
        case .simulators: "iphone"
        case .look: "eye"
        }
    }

    private func row(_ i: CacheItem) -> some View {
        HStack(spacing: 10) {
            if i.removable {
                Toggle(i.name, isOn: Binding(get: { model.picked.contains(i.id) && i.available }, set: { on in if on { model.picked.insert(i.id) } else { model.picked.remove(i.id) } }))
                    .toggleStyle(.checkbox).labelsHidden().disabled(!i.available || model.measuring || model.clearing || confirm)
            }
            if i.group == .apps { AppIcon(path: i.app, symbol: "folder", size: 22) }
            VStack(alignment: .leading, spacing: 1) {
                Text(i.name).lineLimit(1).truncationMode(.middle)
                if let r = remark(i) { Text(r).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            Text(Words.bytes(i.size)).foregroundStyle(i.available ? .primary : .secondary).monospacedDigit()
        }
        .contentShape(Rectangle())
        .contextMenu { Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: i.path)) } }
        .help(i.path)
        .accessibilityAction(named: "Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: i.path)) }
    }
}

/// How full the disk is, with the part that clearing would give back.
struct DiskBar: View {
    let total: Int64, free: Int64, picked: Int64
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, t = Double(max(total, 1)), back = min(Double(picked) / t, 1), used = max(0, 1 - Double(free) / t - back)
            HStack(spacing: 2) {
                Rectangle().fill(.secondary).frame(width: w * used)
                if picked > 0 { Rectangle().fill(Color.accentColor).frame(width: max(4, w * back)) }
                Rectangle().fill(.quaternary)
            }.clipShape(Capsule())
        }.frame(height: 8).accessibilityElement().accessibilityLabel("\(free / 1_000_000_000) gigabytes free, \(picked / 1_000_000_000) more after clearing")
    }
}
