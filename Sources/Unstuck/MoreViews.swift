import SwiftUI
import UnstuckCore

/// The heaviest apps, with ways to ease the load.
struct AppsView: View {
    @ObservedObject var model: Model
    @State private var asking: Int32?

    var body: some View {
        HStack { Text("Using the most right now").font(.title2.weight(.semibold)); Spacer() }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
        HealthStrip(health: model.health)
        Divider()
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if model.apps.isEmpty { Text("Measuring your apps").foregroundStyle(.secondary) }
                ForEach(model.apps) { a in row(a); if a.id != model.apps.last?.id { Divider() } }
            }.padding(.horizontal, 16).padding(.vertical, 8)
        }
    }

    private func row(_ a: AppUse) -> some View {
        let slow = model.slowed[a.name] != nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(a.name).font(.body.weight(.medium)).lineLimit(1)
                    Text([Words.count(a.procs.count, "process"), slow ? "slowed down" : nil].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(Words.bytes(a.memory)).font(.body)
                    Text(String(format: "%.1f cores", a.cpu)).font(.caption).foregroundStyle(.secondary)
                }.monospacedDigit()
                if a.canChange {
                    Menu {
                        Button(slow ? "Back to normal speed" : "Slow down, so other work goes first") { model.setSlow(!slow, a.name, a.procs) }
                        Button("Quit \(a.name)") { asking = a.id }
                    } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24).accessibilityLabel("Options for \(a.name)")
                } else { Color.clear.frame(width: 24, height: 1) }
            }
            if asking == a.id {
                HStack {
                    Text("Quit \(a.name)?").font(.callout.weight(.medium))
                    Spacer()
                    Button("Cancel") { asking = nil }
                    Button("Quit") { asking = nil; model.quit(a) }.buttonStyle(.borderedProminent)
                }
            }
        }.padding(.vertical, 8)
    }
}

struct StorageView: View {
    @ObservedObject var model: StorageModel
    @State private var confirm = false

    private func gb(_ b: Int64) -> String { "\(b / 1_000_000_000) GB" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(gb(model.free)) free of \(gb(model.total))").font(.title2.weight(.semibold)).monospacedDigit()
            ProgressView(value: Double(max(0, model.total - model.free)), total: Double(max(model.total, 1))).tint(model.free < 25_000_000_000 ? .orange : .accentColor).accessibilityLabel("Disk used")
            action
        }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
        .task { if model.items.isEmpty { model.scan() } }
        Divider()
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(CacheItem.Group.allCases, id: \.self) { g in
                    let list = model.items.filter { $0.group == g }
                    if !list.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack { Text(g.rawValue); Spacer(); Text(Words.bytes(list.reduce(0) { $0 + $1.size })).monospacedDigit() }.font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                            ForEach(list) { row($0) }
                        }
                    }
                }
            }.padding(16)
        }
    }

    @ViewBuilder private var action: some View {
        if let b = model.busy {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(b).foregroundStyle(.secondary) }.frame(height: 24)
        } else if confirm {
            VStack(alignment: .leading, spacing: 6) {
                Text("Delete \(Words.count(model.chosen.count, "item")) for good? This does not go to the Trash.").font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                HStack { Button("Cancel") { confirm = false }; Button("Delete \(Words.bytes(model.chosenSize))") { confirm = false; model.clear() }.buttonStyle(.borderedProminent).tint(.red) }
            }
        } else {
            HStack {
                Button("Clear \(Words.bytes(model.chosenSize))") { confirm = true }.buttonStyle(.borderedProminent).disabled(model.chosen.isEmpty)
                Button("Check again") { model.scan() }
                if let r = model.result { Text(r).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }

    private func row(_ i: CacheItem) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if i.removable {
                Toggle(i.name, isOn: Binding(get: { model.picked.contains(i.id) && i.available }, set: { on in if on { model.picked.insert(i.id) } else { model.picked.remove(i.id) } }))
                    .toggleStyle(.checkbox).labelsHidden().disabled(!i.available || model.busy != nil || confirm)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(i.name).lineLimit(1).truncationMode(.middle)
                Text(i.usedBy.map { "In use by \($0). Quit it to clear this." } ?? i.blocked ?? i.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text(Words.bytes(i.size)).monospacedDigit()
            Button { NSWorkspace.shared.open(URL(fileURLWithPath: i.path)) } label: { Image(systemName: "folder") }.buttonStyle(.borderless).help("Show in Finder").accessibilityLabel("Show \(i.name) in Finder")
        }
    }
}
