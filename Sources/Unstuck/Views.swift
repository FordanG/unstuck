import SwiftUI
import UnstuckCore

/// The frame around all sections: tabs on top, the state of the Mac at the bottom.
struct ContentView: View {
    @ObservedObject var model: Model
    var openWindow: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $model.tab) { ForEach(Model.Tab.allCases, id: \.self) { Text($0 == .apps && !model.unused.isEmpty ? "Apps (\(model.unused.count))" : $0.rawValue) } }
                .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 16).padding(.top, 14)
            switch model.tab {
            case .stuck: StuckView(model: model)
            case .apps: AppsView(model: model)
            case .storage: StorageView(model: model.storage)
            }
            Divider()
            StatusBar(model: model, openWindow: openWindow)
        }
    }
}

struct Headline<Action: View>: View {
    let title: String, note: String
    var mark: Bool? = nil
    @ViewBuilder var action: Action

    var body: some View {
        HStack(spacing: 12) {
            if let mark { Bars(out: mark) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                Text(note).font(.callout).foregroundStyle(.secondary).monospacedDigit().fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            action
        }.padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 14)
    }
}

/// The app's sign: in line when all is well, one bar out when something is stuck.
struct Bars: View {
    let out: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Capsule().frame(width: 22, height: 8)
            Capsule().fill(out ? AnyShapeStyle(.orange) : AnyShapeStyle(.foreground)).frame(width: 22, height: 8).offset(x: out ? 9 : 0)
            Capsule().frame(width: 22, height: 8)
        }
        .foregroundStyle(out ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.green))
        .frame(width: out ? 31 : 22, alignment: .leading)
        .animation(still ? nil : .spring(duration: 0.45, bounce: 0.3), value: out)
        .accessibilityHidden(true)
    }
}

/// A rounded group with a hairline between its rows, like System Settings.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator.opacity(0.6)))
    }
}

struct Rows<Item: Identifiable, Content: View>: View {
    let items: [Item]
    @ViewBuilder var row: (Item) -> Content
    var body: some View {
        ForEach(items) { i in
            if i.id != items.first?.id { Divider().padding(.leading, 12) }
            row(i).padding(.horizontal, 12).padding(.vertical, 9)
        }
    }
}

struct SectionTitle: View {
    let text: String
    var trailing = ""
    var body: some View {
        HStack { Text(text); Spacer(); Text(trailing).monospacedDigit() }
            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary).padding(.horizontal, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

struct Fold<Content: View>: View {
    let title: String, count: Int
    @State var open = false
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open.toggle() } label: {
                HStack(spacing: 6) {
                    Text(title)
                    Text("\(count)").monospacedDigit()
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).rotationEffect(.degrees(open ? 90 : 0))
                    Spacer()
                }.font(.subheadline.weight(.medium)).foregroundStyle(.secondary).padding(.horizontal, 4).padding(.vertical, 2).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(open ? "Open" : "Closed")
            if open { Card { content } }
        }
    }
}

/// A question inside a row, so it stays next to what it is about.
struct Ask: View {
    let question: String, yes: String
    var risky = true
    let cancel: () -> Void, go: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Text(question).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
            Button(yes, action: go).buttonStyle(.borderedProminent).tint(risky ? .red : .accentColor)
        }
    }
}

/// Real app icons, kept small so that they cost little memory.
@MainActor
struct AppIcon: View {
    let path: String?
    var symbol = "app.dashed"
    var size: CGFloat = 28
    private static let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 60; return c }()

    private func image(_ path: String) -> NSImage {
        if let i = Self.cache.object(forKey: path as NSString) { return i }
        let full = NSWorkspace.shared.icon(forFile: path), side = size * 2
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        full.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        let small = NSImage(size: NSSize(width: size, height: size)); small.addRepresentation(rep)
        Self.cache.setObject(small, forKey: path as NSString)
        return small
    }

    var body: some View {
        Group {
            if let path, FileManager.default.fileExists(atPath: path) { Image(nsImage: image(path)) }
            else { Image(systemName: symbol).font(.system(size: size * 0.55)).foregroundStyle(.secondary) }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// Always visible: how the Mac is doing. Each part leads to the section that can help.
struct StatusBar: View {
    @ObservedObject var model: Model
    var openWindow: (() -> Void)?

    var body: some View {
        let h = model.health
        HStack(spacing: 14) {
            part("cpu", h.processor.word, h.processor.bad, "Processor: load \(Int(h.load.rounded())) on \(h.cores) cores. Show apps.") { model.tab = .apps }
            part("memorychip", h.memory.word, h.memory.bad, "Memory: \(Words.bytes(h.swapUsed)) moved to disk. Show apps.") { model.tab = .apps }
            part("internaldrive", "\(h.diskFree / 1_000_000_000) GB free", h.diskLow, "Disk space. Show storage.") { model.tab = .storage }
            Spacer(minLength: 0)
            Menu {
                Toggle("Open at Login", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
                Toggle("Alert Me About Unused Apps", isOn: Binding(get: { model.alertsOn }, set: { model.setAlerts($0) }))
                if let openWindow { Button("Open Window", action: openWindow) }
                Link("Unstuck on GitHub", destination: URL(string: "https://github.com/vendratolab/unstuck")!)
                Link("Open Source by Vendrato", destination: URL(string: "https://vendrato.com/open-source/#unstuck")!)
                Divider()
                Button("Quit Unstuck") { NSApp.terminate(nil) }
            } label: { Image(systemName: "gearshape") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Settings").accessibilityLabel("Settings")
        }.padding(.horizontal, 16).padding(.vertical, 9)
        .alert("Open at Login", isPresented: Binding(get: { model.loginError != nil }, set: { if !$0 { model.loginError = nil } })) {} message: { Text(model.loginError ?? "") }
    }

    private func part(_ symbol: String, _ text: String, _ bad: Bool, _ help: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            HStack(spacing: 5) {
                Image(systemName: symbol).foregroundStyle(bad ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                Text(text).foregroundStyle(bad ? .primary : .secondary).monospacedDigit()
            }.font(.caption.weight(bad ? .medium : .regular)).lineLimit(1).fixedSize().padding(.vertical, 3).contentShape(Rectangle())
        }.buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

extension Health {
    var processor: (word: String, bad: Bool) {
        let r = load / Double(max(cores, 1))
        return r < 0.8 ? ("Processor fine", false) : r < 2 ? ("Processor busy", false) : ("Processor overloaded", true)
    }
    var memory: (word: String, bad: Bool) { memoryPressure >= 4 ? ("Memory very low", true) : memoryPressure >= 2 ? ("Memory tight", true) : ("Memory fine", false) }
    var diskLow: Bool { diskFree < 25_000_000_000 }
}
