import SwiftUI
import UnstuckCore

/// The heaviest apps, with ways to ease the load.
struct AppsView: View {
    @ObservedObject var model: Model
    @AppStorage("sortByProcessor") private var byProcessor = false
    @State private var asking: Int32?

    private var apps: [AppUse] { model.apps.sorted { byProcessor ? $0.cpu > $1.cpu : $0.memory > $1.memory } }
    private func value(_ a: AppUse) -> String { byProcessor ? String(format: "%.1f cores", a.cpu) : Words.bytes(a.memory) }

    var body: some View {
        let list = apps, most = list.first
        Headline(title: "Heaviest apps", note: model.notice ?? most.map { "Most in \($0.name), \(value($0))" } ?? "Measuring. This takes a few seconds.") {
            Picker("Sort by", selection: $byProcessor) { Text("Memory").tag(false); Text("Processor").tag(true) }.labelsHidden().fixedSize().help("Sort by")
        }
        ScrollView {
            if !list.isEmpty {
                Card { Rows(items: list) { row($0, top: most) } }.padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 16)
            }
        }
    }

    private func row(_ a: AppUse, top: AppUse?) -> some View {
        let slow = model.slowed[a.name] != nil
        let part = byProcessor ? a.cpu / max(top?.cpu ?? 1, 0.01) : Double(a.memory) / Double(max(top?.memory ?? 1, 1))
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                AppIcon(path: ["macOS services", "Claude Code and its jobs"].contains(a.name) ? nil : a.bundle, symbol: a.name == "macOS services" ? "gearshape.2" : "terminal")
                VStack(alignment: .leading, spacing: 1) {
                    Text(a.name).fontWeight(.medium).lineLimit(1)
                    Text([Words.count(a.procs.count, "process"), a.hold == .protected ? "left alone, so sessions stay open" : nil, slow ? "slowed down" : nil].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(value(a)).monospacedDigit()
                    Capsule().fill(.quaternary).frame(width: 72, height: 4).overlay(alignment: .leading) { Capsule().fill(.secondary).frame(width: max(4, 72 * part)) }.accessibilityHidden(true)
                }
                if a.canChange {
                    MoreMenu(name: a.name) {
                        Button(slow ? "Back to Normal Speed" : "Slow Down, So Other Work Goes First") { model.setSlow(!slow, a.name, a.procs) }
                        Button("Quit \(a.name)…") { asking = a.id }
                    }
                } else { Color.clear.frame(width: 26, height: 1) }
            }
            if asking == a.id { Ask(question: "Quit \(a.name)? It can still ask you to save.", yes: "Quit", risky: false, cancel: { asking = nil }) { asking = nil; model.quit(a) } }
        }
    }
}
